//! What the window's pictures load from: `shekel://localhost/<number>/<what>`.

use shekel_kit::ImageFormat;
use tauri::http::{Response, StatusCode, header};
use tauri::{AppHandle, Manager};

use crate::shelf::Shelf;
use crate::worker::Workers;

pub async fn answer(app: &AppHandle, path: &str) -> Response<Vec<u8>> {
    let found = find(app, path).await;
    let status = if found.is_some() { StatusCode::OK } else { StatusCode::NOT_FOUND };
    let (kind, body) = found.unwrap_or(("text/plain", Vec::new()));
    let answer = Response::builder()
        .status(status)
        .header(header::CONTENT_TYPE, kind)
        // The user's pictures stay out of the web view's cache on disk.
        .header(header::CACHE_CONTROL, "no-store")
        .body(body);
    answer.unwrap_or_default()
}

async fn find(app: &AppHandle, path: &str) -> Option<(&'static str, Vec<u8>)> {
    // The window's own function for these addresses encodes the slash.
    let path = path.trim_start_matches('/').replace("%2F", "/");
    let (id, what) = path.split_once('/')?;
    let file = app.state::<Shelf>().get(id.parse().ok()?).ok()?.path;
    let workers = app.state::<Workers>();
    match what {
        "file" => {
            let bytes = tauri::async_runtime::spawn_blocking(move || std::fs::read(file)).await.ok()?.ok()?;
            let kind = match ImageFormat::sniff(&bytes) {
                Some(ImageFormat::Jpeg) => "image/jpeg",
                Some(ImageFormat::Png) => "image/png",
                Some(ImageFormat::Webp) => "image/webp",
                Some(ImageFormat::Avif) => "image/avif",
                _ if bytes.starts_with(b"BM") => "image/bmp",
                // TIFF and the rest: the window then asks for “picture”.
                _ => return None,
            };
            Some((kind, bytes))
        }
        "picture" => Some(("image/png", workers.picture(file, None).await?)),
        "thumb" => Some(("image/png", workers.picture(file, Some(80)).await?)),
        _ => None,
    }
}
