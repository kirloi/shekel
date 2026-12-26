//! Saving, the watched folder and version numbers.

mod common;

use std::collections::HashSet;
use std::fs;

use common::*;
use shekel_kit::saver::{NamePattern, SaveMode, save};
use shekel_kit::watched_folder::WatchedFolder;
use shekel_kit::{ImageFormat, MediaKind, Recipe, update_check};

fn jpeg(side: usize) -> Vec<u8> {
    file(&picture(side, side, false), ImageFormat::Jpeg)
}

fn pattern(text: &str) -> NamePattern {
    NamePattern(text.into())
}

#[test]
fn never_overwrites() {
    let folder = folder();
    let original = put(&folder, "photo.jpeg", &jpeg(60));
    let result = put(&folder, "r.jpg", &jpeg(40));
    let save = || save(&result, &original, SaveMode::Beside, None, &NamePattern::default()).unwrap();
    assert_eq!(save().file_name().unwrap(), "photo-compact.jpeg");
    assert_eq!(save().file_name().unwrap(), "photo-compact 2.jpeg");
    assert_eq!(fs::read(&original).unwrap(), jpeg(60));
    assert_eq!(fs::read(folder.join("photo-compact 2.jpeg")).unwrap(), jpeg(40));
}

#[test]
fn pattern_names_new_files() {
    for (text, name) in [
        ("web-{name}", "web-photo"),
        ("Holiday", "Holiday"),
        ("../../{name}", "photo"),
        ("..\\C:\\{name}", "Cphoto"),
        ("  ", "photo"),
        ("{name}?. ", "photo"),
        ("nul", "_nul"),
        ("COM1.{name}", "_COM1.photo"),
        ("Company", "Company"),
    ] {
        assert_eq!(pattern(text).name("photo"), name, "{text}");
    }
    let folder = folder();
    let original = put(&folder, "photo.jpg", &jpeg(40));
    for name in ["Holiday.jpg", "Holiday 2.jpg"] {
        let saved = save(&original, &original, SaveMode::Folder, Some(&folder), &pattern("Holiday"));
        assert_eq!(saved.unwrap(), folder.join(name));
    }
}

#[test]
fn replace_takes_the_originals_name() {
    let folder = folder();
    let original = put(&folder, "photo.jpg", &jpeg(60));
    let result = put(&folder, "r.jpg", &jpeg(40));
    let created = fs::metadata(&original).unwrap().created().ok();
    std::thread::sleep(std::time::Duration::from_millis(50));
    let saved = save(&result, &original, SaveMode::Replace, None, &NamePattern::default()).unwrap();
    assert_eq!(saved, original);
    assert_eq!(fs::read(&original).unwrap(), jpeg(40));
    assert_eq!(names(&folder), ["photo.jpg", "r.jpg"]);
    if cfg!(windows) {
        assert_eq!(fs::metadata(&original).unwrap().created().ok(), created);
    }
}

#[test]
fn replace_leaves_nothing_else() {
    let home = folder().join("home");
    fs::create_dir(&home).unwrap();
    let original = put(&home, "photo.png", &file(&picture(30, 20, false), ImageFormat::Png));
    let result = put(&folder(), "r.jpg", &jpeg(30));
    // Another file already has the new name: it isn't touched.
    put(&home, "photo.jpg", &[0; 7]);
    let saved = save(&result, &original, SaveMode::Replace, None, &NamePattern::default()).unwrap();
    assert_eq!(saved, home.join("photo 2.jpg"));
    assert_eq!(fs::read(&saved).unwrap(), jpeg(30));
    assert_eq!(fs::read(home.join("photo.jpg")).unwrap(), [0; 7]);
    assert_eq!(names(&home), ["photo 2.jpg", "photo.jpg"]);
}

#[test]
fn failed_replace_keeps_the_original() {
    let home = folder();
    let original = put(&home, "photo.png", &[0; 100]);
    let missing = folder().join("missing.png");
    assert!(save(&missing, &original, SaveMode::Replace, None, &NamePattern::default()).is_err());
    assert_eq!(fs::read(&original).unwrap(), [0; 100]);
    assert_eq!(names(&home), ["photo.png"]);
}

/// Windows lets only administrators and developers make links, so this runs on Linux.
#[cfg(unix)]
#[test]
fn replace_follows_links() {
    let folder = folder();
    let real = put(&folder, "real.png", &[0; 100]);
    let result = put(&folder, "r.png", &[0; 10]);
    let link = folder.join("link.png");
    std::os::unix::fs::symlink(&real, &link).unwrap();
    save(&result, &link, SaveMode::Replace, None, &NamePattern::default()).unwrap();
    assert_eq!(fs::read(&real).unwrap(), [0; 10]);
    assert_eq!(fs::read_link(&link).unwrap(), real);
}

#[test]
fn only_new_and_finished_files() {
    let folder = folder();
    let ready = |watched: &mut WatchedFolder| {
        let (files, waiting) = watched.look();
        let names: Vec<_> =
            files.iter().map(|f| f.file_name().unwrap().to_str().unwrap().to_string()).collect();
        (names.join(","), waiting)
    };
    let (none, new) = ((String::new(), false), (String::from("new.jpg"), false));
    let arriving = (String::new(), true);

    put(&folder, "old.jpg", &[0; 10]);
    let mut watched = WatchedFolder::new(&folder, HashSet::new());
    watched.ignore_current_files();
    assert_eq!(ready(&mut watched), none);

    put(&folder, "new.jpg", &[0; 10]);
    put(&folder, "notes.txt", &[0; 10]);
    put(&folder, "film.mp4.crdownload", &[0; 10]);
    assert_eq!(ready(&mut watched), arriving);
    // Still growing: not ready yet.
    put(&folder, "new.jpg", &[0; 20]);
    assert_eq!(ready(&mut watched), arriving);
    assert_eq!(ready(&mut watched), new);
    assert_eq!(ready(&mut watched), none);

    // Results are in a folder inside, which isn't watched.
    fs::create_dir(watched.output()).unwrap();
    put(&watched.output(), "new.jpg", &[0; 5]);
    assert_eq!(ready(&mut watched), none);

    // After a restart it knows what it did, and finds what came meanwhile.
    put(&folder, "later.png", &[0; 10]);
    let mut again = WatchedFolder::new(&folder, watched.seen().clone());
    again.look();
    assert_eq!(ready(&mut again).0, "later.png");
}

#[test]
fn versions() {
    assert!(update_check::is_newer("1.10.0", "1.9.2"));
    assert!(!update_check::is_newer("1.1.0", "1.1.0"));
    assert!(!update_check::is_newer("1.0.9", "1.1.0"));
    let version = |tag: &str| update_check::version(format!(r#"{{"tag_name":"{tag}"}}"#).as_bytes());
    assert_eq!(version("v1.2.3").as_deref(), Some("1.2.3"));
    assert_eq!(version("v1.2 Click here"), None);
    assert_eq!(update_check::version(b"no"), None);
}

#[test]
fn kinds() {
    let kind = |ext: &str| MediaKind::of(format!("/a.{ext}").as_ref());
    assert_eq!(kind("GIF"), Some(MediaKind::Gif));
    assert_eq!(kind("svg"), Some(MediaKind::Svg));
    assert_eq!(kind("mkv"), Some(MediaKind::Video));
    assert_eq!(kind("WebM"), Some(MediaKind::Video));
    assert_eq!(kind("txt"), None);
}

#[test]
fn a_setting_changes_only_its_own_kind() {
    let plain = Recipe::default();
    let sharper = Recipe { pdf_dpi: 300, ..Default::default() };
    assert_ne!(plain.signature(MediaKind::Pdf), sharper.signature(MediaKind::Pdf));
    assert_eq!(plain.signature(MediaKind::Video), sharper.signature(MediaKind::Video));
}
