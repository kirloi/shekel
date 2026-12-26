//! Test files made on the spot, so the repository carries no pictures.
#![allow(dead_code)]

use std::fs;
use std::path::{Path, PathBuf};

use img_parts::{DynImage, ImageEXIF};
use shekel_kit::raster::Raster;
use shekel_kit::{Cancel, ImageFormat, MediaKind, Outcome, Recipe, ShekelError};

pub fn folder() -> PathBuf {
    let path = std::env::temp_dir().join("shekel-tests").join(uuid::Uuid::new_v4().to_string());
    fs::create_dir_all(&path).unwrap();
    path
}

/// Smooth colour with fine texture, closer to a photo than flat shapes. The left half is darker.
pub fn picture(width: usize, height: usize, alpha: bool) -> Raster {
    let mut pixels = Vec::with_capacity(width * height * 4);
    let mut seed = 7u32;
    for y in 0..height {
        for x in 0..width {
            seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            let noise = f64::from(seed >> 24) / 255.0 * 10.0;
            let base = if x < width / 2 { 40.0 } else { 170.0 };
            pixels.push((base + 30.0 * (x as f64 / 23.0).sin() + noise + 30.0) as u8);
            pixels.push((base + 30.0 * (y as f64 / 31.0).cos() + noise + 30.0) as u8);
            pixels.push((base + noise + 10.0) as u8);
            pixels.push(if alpha { (x * 255 / width) as u8 } else { 255 });
        }
    }
    Raster::new(width, height, pixels, None)
}

/// A barely compressed file, with room to shrink.
pub fn file(raster: &Raster, format: ImageFormat) -> Vec<u8> {
    let (width, height) = (raster.width as u32, raster.height as u32);
    let rgba = image::RgbaImage::from_raw(width, height, raster.pixels.clone()).unwrap();
    let rgb = image::DynamicImage::ImageRgba8(rgba.clone()).into_rgb8();
    let mut out = std::io::Cursor::new(Vec::new());
    match format {
        ImageFormat::Jpeg => {
            rgb.write_with_encoder(image::codecs::jpeg::JpegEncoder::new_with_quality(&mut out, 98)).unwrap()
        }
        ImageFormat::Png if raster.has_alpha => rgba.write_to(&mut out, image::ImageFormat::Png).unwrap(),
        ImageFormat::Png => rgb.write_to(&mut out, image::ImageFormat::Png).unwrap(),
        ImageFormat::Webp => {
            return webp::Encoder::from_rgba(&raster.pixels, width, height).encode(100.0).to_vec();
        }
        ImageFormat::Avif => {
            let pixels: Vec<_> = rgba.pixels().map(|p| ravif::RGBA8::new(p[0], p[1], p[2], p[3])).collect();
            let picture = ravif::Img::new(&pixels[..], raster.width, raster.height);
            return ravif::Encoder::new()
                .with_quality(97.0)
                .with_speed(9)
                .encode_rgba(picture)
                .unwrap()
                .avif_file;
        }
        ImageFormat::Heic => unimplemented!(),
    }
    out.into_inner()
}

/// EXIF with an orientation and a camera called “SecretLens”.
pub fn secret_exif(orientation: u8) -> Vec<u8> {
    let mut exif = b"MM\0*\0\0\0\x08\0\x02".to_vec();
    exif.extend(b"\x01\x10\0\x02\0\0\0\x0b\0\0\0\x26");
    exif.extend([0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, orientation, 0, 0]);
    exif.extend([0; 4]);
    exif.extend(b"SecretLens\0");
    exif
}

pub fn with_exif(file: Vec<u8>, exif: Vec<u8>) -> Vec<u8> {
    let mut picture = DynImage::from_bytes(file.into()).unwrap().unwrap();
    picture.set_exif(Some(exif.into()));
    picture.encoder().bytes().to_vec()
}

pub fn put(folder: &Path, name: &str, bytes: &[u8]) -> PathBuf {
    let path = folder.join(name);
    fs::write(&path, bytes).unwrap();
    path
}

pub fn names(folder: &Path) -> Vec<String> {
    let mut names: Vec<_> =
        fs::read_dir(folder).unwrap().map(|f| f.unwrap().file_name().into_string().unwrap()).collect();
    names.sort();
    names
}

pub fn contains(bytes: &[u8], wanted: &[u8]) -> bool {
    bytes.windows(wanted.len()).any(|w| w == wanted)
}

pub fn run(input: &Path, recipe: &Recipe) -> Result<Outcome, ShekelError> {
    let kind = MediaKind::of(input).unwrap();
    shekel_kit::run(input, kind, recipe, None, input.parent().unwrap(), &Cancel::default())
}
