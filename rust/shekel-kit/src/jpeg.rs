//! MozJPEG, the encoder the Mac app runs as `cjpeg` and `jpegtran`.

use std::mem;
use std::os::raw::{c_int, c_ulong};
use std::panic::{AssertUnwindSafe, catch_unwind, resume_unwind};

use img_parts::jpeg::{Jpeg, JpegSegment};
use img_parts::{Bytes, ImageEXIF};
use mozjpeg_sys as ffi;

use crate::metadata::orientation_only;
use crate::raster::Raster;
use crate::recipe::ShekelError;

fn failed(reason: impl ToString) -> ShekelError {
    ShekelError::ToolFailed("MozJPEG", reason.to_string())
}

/// libjpeg reports an error by unwinding, which must not leave this file.
fn guarded<T>(job: impl FnOnce() -> Result<T, ShekelError>) -> Result<T, ShekelError> {
    catch_unwind(AssertUnwindSafe(job)).unwrap_or_else(|panic| {
        Err(failed(panic.downcast_ref::<String>().map_or("the picture couldn’t be written", |s| s)))
    })
}

pub fn encode(raster: &Raster, quality: u8) -> Result<Vec<u8>, ShekelError> {
    guarded(|| {
        let mut jpeg = mozjpeg::Compress::new(mozjpeg::ColorSpace::JCS_RGB);
        jpeg.set_size(raster.width, raster.height);
        jpeg.set_quality(f32::from(quality));
        // What `cjpeg -quality` does: less colour detail the lower the quality.
        let chroma = match quality {
            90.. => (1, 1),
            80..90 => (2, 1),
            _ => (2, 2),
        };
        jpeg.set_chroma_sampling_pixel_sizes(chroma, chroma);
        let mut jpeg = jpeg.start_compress(Vec::new()).map_err(failed)?;
        // Not with the library's own `write_icc_profile`: up to 0.10.13 it numbers the
        // parts from 0 instead of 1, and readers then ignore the profile.
        let parts: Vec<_> = raster.icc.iter().flat_map(|icc| icc.chunks(65_519)).collect();
        for (i, part) in parts.iter().enumerate() {
            let head = [&b"ICC_PROFILE\0"[..], &[i as u8 + 1, parts.len() as u8]].concat();
            jpeg.write_marker(mozjpeg::Marker::APP(2), &[&head, *part].concat());
        }
        jpeg.write_scanlines(&raster.rgb_on_white()).map_err(failed)?;
        jpeg.finish().map_err(failed)
    })
}

/// The same pixels in fewer bytes: `jpegtran -optimize -progressive`. `orientation` goes
/// back in, alone, when the rest of the metadata is left out; without it a rotated
/// photo would show on its side.
pub fn rewrite(file: &[u8], keep_metadata: bool, orientation: u8) -> Result<Vec<u8>, ShekelError> {
    let source = Jpeg::from_bytes(Bytes::copy_from_slice(file)).map_err(|_| ShekelError::Unreadable)?;
    let smaller = guarded(|| Ok(transcode(file)))?;
    let mut result = Jpeg::from_bytes(smaller.into()).map_err(failed)?;

    let kept = source.segments().iter().filter(|s| {
        let is_icc = s.marker() == 0xE2 && s.contents().starts_with(b"ICC_PROFILE\0");
        // MPF points at other pictures after this one by their place in the file, and
        // libjpeg writes JFIF (E0) and Adobe (EE) itself.
        let is_index = s.marker() == 0xE2 && s.contents().starts_with(b"MPF\0");
        let is_note = matches!(s.marker(), 0xE1..=0xED | 0xEF | 0xFE);
        is_icc || (keep_metadata && is_note && !is_index)
    });
    let kept: Vec<JpegSegment> = kept.cloned().collect();
    let segments = result.segments_mut();
    let at = segments.iter().take_while(|s| s.marker() == 0xE0).count();
    segments.splice(at..at, kept);
    if !keep_metadata && orientation != 1 {
        result.set_exif(Some(orientation_only(orientation).into()));
    }
    Ok(result.encoder().bytes().to_vec())
}

extern "C-unwind" fn on_error(info: &mut ffi::jpeg_common_struct) {
    // SAFETY: libjpeg calls this with the error manager it was given.
    let code = unsafe { info.err.as_ref() }.map_or(0, |e| e.msg_code);
    resume_unwind(Box::new(format!("the photo is damaged (code {code})")));
}

extern "C-unwind" fn on_message(_: &mut ffi::jpeg_common_struct, _: c_int) {}

/// Both ends of a transcode. Freed on the way out, also when libjpeg unwinds.
struct Transcode {
    error: ffi::jpeg_error_mgr,
    from: ffi::jpeg_decompress_struct,
    to: ffi::jpeg_compress_struct,
    out: *mut u8,
    size: c_ulong,
}

impl Drop for Transcode {
    fn drop(&mut self) {
        // SAFETY: both were created or are still zeroed, which libjpeg accepts. `out`
        // comes from libjpeg's malloc, or is null.
        unsafe {
            ffi::jpeg_destroy_compress(&mut self.to);
            ffi::jpeg_destroy_decompress(&mut self.from);
            libc::free(self.out.cast());
        }
    }
}

/// Moves the coefficients into a new, progressive file without decoding them.
fn transcode(file: &[u8]) -> Vec<u8> {
    // SAFETY: the structs are plain C data for which zero is the documented start. The
    // box keeps them in place, because libjpeg stores pointers between them, and `file`
    // outlives the call.
    unsafe {
        let mut job: Box<Transcode> = Box::new(mem::zeroed());
        let job = &mut *job;
        ffi::jpeg_std_error(&mut job.error);
        job.error.error_exit = Some(on_error);
        job.error.emit_message = Some(on_message);
        let error = &raw mut job.error;
        job.from.common.err = error;
        job.to.common.err = error;
        ffi::jpeg_CreateDecompress(
            &mut job.from,
            ffi::JPEG_LIB_VERSION,
            mem::size_of::<ffi::jpeg_decompress_struct>(),
        );
        ffi::jpeg_CreateCompress(
            &mut job.to,
            ffi::JPEG_LIB_VERSION,
            mem::size_of::<ffi::jpeg_compress_struct>(),
        );
        ffi::jpeg_mem_src(&mut job.from, file.as_ptr(), file.len() as c_ulong);
        ffi::jpeg_read_header(&mut job.from, 1);
        let coefficients = ffi::jpeg_read_coefficients(&mut job.from);
        ffi::jpeg_copy_critical_parameters(&job.from, &mut job.to);
        job.to.optimize_coding = 1;
        ffi::jpeg_simple_progression(&mut job.to);
        ffi::jpeg_mem_dest(&mut job.to, &mut job.out, &mut job.size);
        ffi::jpeg_write_coefficients(&mut job.to, coefficients);
        ffi::jpeg_finish_compress(&mut job.to);
        ffi::jpeg_finish_decompress(&mut job.from);
        if job.out.is_null() {
            return Vec::new();
        }
        std::slice::from_raw_parts(job.out, job.size as usize).to_vec()
    }
}
