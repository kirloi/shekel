//! Puts a new version in the place of this one, where that can be done without a password:
//! what the Windows setup installed, and an AppImage. The .msi and the .deb belong to the
//! system, so for those there is only the download page.

use std::path::{Path, PathBuf};
use std::process::Command;
use std::{fs, io};

#[derive(Clone, Debug, PartialEq)]
pub enum Way {
    /// The Windows setup, which knows where it put the app.
    Setup,
    /// One file, wherever the user keeps it.
    AppImage(PathBuf),
}

impl Way {
    /// How this app got here, or None when it can't replace itself.
    pub fn here() -> Option<Way> {
        if !cfg!(target_arch = "x86_64") {
            return None;
        }
        if cfg!(windows) {
            // The .msi leaves no such file.
            let setup = std::env::current_exe().ok()?.with_file_name("uninstall.exe");
            return setup.is_file().then_some(Way::Setup);
        }
        // The AppImage says where it is.
        let image = PathBuf::from(std::env::var_os("APPIMAGE")?);
        image.is_file().then_some(Way::AppImage(image))
    }

    /// The names the installers have in a release.
    pub fn file_name(&self, version: &str) -> String {
        match self {
            Way::Setup => format!("Shekel_{version}_x64-setup.exe"),
            Way::AppImage(_) => format!("Shekel_{version}_amd64.AppImage"),
        }
    }

    /// Where the new one waits. An AppImage waits beside the old one: only on the same disk
    /// can it take its place in one step.
    pub fn waiting(&self, version: &str) -> io::Result<PathBuf> {
        let name = self.file_name(version);
        match self {
            Way::Setup => {
                let folder = std::env::temp_dir().join("Shekel update");
                fs::create_dir_all(&folder)?;
                Ok(folder.join(name))
            }
            Way::AppImage(image) => Ok(image.with_file_name(format!(".{name}"))),
        }
    }

    /// The last thing the app does before it is gone.
    pub fn install(&self, new: &Path, opens_again: bool) -> io::Result<()> {
        match self {
            Way::Setup => {
                let mut setup = Command::new(new);
                // Without windows, and keeping the user's own shortcuts as they are.
                setup.args(["/S", "/UPDATE"]);
                if opens_again {
                    setup.arg("/R");
                }
                setup.spawn().map(drop)
            }
            Way::AppImage(image) => {
                #[cfg(unix)]
                {
                    use std::os::unix::fs::PermissionsExt;
                    fs::set_permissions(new, fs::Permissions::from_mode(0o755))?;
                }
                // The one that is running keeps the old file until it ends.
                fs::rename(new, image)?;
                if opens_again {
                    // Opened too early, it would only wake the one that is closing.
                    let wait = "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; exec \"$2\"";
                    let id = std::process::id().to_string();
                    Command::new("sh").args(["-c", wait, "sh", &id]).arg(image).spawn()?;
                }
                Ok(())
            }
        }
    }
}
