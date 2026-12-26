//! Asks GitHub for the latest version. Sends nothing about the user or their files.

use crate::private_session;

pub const PAGE: &str = "https://github.com/kirloi/shekel/releases/latest";

pub fn latest() -> Option<String> {
    let mut response = private_session::agent()
        .get("https://api.github.com/repos/kirloi/shekel/releases/latest")
        .call()
        .ok()?;
    if response.status() != 200 {
        return None;
    }
    version(&response.body_mut().read_to_vec().ok()?)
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
