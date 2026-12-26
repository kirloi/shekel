use std::collections::{BTreeMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::time::UNIX_EPOCH;

use crate::recipe::MediaKind;

/// Finds the files that are new in a folder and finished arriving.
pub struct WatchedFolder {
    path: PathBuf,
    /// Files already dealt with. Name, size and date, so a new version counts as new.
    seen: HashSet<String>,
    arriving: HashSet<String>,
}

impl WatchedFolder {
    /// Results go here, inside the folder. Folders inside aren't watched, so results
    /// never come back as new files.
    pub const OUTPUT_NAME: &str = "Compressed";

    pub fn new(path: impl Into<PathBuf>, seen: HashSet<String>) -> Self {
        Self { path: path.into(), seen, arriving: HashSet::new() }
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn seen(&self) -> &HashSet<String> {
        &self.seen
    }

    pub fn output(&self) -> PathBuf {
        self.path.join(Self::OUTPUT_NAME)
    }

    /// What is there now is left alone: only what arrives later gets compressed.
    pub fn ignore_current_files(&mut self) {
        self.seen = self.files().into_keys().collect();
    }

    /// New files whose size and date held still since the last look, and whether others
    /// are still being copied or downloaded.
    pub fn look(&mut self) -> (Vec<PathBuf>, bool) {
        let mut files = self.files();
        self.seen.retain(|key| files.contains_key(key));
        files.retain(|key, _| !self.seen.contains(key));
        let (ready, waiting): (BTreeMap<_, _>, BTreeMap<_, _>) =
            files.into_iter().partition(|(key, _)| self.arriving.contains(key));
        self.arriving = waiting.into_keys().collect();
        self.seen.extend(ready.keys().cloned());
        let mut ready: Vec<_> = ready.into_values().collect();
        ready.sort();
        (ready, !self.arriving.is_empty())
    }

    fn files(&self) -> BTreeMap<String, PathBuf> {
        let mut found = BTreeMap::new();
        for entry in fs::read_dir(&self.path).into_iter().flatten().flatten() {
            let name = entry.file_name().to_string_lossy().into_owned();
            let path = entry.path();
            if name.starts_with('.') || MediaKind::of(&path).is_none() {
                continue;
            }
            // Asked of the file, not the folder's listing, which on Windows can be old
            // while the file is still being written.
            let Ok(meta) = fs::symlink_metadata(&path) else { continue };
            if !meta.is_file() || meta.len() == 0 || is_hidden(&meta) {
                continue;
            }
            let date = meta.modified().ok().and_then(|d| d.duration_since(UNIX_EPOCH).ok());
            let date = date.unwrap_or_default().as_nanos();
            found.insert(format!("{name}|{}|{date}", meta.len()), path);
        }
        found
    }
}

#[cfg(windows)]
fn is_hidden(meta: &fs::Metadata) -> bool {
    std::os::windows::fs::MetadataExt::file_attributes(meta) & 2 != 0
}

#[cfg(not(windows))]
fn is_hidden(_: &fs::Metadata) -> bool {
    false
}
