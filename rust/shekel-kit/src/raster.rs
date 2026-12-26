use std::borrow::Cow;

use moxcms::{ColorProfile, DataColorSpace, Layout, TransformOptions};

use crate::recipe::ShekelError;

/// 8-bit RGBA pixels, alpha not premultiplied, upright.
#[derive(Clone)]
pub struct Raster {
    pub width: usize,
    pub height: usize,
    pub pixels: Vec<u8>,
    pub has_alpha: bool,
    /// The colour profile the pixels are in. `None` is sRGB.
    pub icc: Option<Vec<u8>>,
}

impl Raster {
    pub fn new(width: usize, height: usize, pixels: Vec<u8>, icc: Option<Vec<u8>>) -> Self {
        assert_eq!(pixels.len(), width * height * 4);
        // Many PNGs declare an alpha channel and never use it.
        let has_alpha = pixels.as_chunks::<4>().0.iter().any(|p| p[3] != 255);
        Self { width, height, pixels, has_alpha, icc: icc.filter(|p| !is_srgb(p)) }
    }

    pub fn into_srgb(mut self) -> Result<Self, ShekelError> {
        if let Some(icc) = self.icc.take() {
            self.pixels = to_srgb(&icc, &self.pixels).ok_or(ShekelError::Unreadable)?;
        }
        Ok(self)
    }

    /// RGB without alpha. Transparency is flattened on white.
    pub fn rgb_on_white(&self) -> Vec<u8> {
        let mut out = Vec::with_capacity(self.width * self.height * 3);
        for p in self.pixels.as_chunks::<4>().0 {
            let a = u32::from(p[3]);
            out.extend(p[..3].iter().map(|&c| ((u32::from(c) * a + 255 * (255 - a) + 127) / 255) as u8));
        }
        out
    }

    /// A 3 × 3 mosaic of full-resolution tiles from a large image. Quality is searched
    /// on this, because encoding 24 megapixels six times is slow. Tile sides are
    /// multiples of 16 so the seams fall on encoder block edges.
    pub fn sample(&self) -> Cow<'_, Self> {
        const TILE: usize = 512;
        const SIDE: usize = TILE * 3;
        if self.width <= SIDE || self.height <= SIDE {
            return Cow::Borrowed(self);
        }
        let mut pixels = vec![0; SIDE * SIDE * 4];
        for row in 0..3 {
            for column in 0..3 {
                let (x, y) = ((self.width - TILE) * column / 2, (self.height - TILE) * row / 2);
                for line in 0..TILE {
                    let from = ((y + line) * self.width + x) * 4;
                    let to = ((row * TILE + line) * SIDE + column * TILE) * 4;
                    pixels[to..to + TILE * 4].copy_from_slice(&self.pixels[from..from + TILE * 4]);
                }
            }
        }
        Cow::Owned(Self {
            width: SIDE,
            height: SIDE,
            pixels,
            has_alpha: self.has_alpha,
            icc: self.icc.clone(),
        })
    }

    /// Luma on white, 0 to 255.
    fn luma(&self) -> Vec<f32> {
        self.pixels
            .as_chunks::<4>()
            .0
            .iter()
            .map(|p| {
                let a = f32::from(p[3]) / 255.0;
                let y = 0.2126 * f32::from(p[0]) + 0.7152 * f32::from(p[1]) + 0.0722 * f32::from(p[2]);
                y * a + 255.0 * (1.0 - a)
            })
            .collect()
    }
}

fn to_srgb(icc: &[u8], pixels: &[u8]) -> Option<Vec<u8>> {
    let profile = ColorProfile::new_from_slice(icc).ok()?;
    let transform = profile
        .create_transform_8bit(
            Layout::Rgba,
            &ColorProfile::new_srgb(),
            Layout::Rgba,
            TransformOptions::default(),
        )
        .ok()?;
    let mut out = vec![0; pixels.len()];
    transform.transform(pixels, &mut out).ok()?;
    Some(out)
}

/// Whether a profile can be left out: it is sRGB under another name, or it isn't for RGB
/// (the decoder has already turned grey and CMYK into RGB), or it is broken.
fn is_srgb(icc: &[u8]) -> bool {
    match ColorProfile::new_from_slice(icc) {
        Ok(profile) if profile.color_space == DataColorSpace::Rgb => {}
        _ => return true,
    }
    let steps = [0u8, 32, 64, 96, 128, 160, 192, 224, 255];
    let mut cube = Vec::with_capacity(steps.len().pow(3) * 4);
    for r in steps {
        for g in steps {
            cube.extend(steps.iter().flat_map(|&b| [r, g, b, 255]));
        }
    }
    to_srgb(icc, &cube).is_none_or(|out| out.iter().zip(&cube).all(|(a, b)| a.abs_diff(*b) <= 1))
}

/// Structural similarity (SSIM) of the worst twentieth of the picture, 0 to 1. The mean
/// would hide a damaged face in front of a large clean sky.
pub fn similarity(a: &Raster, b: &Raster) -> f64 {
    const WINDOW: usize = 8;
    const STEP: usize = 4;
    const N: f32 = (WINDOW * WINDOW) as f32;
    const C1: f32 = 6.5025;
    const C2: f32 = 58.5225;
    if (a.width, a.height) != (b.width, b.height) {
        return 0.0;
    }
    if a.width < WINDOW || a.height < WINDOW {
        return if a.pixels == b.pixels { 1.0 } else { 0.9 };
    }
    let (p, q) = (a.luma(), b.luma());
    let mut scores = Vec::with_capacity((a.width / STEP) * (a.height / STEP));
    for y in (0..=a.height - WINDOW).step_by(STEP) {
        for x in (0..=a.width - WINDOW).step_by(STEP) {
            let (mut sa, mut sb, mut saa, mut sbb, mut sab) = (0f32, 0f32, 0f32, 0f32, 0f32);
            for j in 0..WINDOW {
                let row = (y + j) * a.width + x;
                for (u, v) in p[row..row + WINDOW].iter().zip(&q[row..row + WINDOW]) {
                    sa += u;
                    sb += v;
                    saa += u * u;
                    sbb += v * v;
                    sab += u * v;
                }
            }
            let (ma, mb) = (sa / N, sb / N);
            let (va, vb) = ((saa / N - ma * ma).max(0.0), (sbb / N - mb * mb).max(0.0));
            let cov = sab / N - ma * mb;
            scores.push(
                ((2.0 * ma * mb + C1) * (2.0 * cov + C2)) / ((ma * ma + mb * mb + C1) * (va + vb + C2)),
            );
        }
    }
    let worst = (scores.len() / 20).max(1);
    scores.select_nth_unstable_by(worst - 1, f32::total_cmp);
    scores[..worst].iter().map(|s| f64::from(*s)).sum::<f64>() / worst as f64
}
