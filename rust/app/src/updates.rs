//! A newer Shekel: asked about, fetched, and put in this one's place as it closes.

use std::path::PathBuf;
use std::sync::Mutex;

use serde::Serialize;
use shekel_kit::update_check::{self, Release};
use shekel_kit::update_install::Way;
use tauri::async_runtime::spawn_blocking;
use tauri::{AppHandle, State};

#[derive(Default)]
pub struct Updates(Mutex<Found>);

#[derive(Default)]
struct Found {
    newer: Option<Release>,
    /// The new version on this computer, whole.
    ready: Option<(Way, PathBuf)>,
    /// The user wants every new version, so it goes in when they quit.
    on_quit: bool,
    /// They want it now, and Shekel back after it.
    opens_again: bool,
}

#[derive(Serialize)]
pub struct Update {
    current: &'static str,
    /// `None` when GitHub didn't answer.
    latest: Option<String>,
    is_newer: bool,
    /// Without it there is only the download page.
    can_install: bool,
}

#[tauri::command]
pub async fn check_updates(updates: State<'_, Updates>, ask: bool) -> Result<Update, String> {
    let current = env!("CARGO_PKG_VERSION");
    let found = if ask { spawn_blocking(update_check::latest).await.map_err(text)? } else { None };
    let latest = found.as_ref().map(|r| r.version.clone());
    let newer = found.filter(|r| update_check::is_newer(&r.version, current));
    let can_install = newer.as_ref().is_some_and(|r| file(r).is_some());
    let is_newer = newer.is_some();
    if ask {
        updates.0.lock().unwrap().newer = newer;
    }
    Ok(Update { current, latest, is_newer, can_install })
}

fn file(release: &Release) -> Option<(Way, update_check::Download)> {
    let way = Way::here()?;
    let name = way.file_name(&release.version);
    let file = release.files.iter().find(|f| f.name == name)?.clone();
    Some((way, file))
}

#[tauri::command]
pub async fn download_update(updates: State<'_, Updates>) -> Result<(), String> {
    let (way, to, file) = {
        let found = updates.0.lock().unwrap();
        let release = found.newer.as_ref().ok_or("There is no new version.")?;
        let (way, file) = file(release).ok_or("This Shekel can’t replace itself.")?;
        let to = way.waiting(&release.version).map_err(text)?;
        (way, to, file)
    };
    let new = to.clone();
    spawn_blocking(move || update_check::download(&file, &new))
        .await
        .map_err(text)?
        .map_err(|_| "The new version couldn’t be downloaded. Try again later.")?;
    updates.0.lock().unwrap().ready = Some((way, to));
    Ok(())
}

#[tauri::command]
pub fn update_on_quit(updates: State<Updates>, on: bool) {
    updates.0.lock().unwrap().on_quit = on;
}

#[tauri::command]
pub fn install_update(app: AppHandle, updates: State<Updates>) {
    updates.0.lock().unwrap().opens_again = true;
    app.exit(0);
}

impl Updates {
    /// The last thing Shekel does: the setup closes it if it is still there.
    pub fn finish(&self) {
        let mut found = self.0.lock().unwrap();
        if !(found.on_quit || found.opens_again) {
            return;
        }
        if let Some((way, new)) = found.ready.take() {
            // Nobody is left to tell. The next check offers it again.
            let _ = way.install(&new, found.opens_again);
        }
    }
}

fn text(error: impl std::fmt::Display) -> String {
    error.to_string()
}
