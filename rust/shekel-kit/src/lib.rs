//! Shekel's engine, with no interface: the Rust counterpart of `Sources/ShekelKit`,
//! for Windows and Linux. `compressor::run` takes a file and a `Recipe` and returns a
//! smaller file in a work folder.

pub mod compressor;
mod image_engine;
mod jpeg;
mod metadata;
mod private_session;
pub mod raster;
pub mod recipe;
pub mod saver;
pub mod tiny_png;
pub mod update_check;
pub mod update_install;
mod vector_engine;
pub mod watched_folder;

pub use compressor::{Cancel, run};
pub use image_engine::ImageInput;
pub use metadata::webp_without_metadata;
pub use recipe::{Engine, ImageFormat, MediaKind, Outcome, QualityMode, Recipe, ShekelError, VideoCodec};
pub use vector_engine::render as render_svg;
