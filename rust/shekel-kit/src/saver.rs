use std::fs::{self, File};
use std::io;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::recipe::{ImageFormat, MediaKind};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum SaveMode {
    /// Next to the original, under a new name.
    Beside,
    /// In a chosen folder, under a new name.
    Folder,
    /// Over the original, which is gone.
    Replace,
}

/// The name of a new file. “{name}” stands for the original's name, so one pattern
/// works for a whole batch; without it every file gets the same name and `save`
/// numbers them.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct NamePattern(pub String);

impl Default for NamePattern {
    fn default() -> Self {
        Self("{name}-compact".into())
    }
}

impl NamePattern {
    pub fn name(&self, original: &str) -> String {
        // A slash or colon would point to another folder, a leading dot hides the file,
        // and Windows refuses the rest. Removed everywhere, so a name made on Linux
        // still works on a shared disk.
        let safe: String =
            self.0.chars().filter(|c| !c.is_control() && !r#"/\:*?"<>|"#.contains(*c)).collect();
        let name = safe.replace("{name}", original);
        // Windows drops dots and spaces from the end by itself.
        let name = name.trim().trim_start_matches('.').trim_end_matches(['.', ' ']);
        match name {
            "" => original.to_string(),
            name if is_device(name) => format!("_{name}"),
            name => name.to_string(),
        }
    }
}

/// Names Windows keeps for devices, with any extension.
fn is_device(name: &str) -> bool {
    let stem = name.split('.').next().unwrap_or("").trim_end().to_ascii_uppercase();
    let numbered =
        |prefix| stem.strip_prefix(prefix).is_some_and(|n: &str| n.len() == 1 && "123456789".contains(n));
    ["CON", "PRN", "AUX", "NUL"].contains(&stem.as_str()) || numbered("COM") || numbered("LPT")
}

/// Copies a result to its destination and returns where it went. Only `Replace`
/// touches an original, and no mode overwrites any other file.
pub fn save(
    result: &Path, original: &Path, mode: SaveMode, folder: Option<&Path>, pattern: &NamePattern,
) -> io::Result<PathBuf> {
    // photo.jpeg stays .jpeg when the format hasn't changed.
    let ext = if same_type(original, result) { extension(original) } else { extension(result) };
    let name = stem(original);
    match mode {
        SaveMode::Beside | SaveMode::Folder => {
            let home = parent(original);
            let directory = if mode == SaveMode::Folder { folder.unwrap_or(home) } else { home };
            copy_to_free(result, original, directory, &pattern.name(&name), &ext)
        }
        SaveMode::Replace => {
            // A link is followed: the file is replaced, not the link.
            let real = if original.is_symlink() { fs::canonicalize(original)? } else { original.into() };
            let home = parent(&real);
            // The copy lands next to it first, so a full disk or a crash leaves the
            // original whole.
            let landing = copy_to_free(result, &real, home, &format!(".{name}-shekel"), &ext)?;
            let done = if ext == extension(&real) {
                swap(&real, &landing).map(|()| real.clone())
            } else {
                // A new format has a new name, so the original goes once the new file is there.
                move_to_free(&landing, home, &stem(&real), &ext)
                    .and_then(|target| fs::remove_file(&real).map(|()| target))
            };
            if done.is_err() {
                let _ = fs::remove_file(&landing);
            }
            done
        }
    }
}

fn parent(path: &Path) -> &Path {
    path.parent().filter(|p| !p.as_os_str().is_empty()).unwrap_or(Path::new("."))
}

fn stem(path: &Path) -> String {
    path.file_stem().unwrap_or_default().to_string_lossy().into_owned()
}

fn extension(path: &Path) -> String {
    path.extension().unwrap_or_default().to_string_lossy().into_owned()
}

fn same_type(a: &Path, b: &Path) -> bool {
    if MediaKind::of(a) != Some(MediaKind::Image) {
        return extension(a).eq_ignore_ascii_case(&extension(b));
    }
    let format = |path: &Path| -> Option<ImageFormat> {
        let mut start = Vec::new();
        io::Read::read_to_end(&mut io::Read::take(File::open(path).ok()?, 64), &mut start).ok()?;
        ImageFormat::sniff(&start)
    };
    match (format(a), format(b)) {
        (None, None) => extension(a).eq_ignore_ascii_case(&extension(b)),
        (a, b) => a == b,
    }
}

/// “name.ext”, then “name 2.ext” and so on.
fn candidates(directory: &Path, name: &str, ext: &str) -> impl Iterator<Item = PathBuf> {
    (1u32..).map(move |n| {
        let number = if n == 1 { String::new() } else { format!(" {n}") };
        directory.join(format!("{name}{number}.{ext}"))
    })
}

/// The file is created only if the name is free, in one step, so nothing that appears
/// meanwhile is overwritten.
fn copy_to_free(
    result: &Path, original: &Path, directory: &Path, name: &str, ext: &str,
) -> io::Result<PathBuf> {
    let mut source = File::open(result)?;
    for target in candidates(directory, name, ext) {
        let mut file = match File::create_new(&target) {
            Ok(file) => file,
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(e),
        };
        let written = io::copy(&mut source, &mut file).and_then(|_| file.sync_all());
        drop(file);
        if let Err(error) = written {
            let _ = fs::remove_file(&target);
            return Err(error);
        }
        #[cfg(unix)]
        if let Ok(meta) = fs::metadata(original) {
            let _ = fs::set_permissions(&target, meta.permissions());
        }
        #[cfg(not(unix))]
        let _ = original;
        return Ok(target);
    }
    unreachable!("the names never run out")
}

fn move_to_free(from: &Path, directory: &Path, name: &str, ext: &str) -> io::Result<PathBuf> {
    for target in candidates(directory, name, ext) {
        // Takes the name first; the move then replaces only our own empty file.
        match File::create_new(&target) {
            Ok(_) => {}
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(e),
        }
        return match fs::rename(from, &target) {
            Ok(()) => Ok(target),
            Err(error) => {
                let _ = fs::remove_file(&target);
                Err(error)
            }
        };
    }
    unreachable!("the names never run out")
}

/// Puts `new` in the place of `old` in one step. On Windows this keeps the original's
/// creation date and permissions, as macOS does.
#[cfg(windows)]
fn swap(old: &Path, new: &Path) -> io::Result<()> {
    use std::os::windows::ffi::OsStrExt;
    use windows_sys::Win32::Storage::FileSystem::ReplaceFileW;
    let wide = |p: &Path| p.as_os_str().encode_wide().chain([0]).collect::<Vec<u16>>();
    let (old, new) = (wide(old), wide(new));
    // SAFETY: both are null-terminated and outlive the call; the other pointers may be null.
    let done = unsafe {
        ReplaceFileW(old.as_ptr(), new.as_ptr(), std::ptr::null(), 0, std::ptr::null(), std::ptr::null())
    };
    if done == 0 { Err(io::Error::last_os_error()) } else { Ok(()) }
}

#[cfg(not(windows))]
fn swap(old: &Path, new: &Path) -> io::Result<()> {
    fs::rename(new, old)
}
