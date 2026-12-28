//! A new version is fetched only from Shekel's own releases, and takes the place of the old one.

use shekel_kit::update_check::release;
use shekel_kit::update_install::Way;

#[test]
fn only_files_of_its_own_releases_are_offered() {
    let own = "https://github.com/kirloi/shekel/releases/download/v9.0.0/Shekel_9.0.0_x64-setup.exe";
    let answer = format!(
        r#"{{"tag_name":"v9.0.0","assets":[
            {{"name":"Shekel_9.0.0_x64-setup.exe","browser_download_url":"{own}","size":7}},
            {{"name":"Shekel_9.0.0_amd64.AppImage","browser_download_url":"https://example.com/a","size":7}},
            {{"name":"no size","browser_download_url":"{own}"}}]}}"#
    );
    let found = release(answer.as_bytes()).unwrap();
    assert_eq!(found.version, "9.0.0");
    assert_eq!(found.files.len(), 1);
    assert_eq!((found.files[0].url.as_str(), found.files[0].size), (own, 7));
    assert_eq!(found.files[0].name, Way::Setup.file_name("9.0.0"));
    assert!(release(br#"{"tag_name":"v9.0.0"}"#).unwrap().files.is_empty());
    assert!(release(b"no").is_none());
}

#[test]
fn an_app_image_takes_the_place_of_the_old_one() {
    let folder = std::env::temp_dir().join(format!("shekel-image-{}", std::process::id()));
    std::fs::create_dir_all(&folder).unwrap();
    let image = folder.join("My Shekel.AppImage");
    std::fs::write(&image, "old").unwrap();
    let way = Way::AppImage(image.clone());
    let new = way.waiting("9.0.0").unwrap();
    assert_eq!(new.parent(), image.parent());
    std::fs::write(&new, "new").unwrap();
    way.install(&new, false).unwrap();
    assert_eq!(std::fs::read_to_string(&image).unwrap(), "new");
    assert!(!new.exists());
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(image.metadata().unwrap().permissions().mode() & 0o777, 0o755);
    }
}

#[test]
#[ignore = "downloads the last release from GitHub"]
fn github_hands_over_a_whole_file() {
    let found = shekel_kit::update_check::latest().unwrap();
    let file = found.files.iter().min_by_key(|f| f.size).unwrap();
    let to = std::env::temp_dir().join(format!("shekel-{}-{}", std::process::id(), file.name));
    shekel_kit::update_check::download(file, &to).unwrap();
    assert_eq!(to.metadata().unwrap().len(), file.size);
}
