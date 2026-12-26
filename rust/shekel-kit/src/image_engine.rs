use std::fs;
use std::io::Cursor;
use std::path::Path;

use fast_image_resize as fir;
use image::metadata::Orientation;
use image::{DynamicImage, ImageDecoder, ImageReader, Limits};
use img_parts::{DynImage, ImageEXIF};
use moxcms::ColorProfile;

use crate::compressor::Cancel;
use crate::jpeg;
use crate::metadata::{self, AvifNotes};
use crate::raster::{Raster, similarity};
use crate::recipe::{ImageFormat, QualityMode, Recipe, ShekelError};

/// An image file as found on disk.
pub struct ImageInput {
    pub bytes: Vec<u8>,
    pub format: Option<ImageFormat>,
    pub animated: bool,
    /// As stored, before `orientation` is applied.
    pub width: u32,
    pub height: u32,
    pub orientation: u8,
    exif: Option<Vec<u8>>,
    icc: Option<Vec<u8>>,
}

impl ImageInput {
    pub fn open(path: &Path) -> Result<Self, ShekelError> {
        Self::from_bytes(fs::read(path)?)
    }

    pub fn from_bytes(bytes: Vec<u8>) -> Result<Self, ShekelError> {
        let format = ImageFormat::sniff(&bytes);
        if format == Some(ImageFormat::Heic) {
            return Err(ShekelError::Unsupported("HEIC"));
        }
        if format == Some(ImageFormat::Avif) {
            let notes = AvifNotes::read(&bytes);
            if notes.hdr {
                return Err(ShekelError::Hdr);
            }
            let picture = decode_avif(&bytes)?;
            let p3 = || ColorProfile::new_display_p3().encode().ok();
            return Ok(Self {
                format,
                animated: bytes.get(8..12) == Some(b"avis"),
                width: picture.width(),
                height: picture.height(),
                orientation: [1, 8, 3, 6][usize::from(notes.turns)],
                exif: None,
                icc: notes.icc.or_else(|| notes.display_p3.then(p3).flatten()),
                bytes,
            });
        }
        let mut decoder = decoder(&bytes)?;
        let (width, height) = decoder.dimensions();
        let icc = decoder.icc_profile().unwrap_or(None);
        let exif = decoder.exif_metadata().unwrap_or(None);
        let orientation = decoder.orientation().map_or(1, Orientation::to_exif);
        drop(decoder);
        let animated = metadata::is_animated(&bytes);
        Ok(Self { bytes, format, animated, width, height, orientation, exif, icc })
    }

    pub fn needs_resize(&self, max_side: Option<u32>) -> bool {
        max_side.is_some_and(|side| self.width.max(self.height) > side)
    }

    /// Decoded, upright and no larger than `max_side`.
    pub fn raster(&self, max_side: Option<u32>) -> Result<Raster, ShekelError> {
        let mut picture = if self.format == Some(ImageFormat::Avif) {
            decode_avif(&self.bytes)?
        } else {
            DynamicImage::from_decoder(decoder(&self.bytes)?).map_err(|_| ShekelError::Unreadable)?
        };
        picture
            .apply_orientation(Orientation::from_exif(self.orientation).unwrap_or(Orientation::NoTransforms));
        let (width, height) = (picture.width(), picture.height());
        let mut raster =
            Raster::new(width as usize, height as usize, picture.into_rgba8().into_raw(), self.icc.clone());
        if let Some(side) = max_side.filter(|_| self.needs_resize(max_side)) {
            let scale = f64::from(side) / f64::from(width.max(height));
            let scaled = |n: u32| ((f64::from(n) * scale).round() as u32).max(1);
            raster = resize(raster, scaled(width), scaled(height))?;
        }
        Ok(raster)
    }
}

fn decoder(bytes: &[u8]) -> Result<impl ImageDecoder + '_, ShekelError> {
    let mut reader = ImageReader::new(Cursor::new(bytes)).with_guessed_format()?;
    // The library's own limit refuses large but real scans.
    let mut limits = Limits::default();
    limits.max_alloc = Some(4 << 30);
    reader.limits(limits);
    reader.into_decoder().map_err(|_| ShekelError::Unreadable)
}

fn decode_avif(bytes: &[u8]) -> Result<DynamicImage, ShekelError> {
    use avif_decode::Image as Avif;
    let picture = avif_decode::Decoder::from_avif(bytes)
        .and_then(|d| d.to_image())
        .map_err(|_| ShekelError::Unreadable)?;
    fn grid<P, I: IntoIterator<Item = u8>>(
        picture: ravif::Img<Vec<P>>, rgba: impl Fn(P) -> I,
    ) -> Option<DynamicImage>
    where
        P: Copy,
    {
        let (width, height) = (picture.width() as u32, picture.height() as u32);
        let pixels = picture.as_ref().pixels().flat_map(rgba).collect();
        image::RgbaImage::from_raw(width, height, pixels).map(DynamicImage::ImageRgba8)
    }
    let byte = |v: u16| ((u32::from(v) + 128) / 257) as u8;
    match picture {
        Avif::Rgb8(p) => grid(p, |c| [c.r, c.g, c.b, 255]),
        Avif::Rgba8(p) => grid(p, |c| [c.r, c.g, c.b, c.a]),
        Avif::Gray8(p) => grid(p, |c| [c.value(), c.value(), c.value(), 255]),
        Avif::Rgb16(p) => grid(p, |c| [byte(c.r), byte(c.g), byte(c.b), 255]),
        Avif::Rgba16(p) => grid(p, |c| [byte(c.r), byte(c.g), byte(c.b), byte(c.a)]),
        Avif::Gray16(p) => grid(p, |c| [byte(c.value()), byte(c.value()), byte(c.value()), 255]),
    }
    .ok_or(ShekelError::Unreadable)
}

fn resize(raster: Raster, width: u32, height: u32) -> Result<Raster, ShekelError> {
    let failed = |e: &dyn std::fmt::Display| ShekelError::ToolFailed("Resizing", e.to_string());
    let kind = fir::PixelType::U8x4;
    let from =
        fir::images::Image::from_vec_u8(raster.width as u32, raster.height as u32, raster.pixels, kind)
            .map_err(|e| failed(&e))?;
    let mut to = fir::images::Image::new(width, height, kind);
    // Multiplies by the alpha first, so transparent pixels don't bleed their colour.
    fir::Resizer::new().resize(&from, &mut to, None).map_err(|e| failed(&e))?;
    Ok(Raster { width: width as usize, height: height as usize, pixels: to.into_vec(), ..raster })
}

/// Compresses images on this computer.
pub struct ImageEngine<'a> {
    pub cancel: &'a Cancel,
}

/// Lowest similarity that still counts as “looks the same”. Chosen on real photos:
/// detailed ones land near JPEG quality 88, ordinary ones near 80.
const TARGET: f64 = 0.92;

impl ImageEngine<'_> {
    /// No bytes means the file is already as good as it gets.
    pub fn compress(
        &self, input: &ImageInput, recipe: &Recipe,
    ) -> Result<(Option<Vec<u8>>, ImageFormat), ShekelError> {
        use ImageFormat::{Avif, Jpeg, Png, Webp};
        let resized = input.needs_resize(recipe.image_max_side);
        if input.animated {
            let stays = input.format == Some(Png) && recipe.image_format.unwrap_or(Png) == Png;
            if !stays || resized {
                return Err(ShekelError::Animated);
            }
            return Ok((Some(oxipng(&input.bytes, recipe.keep_metadata, 3)?), Png));
        }

        let format = recipe.image_format.or(input.format).unwrap_or(Png);
        let untouched = Some(format) == input.format && input.orientation == 1 && !resized;
        if format == Png {
            return Ok((Some(self.png(input, recipe, untouched)?), Png));
        }
        let lossless = recipe.mode == QualityMode::Lossless;
        if format == Jpeg && input.format == Some(Jpeg) && lossless && !resized {
            let bytes = jpeg::rewrite(&input.bytes, recipe.keep_metadata, input.orientation)?;
            return Ok((Some(bytes), Jpeg));
        }
        // These have no lossless rewrite here, and a second lossy pass isn't what was asked for.
        if untouched && lossless {
            return Ok((None, format));
        }

        let mut raster = input.raster(recipe.image_max_side)?;
        // The WebP and AVIF encoders take no profile, so these go out as sRGB.
        if matches!(format, Webp | Avif) {
            raster = raster.into_srgb()?;
        }
        let quality = match recipe.mode {
            QualityMode::Lossless => 95,
            QualityMode::Manual => recipe.quality.clamp(1, 100),
            QualityMode::Automatic => self.search_quality(&raster, format)?,
        };
        let result = encode(&raster, format, quality, lossless)?;
        let exif = input.exif.clone().filter(|_| recipe.keep_metadata);
        Ok((Some(with_exif(result, format, exif)), format))
    }

    /// Binary search for the lowest quality that still passes `TARGET`.
    fn search_quality(&self, raster: &Raster, format: ImageFormat) -> Result<u8, ShekelError> {
        let sample = raster.sample();
        // The floor is for smooth skies: they score well even when they start to band.
        let (mut low, mut high) = (if format == ImageFormat::Avif { 44 } else { 59 }, 95);
        while high - low > 3 {
            self.cancel.check()?;
            let middle = (low + high) / 2;
            let file = encode(&sample, format, middle, false)?;
            if looks_like(&sample, file)? >= TARGET { high = middle } else { low = middle }
        }
        Ok(high)
    }

    fn png(&self, input: &ImageInput, recipe: &Recipe, untouched: bool) -> Result<Vec<u8>, ShekelError> {
        let raster = input.raster(recipe.image_max_side)?;
        let mut base = if untouched { input.bytes.clone() } else { write_png(&raster, None)? };
        if recipe.mode != QualityMode::Lossless {
            let range =
                if recipe.mode == QualityMode::Manual { (0, recipe.quality.min(100)) } else { (70, 95) };
            if let Some(reduced) = pngquant(&raster, range)?.filter(|r| r.len() < base.len())
                && (recipe.mode == QualityMode::Manual || looks_like(&raster, reduced.clone())? >= TARGET)
            {
                base = reduced;
            }
        }
        self.cancel.check()?;
        let result = oxipng(&base, recipe.keep_metadata, 3)?;
        let exif = input.exif.clone().filter(|_| recipe.keep_metadata);
        Ok(with_exif(result, ImageFormat::Png, exif))
    }

    /// What to send to TinyPNG: never the file itself, but a copy without its metadata,
    /// because a photo's EXIF can hold where it was taken and with which camera.
    /// Resizing here is free; asking TinyPNG costs a credit.
    pub fn tiny_png_upload(
        &self, input: &ImageInput, recipe: &Recipe,
    ) -> Result<(Vec<u8>, ImageFormat), ShekelError> {
        use ImageFormat::{Avif, Jpeg, Png, Webp};
        if input.animated {
            return Err(ShekelError::Animated);
        }
        if input.orientation == 1 && !input.needs_resize(recipe.image_max_side) {
            match input.format {
                Some(Jpeg) => return Ok((jpeg::rewrite(&input.bytes, false, 1)?, Jpeg)),
                Some(Png) => return Ok((oxipng(&input.bytes, false, 0)?, Png)),
                Some(Webp) => {
                    if let Some(clean) = metadata::webp_without_metadata(&input.bytes) {
                        return Ok((clean, Webp));
                    }
                }
                _ => {}
            }
        }
        // AVIF can't be cleaned in place, so it goes as new pixels, like any resized,
        // rotated or unsupported file. For AVIF that costs the conversion credit.
        let raster = input.raster(recipe.image_max_side)?.into_srgb()?;
        if raster.has_alpha || matches!(input.format, Some(Png | Avif)) {
            Ok((write_png(&raster, None)?, Png))
        } else {
            Ok((jpeg::encode(&raster, 100)?, Jpeg))
        }
    }
}

fn looks_like(raster: &Raster, file: Vec<u8>) -> Result<f64, ShekelError> {
    Ok(similarity(raster, &ImageInput::from_bytes(file)?.raster(None)?))
}

fn encode(raster: &Raster, format: ImageFormat, quality: u8, lossless: bool) -> Result<Vec<u8>, ShekelError> {
    match format {
        ImageFormat::Jpeg => jpeg::encode(raster, quality),
        ImageFormat::Webp => encode_webp(raster, quality, lossless),
        ImageFormat::Avif => encode_avif(raster, quality),
        ImageFormat::Png => write_png(raster, None),
        ImageFormat::Heic => Err(ShekelError::Unsupported("HEIC")),
    }
}

fn encode_webp(raster: &Raster, quality: u8, lossless: bool) -> Result<Vec<u8>, ShekelError> {
    let failed = |reason: String| ShekelError::ToolFailed("WebP", reason);
    // The format's own limit. The library's error for it says nothing.
    if raster.width.max(raster.height) > 16383 {
        return Err(failed("the picture is larger than 16383 pixels".into()));
    }
    let mut config = webp::WebPConfig::new().map_err(|()| failed("no settings".into()))?;
    config.thread_level = 1;
    if lossless {
        // What `cwebp -z 7` sets.
        (config.lossless, config.method, config.quality) = (1, 4, 90.0);
    } else {
        (config.method, config.use_sharp_yuv, config.quality) = (6, 1, f32::from(quality));
    }
    webp::Encoder::from_rgba(&raster.pixels, raster.width as u32, raster.height as u32)
        .encode_advanced(&config)
        .map(|file| file.to_vec())
        .map_err(|e| failed(format!("{e:?}")))
}

fn encode_avif(raster: &Raster, quality: u8) -> Result<Vec<u8>, ShekelError> {
    let pixels: Vec<_> =
        raster.pixels.as_chunks::<4>().0.iter().map(|p| ravif::RGBA8::new(p[0], p[1], p[2], p[3])).collect();
    ravif::Encoder::new()
        .with_quality(f32::from(quality))
        .with_alpha_quality(f32::from(quality))
        .with_speed(6)
        .encode_rgba(ravif::Img::new(&pixels[..], raster.width, raster.height))
        .map(|file| file.avif_file)
        .map_err(|e| ShekelError::ToolFailed("AVIF", e.to_string()))
}

struct Palette {
    colours: Vec<imagequant::RGBA>,
    indices: Vec<u8>,
}

fn write_png(raster: &Raster, palette: Option<Palette>) -> Result<Vec<u8>, ShekelError> {
    let mut info = png::Info::with_size(raster.width as u32, raster.height as u32);
    info.bit_depth = png::BitDepth::Eight;
    info.icc_profile = raster.icc.as_deref().map(Into::into);
    let pixels = if let Some(palette) = palette {
        info.color_type = png::ColorType::Indexed;
        info.palette = Some(palette.colours.iter().flat_map(|c| [c.r, c.g, c.b]).collect());
        info.trns = Some(palette.colours.iter().map(|c| c.a).collect());
        palette.indices
    } else if raster.has_alpha {
        info.color_type = png::ColorType::Rgba;
        raster.pixels.clone()
    } else {
        info.color_type = png::ColorType::Rgb;
        raster.rgb_on_white()
    };
    let mut out = Vec::new();
    let write = || {
        let mut writer = png::Encoder::with_info(&mut out, info)?.write_header()?;
        writer.write_image_data(&pixels)?;
        writer.finish()
    };
    write().map_err(|e: png::EncodingError| ShekelError::ToolFailed("PNG", e.to_string()))?;
    Ok(out)
}

/// At most 256 colours, as `pngquant` does. `None` if they can't reach the lowest quality.
fn pngquant(raster: &Raster, (lowest, target): (u8, u8)) -> Result<Option<Vec<u8>>, ShekelError> {
    let failed = |e: imagequant::Error| ShekelError::ToolFailed("pngquant", e.to_string());
    let mut settings = imagequant::new();
    settings.set_speed(3).map_err(failed)?;
    settings.set_quality(lowest, target).map_err(failed)?;
    let pixels: Vec<_> = raster
        .pixels
        .as_chunks::<4>()
        .0
        .iter()
        .map(|p| imagequant::RGBA::new(p[0], p[1], p[2], p[3]))
        .collect();
    let mut picture = settings.new_image(pixels, raster.width, raster.height, 0.0).map_err(failed)?;
    let mut found = match settings.quantize(&mut picture) {
        Err(imagequant::Error::QualityTooLow) => return Ok(None),
        other => other.map_err(failed)?,
    };
    let (colours, indices) = found.remapped(&mut picture).map_err(failed)?;
    write_png(raster, Some(Palette { colours, indices })).map(Some)
}

fn oxipng(file: &[u8], keep_metadata: bool, level: u8) -> Result<Vec<u8>, ShekelError> {
    let mut options = oxipng::Options::from_preset(level);
    // “Safe” keeps the chunks that change how the image looks, the colour profile included.
    options.strip = if keep_metadata { oxipng::StripChunks::None } else { oxipng::StripChunks::Safe };
    oxipng::optimize_from_memory(file, &options).map_err(|e| ShekelError::ToolFailed("oxipng", e.to_string()))
}

/// Adds the original's EXIF to a finished file whose pixels are already upright. On any
/// failure the file goes out without it.
fn with_exif(file: Vec<u8>, format: ImageFormat, exif: Option<Vec<u8>>) -> Vec<u8> {
    let Some(exif) = exif.filter(|_| format != ImageFormat::Avif) else { return file };
    match DynImage::from_bytes(file.clone().into()) {
        Ok(Some(mut picture)) => {
            picture.set_exif(Some(metadata::upright(exif).into()));
            picture.encoder().bytes().to_vec()
        }
        _ => file,
    }
}
