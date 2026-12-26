//! The worker, as the app runs it: the finished program, in a process of its own.

use std::fs;
use std::io::{Read, Write};
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

use serde_json::{Value, json};

fn folder() -> PathBuf {
    let path = std::env::temp_dir().join("shekel-tests").join(uuid::Uuid::new_v4().to_string());
    fs::create_dir_all(&path).unwrap();
    path
}

fn photo(folder: &std::path::Path, side: u32) -> PathBuf {
    let path = folder.join("in.png");
    let pixel = |x: u32, y: u32| image::Rgb([(x * 7 % 256) as u8, (y * 5 % 256) as u8, (x * y % 256) as u8]);
    image::RgbImage::from_fn(side, side, pixel).save(&path).unwrap();
    path
}

fn start(job: &Value) -> Child {
    let mut command = Command::new(env!("CARGO_BIN_EXE_shekel"));
    let mut worker = command.arg("--job").stdin(Stdio::piped()).stdout(Stdio::piped()).spawn().unwrap();
    writeln!(worker.stdin.as_mut().unwrap(), "{job}").unwrap();
    worker
}

/// The answer and whether it ended well. The input stays open meanwhile, as in the app.
fn finish(mut worker: Child) -> (Vec<u8>, bool) {
    let mut answer = Vec::new();
    worker.stdout.take().unwrap().read_to_end(&mut answer).unwrap();
    (answer, worker.wait().unwrap().success())
}

fn compress(input: &std::path::Path, kind: &str, recipe: Value) -> Value {
    let work = input.parent().unwrap().join("work");
    json!({ "compress": { "input": input, "kind": kind, "recipe": recipe, "key": null, "work": work } })
}

#[test]
fn compresses_with_the_windows_settings() {
    let input = photo(&folder(), 300);
    // Only what the window sends; the rest has defaults.
    let recipe = json!({
        "mode": "manual", "quality": 60, "imageEngine": "local", "imageFormat": "webp", "imageMaxSide": 200,
        "keepMetadata": false,
    });
    let (answer, ended_well) = finish(start(&compress(&input, "image", recipe)));
    assert!(ended_well);
    let answer: Value = serde_json::from_slice(&answer).unwrap();
    let done = &answer["result"]["Ok"];
    let bytes = fs::read(done["path"].as_str().unwrap()).unwrap();
    assert_eq!(&bytes[8..12], b"WEBP");
    assert_eq!(done["bytes"], bytes.len());
    assert_eq!(done["changed"], true);
}

#[test]
fn a_broken_file_is_an_answer() {
    let input = folder().join("in.png");
    fs::write(&input, b"nope").unwrap();
    let (answer, ended_well) = finish(start(&compress(&input, "image", json!({}))));
    assert!(ended_well);
    let answer: Value = serde_json::from_slice(&answer).unwrap();
    assert!(answer["result"]["Err"].as_str().unwrap().starts_with("This file can’t be read."));
}

#[test]
fn makes_pictures() {
    let folder = folder();
    let drawing = folder.join("in.svg");
    fs::write(&drawing, r#"<svg xmlns="http://www.w3.org/2000/svg" width="20" height="10"/>"#).unwrap();
    for (input, side, size) in [
        (photo(&folder, 300), Some(80), (80, 80)),
        (photo(&folder, 300), None, (300, 300)),
        (drawing, Some(80), (80, 40)),
    ] {
        let (png, ended_well) = finish(start(&json!({ "picture": { "input": input, "side": side } })));
        assert!(ended_well);
        assert_eq!(image::load_from_memory(&png).unwrap().into_rgb8().dimensions(), size);
    }
    let (nothing, ended_well) =
        finish(start(&json!({ "picture": { "input": "missing.png", "side": null } })));
    assert!(nothing.is_empty() && !ended_well);
}

/// If the app is gone, nobody is waiting for the result.
#[test]
fn ends_with_the_app() {
    let input = photo(&folder(), 2500);
    let mut worker = start(&compress(&input, "image", json!({ "imageFormat": "avif" })));
    std::thread::sleep(Duration::from_millis(300));
    assert!(worker.try_wait().unwrap().is_none(), "it finished too soon for this test to prove anything");
    drop(worker.stdin.take());
    let began = Instant::now();
    assert_eq!(worker.wait().unwrap().code(), Some(3));
    assert!(began.elapsed() < Duration::from_secs(5));
}
