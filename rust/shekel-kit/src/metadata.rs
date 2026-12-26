//! What a file says about itself besides the picture: EXIF, colour profile, AVIF boxes.

use std::io::Cursor;

/// EXIF with nothing in it but the orientation: the rest can hold the place.
pub fn orientation_only(orientation: u8) -> Vec<u8> {
    let mut exif = b"II*\0\x08\0\0\0\x01\0\x12\x01\x03\0\x01\0\0\0".to_vec();
    exif.extend([orientation, 0, 0, 0, 0, 0, 0, 0]);
    exif
}

/// The same EXIF for pixels that are already upright.
pub fn upright(mut exif: Vec<u8>) -> Vec<u8> {
    if let Some(at) = orientation_at(&exif) {
        let one = if exif[0] == b'I' { [1, 0] } else { [0, 1] };
        exif[at..at + 2].copy_from_slice(&one);
    }
    exif
}

/// Where the orientation's value is, in a TIFF structure.
fn orientation_at(exif: &[u8]) -> Option<usize> {
    let little = match exif.get(..4)? {
        b"II*\0" => true,
        b"MM\0*" => false,
        _ => return None,
    };
    let short = |at: usize| {
        let b: [u8; 2] = exif.get(at..at + 2)?.try_into().ok()?;
        Some(usize::from(if little { u16::from_le_bytes(b) } else { u16::from_be_bytes(b) }))
    };
    let b: [u8; 4] = exif.get(4..8)?.try_into().ok()?;
    let table = if little { u32::from_le_bytes(b) } else { u32::from_be_bytes(b) } as usize;
    let entry = (0..short(table)?).map(|i| table + 2 + i * 12).find(|&at| short(at) == Some(0x0112))?;
    exif.get(entry + 8..entry + 10).map(|_| entry + 8)
}

/// What the decoder doesn't say about an AVIF file, read from its boxes.
#[derive(Default)]
pub struct AvifNotes {
    pub icc: Option<Vec<u8>>,
    pub display_p3: bool,
    pub hdr: bool,
    /// Quarter turns, anticlockwise.
    pub turns: u8,
}

impl AvifNotes {
    pub fn read(file: &[u8]) -> Self {
        let mut notes = Self::default();
        // The boxes come before the pixels, in “meta”.
        let Some(meta) = boxes(file).find(|(tag, _)| *tag == b"meta") else { return notes };
        let inside = |body, wanted: &[u8; 4]| boxes(body).find(|(tag, _)| *tag == wanted).map(|b| b.1);
        let properties = meta.1.get(4..).and_then(|b| inside(b, b"iprp")).and_then(|b| inside(b, b"ipco"));
        for (tag, body) in properties.into_iter().flat_map(boxes) {
            match (tag, body.get(..4)) {
                (b"colr", Some(b"prof" | b"rICC")) => notes.icc = Some(body[4..].to_vec()),
                (b"colr", Some(b"nclx")) if body.len() >= 8 => {
                    let (primaries, transfer) = (body[5], body[7]);
                    notes.display_p3 = primaries == 12;
                    notes.hdr = matches!(transfer, 16 | 18);
                }
                (b"irot", _) => notes.turns = body.first().map_or(0, |b| b & 3),
                _ => {}
            }
        }
        notes
    }
}

/// The boxes of an MP4-like file, one after another. Stops at the first broken one.
fn boxes(mut data: &[u8]) -> impl Iterator<Item = (&[u8; 4], &[u8])> {
    std::iter::from_fn(move || {
        let size = u32::from_be_bytes(data.get(..4)?.try_into().ok()?) as usize;
        let tag = data.get(4..8)?.try_into().ok()?;
        let (start, end) = match size {
            0 => (8, data.len()),
            1 => (16, u64::from_be_bytes(data.get(8..16)?.try_into().ok()?).try_into().ok()?),
            size => (8, size),
        };
        let body = data.get(start..end)?;
        data = &data[end..];
        Some((tag, body))
    })
}

/// Removes the EXIF and XMP chunks of a WebP file, a plain list of tagged chunks.
/// `None` if the data isn't a well-formed WebP file.
pub fn webp_without_metadata(bytes: &[u8]) -> Option<Vec<u8>> {
    if bytes.len() <= 12 || &bytes[..4] != b"RIFF" || &bytes[8..12] != b"WEBP" {
        return None;
    }
    let mut out = bytes[..12].to_vec();
    let mut at = 12;
    while at + 8 <= bytes.len() {
        let size = u32::from_le_bytes(bytes[at + 4..at + 8].try_into().ok()?) as usize;
        let end = (at + 8).checked_add(size).filter(|end| *end <= bytes.len())?;
        let padded = (end + size % 2).min(bytes.len());
        let chunk = &bytes[at..padded];
        match &chunk[..4] {
            b"EXIF" | b"XMP " => {}
            b"VP8X" if chunk.len() > 8 => {
                let flags = out.len() + 8;
                out.extend(chunk);
                // The header announces them: bit 3 is EXIF, bit 2 is XMP.
                out[flags] &= !0b1100;
            }
            _ => out.extend(chunk),
        }
        at = padded;
    }
    let total = u32::try_from(out.len() - 8).ok()?;
    out[4..8].copy_from_slice(&total.to_le_bytes());
    Some(out)
}

pub fn is_animated(bytes: &[u8]) -> bool {
    use image::codecs::{png::PngDecoder, webp::WebPDecoder};
    let data = Cursor::new(bytes);
    if bytes.starts_with(b"\x89PNG") {
        PngDecoder::new(data).and_then(|d| d.is_apng()).unwrap_or(false)
    } else if bytes.starts_with(b"RIFF") {
        WebPDecoder::new(data).is_ok_and(|d| d.has_animation())
    } else {
        false
    }
}
