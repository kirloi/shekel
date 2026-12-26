use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard};
use std::time::SystemTime;

/// The files the window knows, by number. The window can only ask for these, so a
/// mistake there can't read or write anything else.
#[derive(Default)]
pub struct Shelf(Mutex<(u64, HashMap<u64, Entry>)>);

#[derive(Clone)]
pub struct Entry {
    pub path: PathBuf,
    pub bytes: u64,
    modified: Option<SystemTime>,
}

impl Entry {
    fn read(path: PathBuf) -> Self {
        let meta = fs::metadata(&path).ok();
        let bytes = meta.as_ref().map_or(0, fs::Metadata::len);
        Self { path, bytes, modified: meta.and_then(|m| m.modified().ok()) }
    }

    /// Edited since it was added, so a result was made from an older version.
    pub fn changed_on_disk(&self) -> bool {
        let now = Self::read(self.path.clone());
        (now.bytes, now.modified) != (self.bytes, self.modified)
    }
}

impl Shelf {
    fn lock(&self) -> MutexGuard<'_, (u64, HashMap<u64, Entry>)> {
        self.0.lock().unwrap_or_else(|e| e.into_inner())
    }

    pub fn put(&self, path: &Path) -> (u64, Entry) {
        let entry = Entry::read(path.into());
        let mut shelf = self.lock();
        shelf.0 += 1;
        let id = shelf.0;
        shelf.1.insert(id, entry.clone());
        (id, entry)
    }

    pub fn get(&self, id: u64) -> Result<Entry, String> {
        self.lock().1.get(&id).cloned().ok_or_else(|| "This file is no longer in the list.".into())
    }
}
