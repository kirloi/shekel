use std::fs;
use std::path::Path;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use uuid::Uuid;

use crate::image_engine::{ImageEngine, ImageInput};
use crate::recipe::{Engine, ImageFormat, MediaKind, Outcome, Recipe, ShekelError};
use crate::tiny_png::{TinyPng, TinyPngError};
use crate::vector_engine;

/// Asks a job to stop. It stops between steps, never in the middle of one.
#[derive(Clone, Default)]
pub struct Cancel(Arc<AtomicBool>);

impl Cancel {
    pub fn cancel(&self) {
        self.0.store(true, Ordering::Relaxed);
    }

    pub fn check(&self) -> Result<(), ShekelError> {
        if self.0.load(Ordering::Relaxed) { Err(ShekelError::Cancelled) } else { Ok(()) }
    }
}

/// The one way in: takes a file and a recipe, and returns a smaller file in the
/// work folder. It never writes next to the original; see `saver` for that.
pub fn run(
    input: &Path, kind: MediaKind, recipe: &Recipe, tiny_png: Option<&TinyPng>, work: &Path, cancel: &Cancel,
) -> Result<Outcome, ShekelError> {
    let before = fs::metadata(input)?.len();
    let (bytes, extension, must_keep) = match kind {
        MediaKind::Image => {
            let image = ImageInput::open(input)?;
            let engine = ImageEngine { cancel };
            // A new format or size was asked for, so it is delivered even when larger.
            let must_keep = image.needs_resize(recipe.image_max_side)
                || recipe.image_format.is_some_and(|f| Some(f) != image.format);
            if recipe.image_engine == Engine::TinyPng {
                let client = tiny_png.ok_or(TinyPngError::NoKey)?;
                let (upload, from) = engine.tiny_png_upload(&image, recipe)?;
                // The original's own format, even when the upload had to be another one.
                let own = image.format.filter(|f| *f != ImageFormat::Heic);
                let to = recipe.image_format.or(own).unwrap_or(from);
                let data = client.compress(&upload, from, to, cancel)?;
                (Some(data), to.file_extension(), must_keep)
            } else {
                let (data, format) = engine.compress(&image, recipe)?;
                (data, format.file_extension(), must_keep)
            }
        }
        MediaKind::Svg => (Some(vector_engine::compress(&fs::read(input)?, recipe)?), "svg", false),
        MediaKind::Gif => return Err(ShekelError::Unsupported("GIF")),
        MediaKind::Pdf => return Err(ShekelError::Unsupported("PDF")),
        MediaKind::Video => return Err(ShekelError::Unsupported("Video")),
    };
    cancel.check()?;

    if let Some(bytes) = bytes {
        let after = bytes.len() as u64;
        if after == 0 {
            return Err(ShekelError::Unreadable);
        }
        if after < before || must_keep {
            private_folder(work)?;
            let path = work.join(format!("{}.{extension}", Uuid::new_v4()));
            fs::write(&path, bytes)?;
            let note = (after >= before).then_some("Larger than the original");
            return Ok(Outcome { path, bytes: after, changed: true, note });
        }
    }
    Ok(Outcome {
        path: input.to_path_buf(),
        bytes: before,
        changed: false,
        note: Some("Already as small as it gets"),
    })
}

/// Readable only by its user. On Windows the temporary folder already is.
fn private_folder(path: &Path) -> std::io::Result<()> {
    let mut builder = fs::DirBuilder::new();
    builder.recursive(true);
    #[cfg(unix)]
    std::os::unix::fs::DirBuilderExt::mode(&mut builder, 0o700);
    builder.create(path)
}
