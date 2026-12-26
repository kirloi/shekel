use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::tiny_png::TinyPngError;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum MediaKind {
    Image,
    Gif,
    Svg,
    Pdf,
    Video,
}

impl MediaKind {
    pub fn of(path: &Path) -> Option<Self> {
        let ext = path.extension()?.to_str()?.to_ascii_lowercase();
        Some(match ext.as_str() {
            "jpg" | "jpeg" | "jpe" | "png" | "webp" | "avif" | "heic" | "heif" | "tif" | "tiff" | "bmp" => {
                Self::Image
            }
            "gif" => Self::Gif,
            "svg" => Self::Svg,
            "pdf" => Self::Pdf,
            "mp4" | "m4v" | "mov" | "mkv" | "webm" => Self::Video,
            _ => return None,
        })
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ImageFormat {
    Jpeg,
    Png,
    Webp,
    Avif,
    Heic,
}

impl ImageFormat {
    pub const ALL: [Self; 5] = [Self::Jpeg, Self::Png, Self::Webp, Self::Avif, Self::Heic];

    /// The type comes from the content: a PNG named .jpg must not reach the JPEG code.
    pub fn sniff(bytes: &[u8]) -> Option<Self> {
        if bytes.starts_with(&[0xFF, 0xD8, 0xFF]) {
            return Some(Self::Jpeg);
        }
        if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
            return Some(Self::Png);
        }
        if bytes.len() < 12 {
            return None;
        }
        if &bytes[..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
            return Some(Self::Webp);
        }
        if &bytes[4..8] != b"ftyp" {
            return None;
        }
        // Some AVIF files give the general HEIF brand first and AVIF among the others.
        let size = u32::from_be_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]) as usize;
        let brands = &bytes[8..size.clamp(12, bytes.len())];
        let has = |names: &[&[u8]]| brands.as_chunks::<4>().0.iter().any(|b| names.contains(&&b[..]));
        if has(&[b"avif", b"avis"]) {
            Some(Self::Avif)
        } else if has(&[b"heic", b"heix", b"hevc", b"heim", b"heis", b"mif1", b"msf1"]) {
            Some(Self::Heic)
        } else {
            None
        }
    }

    pub fn file_extension(self) -> &'static str {
        match self {
            Self::Jpeg => "jpg",
            other => other.name(),
        }
    }

    pub fn name(self) -> &'static str {
        match self {
            Self::Jpeg => "jpeg",
            Self::Png => "png",
            Self::Webp => "webp",
            Self::Avif => "avif",
            Self::Heic => "heic",
        }
    }

    pub fn label(self) -> &'static str {
        match self {
            Self::Jpeg => "JPEG",
            Self::Png => "PNG",
            Self::Webp => "WebP",
            Self::Avif => "AVIF",
            Self::Heic => "HEIC",
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum VideoCodec {
    Hevc,
    H264,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum Engine {
    #[serde(rename = "local")]
    Local,
    #[serde(rename = "tinyPNG")]
    TinyPng,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum QualityMode {
    Automatic,
    Manual,
    Lossless,
}

/// Everything that decides how a file is compressed. One recipe applies to the whole batch.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Recipe {
    pub mode: QualityMode,
    /// 1 to 100, used in manual mode.
    pub quality: u8,
    pub image_engine: Engine,
    /// `None` keeps each file's own format.
    pub image_format: Option<ImageFormat>,
    /// Longest side in pixels. `None` keeps the size.
    pub image_max_side: Option<u32>,
    pub keep_metadata: bool,
    #[serde(rename = "pdfDPI")]
    pub pdf_dpi: u32,
    pub video_codec: VideoCodec,
    /// Shortest side in pixels, so 1080 means 1080p in portrait too.
    pub video_max_short_side: Option<u32>,
    pub remove_audio: bool,
}

impl Default for Recipe {
    fn default() -> Self {
        Self {
            mode: QualityMode::Automatic,
            quality: 75,
            image_engine: Engine::Local,
            image_format: None,
            image_max_side: None,
            keep_metadata: false,
            pdf_dpi: 200,
            video_codec: VideoCodec::Hevc,
            video_max_short_side: None,
            remove_audio: false,
        }
    }
}

impl Recipe {
    /// Changes only when a setting that affects this kind of file changes, so
    /// moving the PDF resolution never re-encodes the videos.
    pub fn signature(&self, kind: MediaKind) -> String {
        let quality = if self.mode == QualityMode::Manual { self.quality } else { 0 };
        let base = format!("{:?}/{quality}", self.mode);
        let format = self.image_format.map_or("same", ImageFormat::name);
        let side = self.image_max_side.unwrap_or(0);
        let keep = self.keep_metadata;
        match kind {
            // TinyPNG picks its own quality, so ours is irrelevant to the result.
            MediaKind::Image if self.image_engine == Engine::TinyPng => {
                format!("tiny/{format}/{side}")
            }
            MediaKind::Image => format!("{base}/{format}/{side}/{keep}"),
            MediaKind::Gif => format!("{base}/{side}/{keep}"),
            // Drawings have no quality scale: either cleaned or cleaned without rounding.
            MediaKind::Svg => format!("{}/{keep}", self.mode == QualityMode::Lossless),
            MediaKind::Pdf => format!("{base}/{}", self.pdf_dpi),
            MediaKind::Video => format!(
                "{base}/{:?}/{}/{}/{keep}",
                self.video_codec,
                self.video_max_short_side.unwrap_or(0),
                self.remove_audio
            ),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Outcome {
    pub path: PathBuf,
    pub bytes: u64,
    /// False when nothing smaller could be made; `path` is then the original.
    pub changed: bool,
    /// What the user should know about this result, if anything.
    pub note: Option<&'static str>,
}

#[derive(Debug, thiserror::Error)]
pub enum ShekelError {
    #[error("{0} stopped: {1}")]
    ToolFailed(&'static str, String),
    #[error("This file can’t be read. Check that it opens in another app.")]
    Unreadable,
    #[error("Animated WebP and PNG files can’t be converted yet. GIF works.")]
    Animated,
    #[error("This is an HDR picture, and compressing it here would lose its brightness.")]
    Hdr,
    #[error("{0} isn’t supported on this system yet.")]
    Unsupported(&'static str),
    #[error("Cancelled.")]
    Cancelled,
    #[error(transparent)]
    TinyPng(#[from] TinyPngError),
    #[error("{0}")]
    Io(#[from] std::io::Error),
}
