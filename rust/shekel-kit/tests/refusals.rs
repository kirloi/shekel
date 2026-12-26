//! Files Shekel turns down, and jobs that are cancelled: a clear answer, and nothing written.

mod common;

use std::fs;
use std::path::Path;

use common::*;
use shekel_kit::raster::Raster;
use shekel_kit::tiny_png::{TinyPng, TinyPngError};
use shekel_kit::{Cancel, Engine, ImageFormat, ImageInput, MediaKind, QualityMode, Recipe, ShekelError};

fn frames() -> [Raster; 2] {
    let first = picture(60, 40, false);
    let mut second = first.clone();
    second.pixels.reverse();
    second.pixels.as_chunks_mut::<4>().0.iter_mut().for_each(|p| p[3] = 255);
    [first, second]
}

fn animated_png() -> Vec<u8> {
    let mut out = Vec::new();
    let mut encoder = png::Encoder::new(&mut out, 60, 40);
    encoder.set_color(png::ColorType::Rgba);
    encoder.set_animated(2, 0).unwrap();
    encoder.set_frame_delay(1, 10).unwrap();
    let mut writer = encoder.write_header().unwrap();
    for frame in frames() {
        writer.write_image_data(&frame.pixels).unwrap();
    }
    writer.finish().unwrap();
    out
}

fn animated_webp() -> Vec<u8> {
    let config = webp::WebPConfig::new().unwrap();
    let frames = frames();
    let mut encoder = webp::AnimEncoder::new(60, 40, &config);
    for (frame, time) in frames.iter().zip([0, 100]) {
        encoder.add_frame(webp::AnimFrame::from_rgba(&frame.pixels, 60, 40, time));
    }
    encoder.encode().to_vec()
}

/// The boxes of an AVIF file with this transfer function, and no picture inside.
fn avif_boxes(transfer: u8) -> Vec<u8> {
    fn boxed(tag: &[u8; 4], body: &[u8]) -> Vec<u8> {
        [&(body.len() as u32 + 8).to_be_bytes(), &tag[..], body].concat()
    }
    let colour = boxed(b"colr", &[&b"nclx"[..], &[0, 9, 0, transfer, 0, 9, 0x80]].concat());
    let properties = boxed(b"iprp", &boxed(b"ipco", &colour));
    let meta = boxed(b"meta", &[&[0; 4][..], &properties].concat());
    [boxed(b"ftyp", b"avif\0\0\0\0avif"), meta].concat()
}

#[test]
fn unsupported_kinds_say_so() {
    let folder = folder();
    for (name, kind) in [("a.gif", "GIF"), ("a.pdf", "PDF"), ("a.mp4", "Video")] {
        let input = put(&folder, name, b"anything");
        let error = run(&input, &Recipe::default()).unwrap_err();
        assert_eq!(error.to_string(), format!("{kind} isn’t supported on this system yet."));
    }
    assert_eq!(names(&folder), ["a.gif", "a.mp4", "a.pdf"]);
}

#[test]
fn heic_is_neither_read_nor_written() {
    let heic = put(&folder(), "in.heic", b"\0\0\0\x14ftypheic\0\0\0\0heic");
    assert!(matches!(run(&heic, &Recipe::default()), Err(ShekelError::Unsupported("HEIC"))));

    let photo = put(&folder(), "in.png", &file(&picture(60, 40, false), ImageFormat::Png));
    for mode in [QualityMode::Automatic, QualityMode::Manual, QualityMode::Lossless] {
        let recipe = Recipe { image_format: Some(ImageFormat::Heic), mode, ..Default::default() };
        assert!(matches!(run(&photo, &recipe), Err(ShekelError::Unsupported("HEIC"))), "{mode:?}");
    }
}

#[test]
fn hdr_is_refused() {
    // 16 is PQ and 18 is HLG.
    for transfer in [16, 18] {
        let input = put(&folder(), "in.avif", &avif_boxes(transfer));
        assert!(matches!(run(&input, &Recipe::default()), Err(ShekelError::Hdr)), "{transfer}");
    }
    // The same boxes with sRGB's get past that, and fail only for having no picture.
    let input = put(&folder(), "in.avif", &avif_boxes(13));
    assert!(matches!(run(&input, &Recipe::default()), Err(ShekelError::Unreadable)));
}

#[test]
fn animations_are_never_flattened() {
    let convert = Recipe { image_format: Some(ImageFormat::Jpeg), ..Default::default() };
    let resize = Recipe { image_max_side: Some(20), ..Default::default() };
    let png = put(&folder(), "in.png", &animated_png());
    let webp = put(&folder(), "in.webp", &animated_webp());
    for (input, recipe) in
        [(&png, &convert), (&png, &resize), (&webp, &convert), (&webp, &resize), (&webp, &Recipe::default())]
    {
        assert!(ImageInput::open(input).unwrap().animated);
        assert!(matches!(run(input, recipe), Err(ShekelError::Animated)), "{input:?} {recipe:?}");
    }
}

#[test]
fn animated_png_keeps_moving() {
    let input = put(&folder(), "in.png", &animated_png());
    let outcome = run(&input, &Recipe::default()).unwrap();
    assert!(outcome.changed);
    assert!(ImageInput::open(&outcome.path).unwrap().animated);
}

#[test]
fn animations_are_not_uploaded() {
    let client = TinyPng::with_transport("test", |_| panic!("nothing should be sent"));
    let recipe = Recipe { image_engine: Engine::TinyPng, ..Default::default() };
    for (name, bytes) in [("in.png", animated_png()), ("in.webp", animated_webp())] {
        let folder = folder();
        let input = put(&folder, name, &bytes);
        let result =
            shekel_kit::run(&input, MediaKind::Image, &recipe, Some(&client), &folder, &Cancel::default());
        assert!(matches!(result, Err(ShekelError::Animated)), "{name}");
    }
}

#[test]
fn tiny_png_without_a_key_says_so() {
    let input = put(&folder(), "in.png", &file(&picture(60, 40, false), ImageFormat::Png));
    let recipe = Recipe { image_engine: Engine::TinyPng, ..Default::default() };
    assert!(matches!(run(&input, &recipe), Err(ShekelError::TinyPng(TinyPngError::NoKey))));
}

/// `run` doesn't look at the start, so a job already cancelled proves that it looks along
/// the way, with no race against how fast the computer is.
#[test]
fn cancelled_jobs_leave_nothing() {
    let cancel = Cancel::default();
    cancel.cancel();
    let cancelled = |input: &Path, kind, mode| {
        let work = folder().join("work");
        let recipe = Recipe { mode, ..Default::default() };
        let before = fs::read(input).unwrap();
        let result = shekel_kit::run(input, kind, &recipe, None, &work, &cancel);
        assert!(matches!(result, Err(ShekelError::Cancelled)), "{input:?} {mode:?}");
        assert!(!work.exists());
        assert_eq!(fs::read(input).unwrap(), before);
    };
    for mode in [QualityMode::Automatic, QualityMode::Manual, QualityMode::Lossless] {
        for format in [ImageFormat::Jpeg, ImageFormat::Png, ImageFormat::Webp, ImageFormat::Avif] {
            let name = format!("in.{}", format.file_extension());
            let input = put(&folder(), &name, &file(&picture(60, 40, false), format));
            cancelled(&input, MediaKind::Image, mode);
        }
        let drawing =
            br#"<svg xmlns="http://www.w3.org/2000/svg" width="9" height="9"><path d="M0 0h9v9"/></svg>"#;
        cancelled(&put(&folder(), "in.svg", drawing), MediaKind::Svg, mode);
    }
}
