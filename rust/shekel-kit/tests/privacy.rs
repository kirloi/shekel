//! Files must not carry where or with what they were made, unless asked.

mod common;

use std::fs;
use std::sync::{Arc, Mutex};

use common::*;
use shekel_kit::tiny_png::{Response, TinyPng};
use shekel_kit::{
    Cancel, Engine, ImageFormat, ImageInput, MediaKind, QualityMode, Recipe, webp_without_metadata,
};

#[test]
fn results_carry_no_place() {
    for format in [ImageFormat::Jpeg, ImageFormat::Png, ImageFormat::Webp] {
        for mode in [QualityMode::Automatic, QualityMode::Lossless] {
            for orientation in [1, 6] {
                let photo = with_exif(file(&picture(300, 200, false), format), secret_exif(orientation));
                assert!(contains(&photo, b"SecretLens"));
                let input = put(&folder(), &format!("in.{}", format.file_extension()), &photo);
                let outcome = run(&input, &Recipe { mode, ..Default::default() }).unwrap();
                if !outcome.changed {
                    continue;
                }
                assert!(!contains(&fs::read(&outcome.path).unwrap(), b"SecretLens"), "{format:?} {mode:?}");
                let result = ImageInput::open(&outcome.path).unwrap();
                let shown = if result.orientation >= 5 { result.height } else { result.width };
                assert_eq!(shown, if orientation == 6 { 200 } else { 300 }, "{format:?} {mode:?}");
            }
        }
    }
}

#[test]
fn uploads_carry_no_place() {
    for format in [ImageFormat::Jpeg, ImageFormat::Png, ImageFormat::Webp, ImageFormat::Avif] {
        for orientation in [1, 6] {
            let mut photo = file(&picture(300, 200, false), format);
            if format != ImageFormat::Avif {
                photo = with_exif(photo, secret_exif(orientation));
            }
            let folder = folder();
            let input = put(&folder, &format!("in.{}", format.file_extension()), &photo);
            let sent = Arc::new(Mutex::new(Vec::new()));
            let seen = sent.clone();
            let client = TinyPng::with_transport("test", move |request| {
                if let Some(body) = request.body.filter(|b| !b.is_empty() && request.url.ends_with("/shrink"))
                {
                    *seen.lock().unwrap() = body;
                }
                Ok(Response {
                    status: 200,
                    count: Some(1),
                    location: Some("https://api.tinify.com/output/a".into()),
                    body: b"ok".to_vec(),
                })
            });
            let recipe = Recipe { image_engine: Engine::TinyPng, ..Default::default() };
            let outcome = shekel_kit::run(
                &input,
                MediaKind::Image,
                &recipe,
                Some(&client),
                &folder,
                &Cancel::default(),
            )
            .unwrap();
            assert_eq!(outcome.path.extension().unwrap(), format.file_extension());
            let upload = sent.lock().unwrap().clone();
            assert!(!contains(&upload, b"SecretLens"), "{format:?}");
            assert_eq!(ImageInput::from_bytes(upload).unwrap().orientation, 1);
        }
    }
}

#[test]
fn webp_chunks_are_removed() {
    fn chunk(tag: &[u8], body: &[u8]) -> Vec<u8> {
        let padding = vec![0; body.len() % 2];
        [tag, &[body.len() as u8, 0, 0, 0], body, &padding].concat()
    }
    fn file(chunks: &[Vec<u8>]) -> Vec<u8> {
        let chunks = chunks.concat();
        [b"RIFF", &[chunks.len() as u8 + 4, 0, 0, 0][..], b"WEBP", &chunks].concat()
    }
    let pixels = chunk(b"VP8 ", &[1, 2, 3]);
    let dirty = file(&[
        chunk(b"VP8X", &[0b11100, 0, 0, 0, 1, 0, 0, 1, 0, 0]),
        pixels.clone(),
        chunk(b"EXIF", &[9, 9, 9]),
        chunk(b"XMP ", &[8, 8]),
    ]);
    let clean = file(&[chunk(b"VP8X", &[0b10000, 0, 0, 0, 1, 0, 0, 1, 0, 0]), pixels]);
    assert_eq!(webp_without_metadata(&dirty), Some(clean));
    assert_eq!(webp_without_metadata(b"RIFFxxxxWEBPVP8 \x7f\x7f\x7f\x7f"), None);
    assert_eq!(webp_without_metadata(&[1, 2]), None);
}

#[test]
fn nothing_is_left_behind() {
    let folder = folder();
    let work = folder.join("work");
    let good = put(&folder, "in.png", &file(&picture(300, 200, false), ImageFormat::Png));
    let bad = put(&folder, "bad.jpg", b"nope");
    let run =
        |input| shekel_kit::run(input, MediaKind::Image, &Recipe::default(), None, &work, &Cancel::default());
    let outcome = run(&good).unwrap();
    assert!(run(&bad).is_err());
    assert_eq!(names(&work), [outcome.path.file_name().unwrap().to_str().unwrap()]);
}
