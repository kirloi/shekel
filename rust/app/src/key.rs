//! The TinyPNG key lives in the system's own store (Credential Manager on Windows, the
//! Secret Service on Linux), never in a settings file.

use keyring::{Entry, Error};

fn entry() -> keyring::Result<Entry> {
    Entry::new("io.github.kirloi.shekel", "TinyPNG API key")
}

pub fn read() -> Option<String> {
    entry().ok()?.get_password().ok().filter(|key| !key.is_empty())
}

/// An empty value removes the key.
pub fn write(key: &str) -> Result<(), String> {
    let done = entry().and_then(|entry| {
        if key.is_empty() {
            return match entry.delete_credential() {
                Err(Error::NoEntry) => Ok(()),
                other => other,
            };
        }
        entry.set_password(key)
    });
    done.map_err(|_| {
        "The key couldn’t be saved. Check that this computer’s password store is unlocked.".into()
    })
}
