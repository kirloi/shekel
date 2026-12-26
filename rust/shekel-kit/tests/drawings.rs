mod common;

use std::fs;

use common::*;
use shekel_kit::raster::similarity;
use shekel_kit::{QualityMode, Recipe, render_svg};

const DRAWING: &str = r##"<?xml version="1.0" encoding="UTF-8"?>
<!-- Made in SecretApp -->
<svg xmlns="http://www.w3.org/2000/svg" xmlns:sketch="http://www.bohemiancoding.com/sketch/ns" width="100" height="100" viewBox="0 0 100 100">
  <title>A round logo</title>
  <metadata>SecretPlace</metadata>
  <symbol id="icon-unused"><path d="M 0.000000 0.000000 L 10.000000 10.000000"/></symbol>
  <g id="Page-1" sketch:type="MSPage"><g><circle cx="50.000000" cy="50.000000" r="40.123456789" fill="#ff0000"/></g></g>
</svg>
"##;

#[test]
fn looks_the_same() {
    let input = put(&folder(), "in.svg", DRAWING.as_bytes());
    for mode in [QualityMode::Automatic, QualityMode::Lossless] {
        let outcome = run(&input, &Recipe { mode, ..Default::default() }).unwrap();
        assert!(outcome.changed);
        let text = fs::read_to_string(&outcome.path).unwrap();
        assert!(!text.contains("Secret") && !text.contains("sketch:"));
        // Used from outside the file: by name, by screen readers, and to scale.
        for kept in ["icon-unused", "A round logo", "viewBox"] {
            assert!(text.contains(kept), "{kept}");
        }
        let (before, after) = (render_svg(DRAWING, 256).unwrap(), render_svg(&text, 256).unwrap());
        assert!(similarity(&before, &after) > 0.98);
        // A red circle on white, so the comparison isn't between two empty pictures.
        assert_eq!(before.pixels[(128 * 256 + 128) * 4..][..3], [255, 0, 0]);
    }
}

#[test]
fn broken_drawing_fails() {
    let input = put(&folder(), "in.svg", b"<svg><g></svg");
    assert!(run(&input, &Recipe::default()).is_err());
}

#[test]
fn deep_nesting_does_not_crash() {
    let deep = format!(
        r#"<svg xmlns="http://www.w3.org/2000/svg" width="9" height="9">{}<path d="M0 0h9v9"/>{}</svg>"#,
        "<g>".repeat(400),
        "</g>".repeat(400)
    );
    let input = put(&folder(), "in.svg", deep.as_bytes());
    assert!(run(&input, &Recipe::default()).unwrap().changed);
}
