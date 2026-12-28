//! Shekel's window for Windows and Linux. The same program is also the worker that
//! compresses one file and ends, so a damaged file can stop a worker but not the app.

#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod commands;
mod key;
mod pictures;
mod shelf;
mod updates;
mod worker;

use tauri::webview::PageLoadEvent;
use tauri::{Emitter, Manager, RunEvent};

fn main() {
    if std::env::args().nth(1).as_deref() == Some(worker::FLAG) {
        std::process::exit(worker::main());
    }
    tauri::Builder::default()
        // First, as it asks for: a second Shekel hands its files to the open one and ends.
        .plugin(tauri_plugin_single_instance::init(|app, args, folder| {
            let _ = app.emit("open", commands::files_in(args, folder.as_ref()));
            if let Some(window) = app.get_webview_window("main") {
                let _ = window.unminimize();
                let _ = window.set_focus();
            }
        }))
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_opener::init())
        .manage(shelf::Shelf::default())
        .manage(worker::Workers::default())
        .manage(updates::Updates::default())
        .register_asynchronous_uri_scheme_protocol("shekel", |context, request, responder| {
            let app = context.app_handle().clone();
            let path = request.uri().path().to_string();
            tauri::async_runtime::spawn(
                async move { responder.respond(pictures::answer(&app, &path).await) },
            );
        })
        // Hidden until there is something in it, or it opens as an empty white window.
        .on_page_load(|view, load| {
            if load.event() == PageLoadEvent::Finished {
                let _ = view.window().show();
            }
        })
        .invoke_handler(tauri::generate_handler![
            commands::startup_files,
            commands::add,
            commands::choose_files,
            commands::choose_folder,
            commands::compress,
            commands::cancel,
            commands::save,
            commands::new_name,
            commands::reveal,
            commands::set_theme,
            updates::check_updates,
            updates::download_update,
            updates::update_on_quit,
            updates::install_update,
            commands::open_page,
            commands::has_key,
            commands::save_key,
            commands::key_usage,
        ])
        .build(tauri::generate_context!())
        .expect("Shekel couldn't start")
        .run(|app, event| {
            if matches!(event, RunEvent::Exit) {
                tauri::async_runtime::block_on(app.state::<worker::Workers>().close());
                app.state::<updates::Updates>().finish();
            }
        });
}
