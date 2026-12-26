//! What the window can ask for.

use std::fs;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use shekel_kit::saver::{self, NamePattern, SaveMode};
use shekel_kit::tiny_png::TinyPng;
use shekel_kit::{Engine, MediaKind, Recipe, update_check};
use tauri::async_runtime::spawn_blocking;
use tauri::ipc::Channel;
use tauri::{AppHandle, State, Theme, WebviewWindow};
use tauri_plugin_dialog::DialogExt;
use tauri_plugin_opener::OpenerExt;

use crate::key;
use crate::shelf::Shelf;
use crate::worker::Workers;

type Answer<T> = Result<T, String>;

fn text(error: impl std::fmt::Display) -> String {
    error.to_string()
}

fn name(path: &Path) -> String {
    path.file_name().unwrap_or_default().to_string_lossy().into_owned()
}

// Files.

#[derive(Serialize)]
pub struct Added {
    files: Vec<File>,
    skipped: usize,
}

#[derive(Serialize)]
pub struct File {
    id: u64,
    path: PathBuf,
    name: String,
    kind: MediaKind,
    bytes: u64,
}

/// The files among a program's arguments, for “Open with” and files dropped on the icon.
pub fn files_in(args: impl IntoIterator<Item = String>, folder: &Path) -> Vec<PathBuf> {
    args.into_iter().skip(1).map(|a| folder.join(a)).filter(|p| p.exists()).collect()
}

#[tauri::command]
pub fn startup_files() -> Vec<PathBuf> {
    files_in(std::env::args(), &std::env::current_dir().unwrap_or_default())
}

#[tauri::command]
pub async fn add(shelf: State<'_, Shelf>, paths: Vec<PathBuf>) -> Answer<Added> {
    let (found, skipped) = spawn_blocking(move || {
        let (mut found, mut skipped) = (Vec::new(), 0);
        for path in paths {
            let path = std::path::absolute(&path).unwrap_or(path);
            if path.is_dir() {
                let mut inside = Vec::new();
                files_inside(&path, &mut inside);
                inside.sort_by_key(|(p, _)| p.to_string_lossy().to_lowercase());
                found.append(&mut inside);
            } else if let Some(kind) = supported(&path) {
                found.push((path, kind));
            } else {
                skipped += 1;
            }
        }
        (found, skipped)
    })
    .await
    .map_err(text)?;
    let files = found.into_iter().map(|(path, kind)| {
        let (id, entry) = shelf.put(&path);
        File { id, name: name(&path), path, kind, bytes: entry.bytes }
    });
    Ok(Added { files: files.collect(), skipped })
}

/// The kinds the engine can compress on this system.
fn supported(path: &Path) -> Option<MediaKind> {
    let heic =
        path.extension().is_some_and(|e| e.eq_ignore_ascii_case("heic") || e.eq_ignore_ascii_case("heif"));
    MediaKind::of(path).filter(|kind| matches!(kind, MediaKind::Image | MediaKind::Svg) && !heic)
}

fn files_inside(folder: &Path, found: &mut Vec<(PathBuf, MediaKind)>) {
    for entry in fs::read_dir(folder).into_iter().flatten().flatten() {
        // A link to a folder isn't followed: it could lead back here.
        let (path, Ok(kind)) = (entry.path(), entry.file_type()) else { continue };
        if entry.file_name().to_string_lossy().starts_with('.') {
            continue;
        }
        if kind.is_dir() {
            files_inside(&path, found);
        } else if let Some(kind) = supported(&path) {
            found.push((path, kind));
        }
    }
}

#[tauri::command]
pub async fn choose_files(window: WebviewWindow) -> Vec<PathBuf> {
    let types = ["jpg", "jpeg", "jpe", "png", "webp", "avif", "tif", "tiff", "bmp", "svg"];
    let chosen = window
        .dialog()
        .file()
        .set_parent(&window)
        .add_filter("Images and drawings", &types)
        .blocking_pick_files();
    chosen.unwrap_or_default().into_iter().filter_map(|f| f.into_path().ok()).collect()
}

#[tauri::command]
pub async fn choose_folder(window: WebviewWindow, title: String) -> Option<PathBuf> {
    let chosen = window.dialog().file().set_parent(&window).set_title(title).blocking_pick_folder();
    chosen?.into_path().ok()
}

#[tauri::command]
pub fn reveal(app: AppHandle, shelf: State<'_, Shelf>, id: u64) -> Answer<()> {
    app.opener().reveal_item_in_dir(shelf.get(id)?.path).map_err(text)
}

// Compressing.

#[derive(Serialize)]
pub struct Compressed {
    /// The new file's number, or the original's when nothing smaller could be made.
    id: u64,
    bytes: u64,
    changed: bool,
    note: Option<String>,
}

#[derive(Serialize)]
pub struct Reply {
    outcome: Option<Compressed>,
    error: Option<String>,
    used: Option<u32>,
}

#[tauri::command]
pub async fn compress(
    shelf: State<'_, Shelf>, workers: State<'_, Workers>, job: u64, id: u64, recipe: Recipe,
    started: Channel<()>,
) -> Answer<Reply> {
    let input = shelf.get(id)?.path;
    let kind = MediaKind::of(&input).ok_or("This kind of file isn’t supported.")?;
    // The password store can ask for permission, so it is read only when it is needed.
    let uploads = recipe.image_engine == Engine::TinyPng;
    let key = if uploads { spawn_blocking(key::read).await.map_err(text)? } else { None };
    let answer = workers
        .compress(job, input, kind, recipe, key, || {
            let _ = started.send(());
        })
        .await?;
    let (outcome, error) = match answer.result {
        Err(reason) => (None, Some(reason)),
        Ok(done) => {
            let id = if done.changed { shelf.put(&done.path).0 } else { id };
            (Some(Compressed { id, bytes: done.bytes, changed: done.changed, note: done.note }), None)
        }
    };
    Ok(Reply { outcome, error, used: answer.used })
}

#[tauri::command]
pub fn cancel(workers: State<'_, Workers>, job: u64) {
    workers.cancel(job);
}

// Saving.

#[derive(Serialize)]
pub struct Saved {
    path: PathBuf,
    name: String,
}

#[tauri::command]
pub async fn save(
    shelf: State<'_, Shelf>, workers: State<'_, Workers>, original: u64, result: u64, mode: SaveMode,
    folder: Option<PathBuf>, pattern: String,
) -> Answer<Saved> {
    let _using = workers.use_folder().await;
    let (original, result) = (shelf.get(original)?, shelf.get(result)?);
    let path = spawn_blocking(move || {
        if mode == SaveMode::Replace && original.changed_on_disk() {
            return Err("It changed after you added it. Try again to compress the new version.".into());
        }
        saver::save(&result.path, &original.path, mode, folder.as_deref(), &NamePattern(pattern))
            .map_err(text)
    })
    .await
    .map_err(text)??;
    Ok(Saved { name: name(&path), path })
}

/// The name a pattern gives, for the example under the field.
#[tauri::command]
pub fn new_name(pattern: String, original: String) -> String {
    NamePattern(pattern).name(&original)
}

// The app itself.

#[tauri::command]
pub fn set_theme(window: WebviewWindow, theme: String) -> Answer<()> {
    let theme = match theme.as_str() {
        "light" => Some(Theme::Light),
        "dark" => Some(Theme::Dark),
        _ => None,
    };
    window.set_theme(theme).map_err(text)
}

#[derive(Serialize)]
pub struct Update {
    current: &'static str,
    /// `None` when GitHub didn't answer.
    latest: Option<String>,
    is_newer: bool,
}

#[tauri::command]
pub async fn check_updates(ask: bool) -> Answer<Update> {
    let current = env!("CARGO_PKG_VERSION");
    let latest = if ask { spawn_blocking(update_check::latest).await.map_err(text)? } else { None };
    let is_newer = latest.as_deref().is_some_and(|v| update_check::is_newer(v, current));
    Ok(Update { current, latest, is_newer })
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Page {
    Download,
    TinyPngKey,
}

#[tauri::command]
pub fn open_page(app: AppHandle, page: Page) -> Answer<()> {
    let address = match page {
        Page::Download => update_check::PAGE,
        Page::TinyPngKey => "https://tinypng.com/developers",
    };
    app.opener().open_url(address, None::<&str>).map_err(text)
}

// TinyPNG.

#[tauri::command]
pub async fn has_key() -> bool {
    spawn_blocking(key::read).await.is_ok_and(|key| key.is_some())
}

#[tauri::command]
pub async fn save_key(key: String) -> Answer<()> {
    spawn_blocking(move || key::write(key.trim())).await.map_err(text)?
}

/// Free: TinyPNG doesn't charge for being asked.
#[tauri::command]
pub async fn key_usage() -> Answer<u32> {
    spawn_blocking(|| {
        let key = key::read().ok_or("Add your TinyPNG API key in Settings.")?;
        TinyPng::new(&key).refresh_usage().map_err(text)
    })
    .await
    .map_err(text)?
}
