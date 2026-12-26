mod common;

use std::fs;

use common::*;
use shekel_kit::raster::{Raster, similarity};
use shekel_kit::{ImageFormat, ImageInput, QualityMode, Recipe, ShekelError};

fn automatic_is_smaller_and_looks_the_same(format: ImageFormat) {
    let source = file(&picture(700, 500, false), format);
    let input = put(&folder(), &format!("in.{}", format.file_extension()), &source);
    let outcome = run(&input, &Recipe::default()).unwrap();
    assert!(outcome.bytes <= source.len() as u64);
    let result = ImageInput::open(&outcome.path).unwrap();
    assert_eq!(result.format, Some(format));
    assert_eq!((result.width, result.height), (700, 500));
    let before = ImageInput::open(&input).unwrap().raster(None).unwrap();
    let score = similarity(&before, &result.raster(None).unwrap());
    assert!(score > 0.9, "{score}");
}

#[test]
fn automatic_jpeg() {
    automatic_is_smaller_and_looks_the_same(ImageFormat::Jpeg);
}

#[test]
fn automatic_png() {
    automatic_is_smaller_and_looks_the_same(ImageFormat::Png);
}

#[test]
fn automatic_webp() {
    automatic_is_smaller_and_looks_the_same(ImageFormat::Webp);
}

#[test]
fn automatic_avif() {
    automatic_is_smaller_and_looks_the_same(ImageFormat::Avif);
}

#[test]
fn lossless_keeps_every_pixel() {
    let recipe = Recipe { mode: QualityMode::Lossless, ..Default::default() };
    for format in [ImageFormat::Png, ImageFormat::Jpeg] {
        let input = put(&folder(), "in.bin.jpg", &file(&picture(400, 300, false), format));
        let outcome = run(&input, &recipe).unwrap();
        assert!(outcome.changed);
        let pixels = |path| ImageInput::open(path).unwrap().raster(None).unwrap().pixels;
        assert!(pixels(&input) == pixels(&outcome.path), "{format:?}");
    }
}

#[test]
fn manual_quality_sets_the_size() {
    let source = file(&picture(300, 200, false), ImageFormat::Png);
    let input = put(&folder(), "in.png", &source);
    let before = ImageInput::open(&input).unwrap().raster(None).unwrap();
    for format in [ImageFormat::Jpeg, ImageFormat::Png, ImageFormat::Webp, ImageFormat::Avif] {
        let result = |quality| {
            let recipe = Recipe {
                mode: QualityMode::Manual,
                quality,
                image_format: Some(format),
                ..Default::default()
            };
            let outcome = run(&input, &recipe).unwrap();
            let after = ImageInput::open(&outcome.path).unwrap();
            assert_eq!(after.format, Some(format));
            (outcome.bytes, similarity(&before, &after.raster(None).unwrap()))
        };
        let (low, high) = (result(20), result(90));
        assert!(low.0 < high.0 && low.1 < high.1, "{format:?}: {low:?} {high:?}");
        // The ends of the slider, and past them.
        for quality in [0, 1, 100, 255] {
            result(quality);
        }
    }
}

#[test]
fn rotated_photo_comes_out_upright() {
    let photo = with_exif(file(&picture(600, 400, false), ImageFormat::Jpeg), secret_exif(6));
    let input = put(&folder(), "in.jpg", &photo);
    assert_eq!(ImageInput::open(&input).unwrap().orientation, 6);
    for keep_metadata in [false, true] {
        let outcome = run(&input, &Recipe { keep_metadata, ..Default::default() }).unwrap();
        let result = ImageInput::open(&outcome.path).unwrap();
        assert_eq!((result.width, result.height, result.orientation), (400, 600, 1));
    }
}

#[test]
fn resize_and_convert_keep_transparency() {
    let input = put(&folder(), "in.png", &file(&picture(800, 400, true), ImageFormat::Png));
    for format in [ImageFormat::Webp, ImageFormat::Avif, ImageFormat::Png] {
        let recipe = Recipe { image_max_side: Some(200), image_format: Some(format), ..Default::default() };
        let outcome = run(&input, &recipe).unwrap();
        let result = ImageInput::open(&outcome.path).unwrap();
        assert_eq!((result.format, result.width, result.height), (Some(format), 200, 100));
        assert!(result.raster(None).unwrap().has_alpha);
    }
}

#[test]
fn similarity_orders_damage() {
    let picture = picture(400, 400, false);
    assert!(similarity(&picture, &picture) > 0.9999);
    let mut damaged = picture.clone();
    let eighth = damaged.pixels.len() / 8;
    damaged.pixels[..eighth].as_chunks_mut::<4>().0.iter_mut().for_each(|p| p[1] = 128);
    assert!(similarity(&picture, &damaged) < 0.7);
}

#[test]
fn broken_files_say_so() {
    let photo = file(&picture(300, 200, false), ImageFormat::Jpeg);
    let half = &photo[..photo.len() / 2];
    for (name, bytes) in [
        ("in.jpg", &b"not a picture"[..]),
        ("in.png", b"\x89PNG\r\n\x1a\nnope"),
        ("in.avif", b"\0\0\0\x14ftypavif\0\0\0\0avif"),
    ] {
        let input = put(&folder(), name, bytes);
        assert!(matches!(run(&input, &Recipe::default()), Err(ShekelError::Unreadable)), "{name}");
    }
    // Cut short: refused or saved as far as it goes, but never a crash.
    let input = put(&folder(), "half.jpg", half);
    for mode in [QualityMode::Automatic, QualityMode::Lossless] {
        let _ = run(&input, &Recipe { mode, ..Default::default() });
    }
}

#[test]
fn metadata_is_kept_only_when_asked() {
    for format in [ImageFormat::Jpeg, ImageFormat::Png, ImageFormat::Webp] {
        let photo = with_exif(file(&picture(500, 400, false), format), secret_exif(1));
        let input = put(&folder(), &format!("in.{}", format.file_extension()), &photo);
        for keep_metadata in [false, true] {
            let outcome = run(&input, &Recipe { keep_metadata, ..Default::default() }).unwrap();
            assert!(outcome.changed);
            let result = fs::read(&outcome.path).unwrap();
            assert_eq!(contains(&result, b"SecretLens"), keep_metadata, "{format:?}");
        }
    }
}

#[test]
fn never_enlarges() {
    let input = put(&folder(), "in.png", &file(&picture(300, 200, false), ImageFormat::Png));
    let outcome = run(&input, &Recipe { image_max_side: Some(3840), ..Default::default() }).unwrap();
    assert_eq!(ImageInput::open(&outcome.path).unwrap().width, 300);
}

/// A photo from a wide-colour camera keeps its profile, or is converted where the format
/// can't carry one. Either way the colours stay.
#[test]
fn wide_colour_survives() {
    let p3 = moxcms::ColorProfile::new_display_p3().encode().unwrap();
    let source = picture(300, 200, false);
    let mut photo = img_parts::jpeg::Jpeg::from_bytes(file(&source, ImageFormat::Jpeg).into()).unwrap();
    img_parts::ImageICC::set_icc_profile(&mut photo, Some(p3.clone().into()));
    let input = put(&folder(), "in.jpg", &photo.encoder().bytes());
    let wanted = ImageInput::open(&input).unwrap().raster(None).unwrap().into_srgb().unwrap();
    // The conversion does something, or this test would prove nothing.
    assert!(similarity(&source, &wanted) < 1.0 && source.pixels != wanted.pixels);

    for format in [ImageFormat::Jpeg, ImageFormat::Png, ImageFormat::Webp, ImageFormat::Avif] {
        for mode in [QualityMode::Automatic, QualityMode::Lossless] {
            let recipe = Recipe { image_format: Some(format), mode, ..Default::default() };
            let result = ImageInput::open(&run(&input, &recipe).unwrap().path).unwrap().raster(None).unwrap();
            assert_eq!(
                result.icc.is_some(),
                matches!(format, ImageFormat::Jpeg | ImageFormat::Png),
                "{format:?} {mode:?}"
            );
            let result = result.into_srgb().unwrap();
            let mean = |r: &Raster, c: usize| {
                r.pixels.iter().skip(c).step_by(4).map(|v| f64::from(*v)).sum::<f64>() / (300.0 * 200.0)
            };
            for channel in 0..3 {
                let off = (mean(&result, channel) - mean(&wanted, channel)).abs();
                assert!(off < 1.5, "{format:?} {mode:?} channel {channel} is off by {off}");
            }
        }
    }
}
