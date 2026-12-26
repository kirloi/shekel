//! Shrinks SVG with SVGO, which is JavaScript. It runs in a small engine with nothing
//! connected to it: no files, no network, only text in and text out.

use std::thread;

use resvg::{tiny_skia, usvg};
use rquickjs::{CatchResultExt, Context, Function, Object, Runtime};
use serde_json::{Value, json};

use crate::raster::{Raster, similarity};
use crate::recipe::{QualityMode, Recipe, ShekelError};

/// SVGO 4.1.0's browser build, as `scripts/build-encoders.sh` prepares it.
const SVGO: &str = include_str!("../assets/svgo.js");

pub fn compress(file: &[u8], recipe: &Recipe) -> Result<Vec<u8>, ShekelError> {
    let source = std::str::from_utf8(file).map_err(|_| ShekelError::Unreadable)?;
    let source = source.strip_prefix('\u{feff}').unwrap_or(source);
    let lossless = recipe.mode == QualityMode::Lossless;
    let result = optimize(source, lossless, recipe.keep_metadata)?;
    // Rounding is invisible in nearly every drawing. In the odd one where it isn't, the
    // numbers stay as they were.
    if !lossless
        && let Some(before) = render(source, 512)
        && render(&result, 512).is_none_or(|after| similarity(&before, &after) < 0.98)
    {
        return optimize(source, true, recipe.keep_metadata).map(String::into_bytes);
    }
    Ok(result.into_bytes())
}

fn settings(lossless: bool, keep_metadata: bool) -> Value {
    if lossless {
        let mut plugins = vec!["removeDoctype", "removeXMLProcInst", "removeEditorsNSData", "cleanupAttrs"];
        if !keep_metadata {
            plugins.extend(["removeComments", "removeMetadata"]);
        }
        return json!({ "plugins": plugins });
    }
    // Icon sheets are used by name from other files, so names and parts that look unused
    // from inside have to stay.
    let mut overrides =
        json!({ "cleanupIds": false, "removeHiddenElems": false, "removeUselessDefs": false });
    if keep_metadata {
        overrides["removeMetadata"] = false.into();
        overrides["removeComments"] = false.into();
    }
    json!({
        "multipass": true,
        "plugins": [{ "name": "preset-default", "params": { "overrides": overrides } }],
    })
}

fn optimize(source: &str, lossless: bool, keep_metadata: bool) -> Result<String, ShekelError> {
    let settings = settings(lossless, keep_metadata).to_string();
    let job = || -> Result<String, String> {
        let runtime = Runtime::new().map_err(|e| e.to_string())?;
        runtime.set_max_stack_size(16 << 20);
        let context = Context::full(&runtime).map_err(|e| e.to_string())?;
        context.with(|ctx| {
            let run = || {
                ctx.eval::<(), _>("globalThis.console = { log() {}, warn() {}, error() {} };")?;
                ctx.eval::<(), _>(SVGO)?;
                let run: Function =
                    ctx.eval("(source, settings) => svgo.optimize(source, JSON.parse(settings))")?;
                run.call::<_, Object>((source, settings.as_str()))?.get::<_, String>("data")
            };
            run().catch(&ctx).map_err(|e| e.to_string())
        })
    };
    // Deeply nested drawings need more than the stack threads get.
    thread::scope(|scope| {
        let worker = thread::Builder::new().stack_size(32 << 20).spawn_scoped(scope, job)?;
        let answer = worker.join().unwrap_or_else(|_| Err("it crashed".into()));
        answer.map_err(|reason| {
            let first = reason.lines().next().unwrap_or("no result").to_string();
            ShekelError::ToolFailed("SVGO", first)
        })
    })
}

/// The drawing on white, or `None` if it can't be drawn. Nothing it points at outside
/// itself is opened.
pub fn render(source: &str, side: u32) -> Option<Raster> {
    let options = usvg::Options::default();
    // Looks for them only when a drawing has text, because it is slow.
    let fonts = usvg::FontdbResolver::system();
    let resolvers = usvg::Resolvers {
        image_href: usvg::ImageHrefResolver {
            resolve_string: Box::new(|_, _, _| None),
            ..Default::default()
        },
        font: &fonts,
    };
    let tree = usvg::Tree::from_str(source, &options, &resolvers).ok()?;
    let size = tree.size();
    let scale = side as f32 / size.width().max(size.height());
    let (width, height) = (((size.width() * scale) as u32).max(1), ((size.height() * scale) as u32).max(1));
    let mut canvas = tiny_skia::Pixmap::new(width, height)?;
    canvas.fill(tiny_skia::Color::WHITE);
    resvg::render(&tree, tiny_skia::Transform::from_scale(scale, scale), &mut canvas.as_mut());
    // On white nothing is transparent, so premultiplied and plain pixels are the same.
    Some(Raster::new(width as usize, height as usize, canvas.data().to_vec(), None))
}
