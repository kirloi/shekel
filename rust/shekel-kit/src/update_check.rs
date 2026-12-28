//! Asks GitHub for the latest version. Sends nothing about the user or their files.

use crate::private_session;

use std::fs::File;
use std::io::{self, Read};
use std::path::Path;

pub const PAGE: &str = "https://github.com/kirloi/shekel/releases/latest";
/// Where every file of a release is. An address anywhere else is not taken.
const FILES: &str = "https://github.com/kirloi/shekel/releases/download/";

pub struct Release {
    pub version: String,
    pub files: Vec<Download>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Download {
    pub name: String,
    pub url: String,
    pub size: u64,
}

pub fn latest() -> Option<Release> {
    let mut response = private_session::agent()
        .get("https://api.github.com/repos/kirloi/shekel/releases/latest")
        .call()
        .ok()?;
    if response.status() != 200 {
        return None;
    }
    release(&response.body_mut().read_to_vec().ok()?)
}

pub fn release(answer: &[u8]) -> Option<Release> {
    let version = version(answer)?;
    let answer: serde_json::Value = serde_json::from_slice(answer).ok()?;
    let files = answer.get("assets").and_then(|a| a.as_array()).into_iter().flatten().filter_map(|file| {
        let url = file.get("browser_download_url")?.as_str().filter(|url| url.starts_with(FILES))?;
        let name = file.get("name")?.as_str()?;
        Some(Download { name: name.into(), url: url.into(), size: file.get("size")?.as_u64()? })
    });
    Some(Release { files: files.collect(), version })
}

/// Fetches a file of a release. It has its own name only once it is whole.
pub fn download(file: &Download, to: &Path) -> io::Result<()> {
    if to.metadata().is_ok_and(|m| m.len() == file.size) {
        return Ok(());
    }
    let answer = private_session::download_agent().get(&file.url).call().map_err(io::Error::other)?;
    let part = to.with_extension("part");
    let written =
        io::copy(&mut answer.into_body().into_reader().take(file.size + 1), &mut File::create(&part)?)?;
    if written != file.size {
        return Err(io::ErrorKind::UnexpectedEof.into());
    }
    std::fs::rename(part, to)
}

/// Only digits and dots get through, because the text ends up on screen.
pub fn version(answer: &[u8]) -> Option<String> {
    let answer: serde_json::Value = serde_json::from_slice(answer).ok()?;
    let tag = answer.get("tag_name")?.as_str()?;
    let version = tag.strip_prefix('v').unwrap_or(tag);
    let parts: Vec<_> = version.split('.').collect();
    let digits = |p: &&str| !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit());
    ((2..=4).contains(&parts.len()) && parts.iter().all(digits)).then(|| version.to_string())
}

pub fn is_newer(version: &str, current: &str) -> bool {
    let numbers = |v: &str| -> Vec<u64> {
        let mut n: Vec<u64> = v.split('.').map(|p| p.parse().unwrap_or(0)).collect();
        n.resize(4, 0);
        n
    };
    numbers(version) > numbers(current)
}
