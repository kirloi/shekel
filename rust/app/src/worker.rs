//! One job in a process of its own. The job comes in as a line of JSON on the standard
//! input, which then stays open: “cancel” asks it to stop, and when it closes the app is
//! gone and the worker goes too. The answer is JSON for a compression, PNG for a picture.

use std::fs;
use std::io::{BufRead, Cursor, Write};
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::Mutex;
use std::time::Duration;
use std::{collections::HashMap, sync::Arc, thread};

use serde::{Deserialize, Serialize};
use shekel_kit::tiny_png::TinyPng;
use shekel_kit::{Cancel, Engine, ImageInput, MediaKind, Recipe};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::sync::{Notify, RwLock, RwLockReadGuard, Semaphore, watch};

pub const FLAG: &str = "--job";

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Job {
    Compress { input: PathBuf, kind: MediaKind, recipe: Box<Recipe>, key: Option<String>, work: PathBuf },
    Picture { input: PathBuf, side: Option<u32> },
}

#[derive(Serialize, Deserialize)]
pub struct Answer {
    pub result: Result<Finished, String>,
    /// TinyPNG's count for the month, when it was asked.
    pub used: Option<u32>,
}

#[derive(Serialize, Deserialize)]
pub struct Finished {
    pub path: PathBuf,
    pub bytes: u64,
    pub changed: bool,
    pub note: Option<String>,
}

// The worker's side.

pub fn main() -> i32 {
    let mut line = String::new();
    if std::io::stdin().lock().read_line(&mut line).is_err() {
        return 2;
    }
    let Ok(job) = serde_json::from_str::<Job>(&line) else { return 2 };
    let cancel = Cancel::default();
    let asked = cancel.clone();
    thread::spawn(move || {
        for line in std::io::stdin().lock().lines() {
            if line.is_ok_and(|l| l == "cancel") {
                asked.cancel();
            }
        }
        std::process::exit(3);
    });
    // Deeply nested drawings need more than the stack a program starts with.
    let work = thread::Builder::new().stack_size(64 << 20).spawn(move || run(job, &cancel));
    let Some(answer) = work.ok().and_then(|w| w.join().ok()).flatten() else { return 1 };
    let mut out = std::io::stdout().lock();
    if out.write_all(&answer).and_then(|()| out.flush()).is_ok() { 0 } else { 1 }
}

fn run(job: Job, cancel: &Cancel) -> Option<Vec<u8>> {
    match job {
        Job::Picture { input, side } => picture(&input, side),
        Job::Compress { input, kind, recipe, key, work } => {
            let client = key.map(|key| TinyPng::new(&key));
            let result = shekel_kit::run(&input, kind, &recipe, client.as_ref(), &work, cancel);
            let result = result.map_err(|e| e.to_string()).map(|done| Finished {
                path: done.path,
                bytes: done.bytes,
                changed: done.changed,
                note: done.note.map(String::from),
            });
            serde_json::to_vec(&Answer { result, used: client.and_then(|c| c.used()) }).ok()
        }
    }
}

/// A PNG of the file as it looks, no larger than `side`.
fn picture(input: &Path, side: Option<u32>) -> Option<Vec<u8>> {
    let raster = if MediaKind::of(input) == Some(MediaKind::Svg) {
        shekel_kit::render_svg(&fs::read_to_string(input).ok()?, side.unwrap_or(2400))?
    } else {
        ImageInput::open(input).ok()?.raster(side).ok()?.into_srgb().ok()?
    };
    let mut out = Cursor::new(Vec::new());
    image::RgbaImage::from_raw(raster.width as u32, raster.height as u32, raster.pixels)?
        .write_to(&mut out, image::ImageFormat::Png)
        .ok()?;
    Some(out.into_inner())
}

// The app's side.

pub struct Workers {
    /// Where the results wait until they are saved. Private to the user.
    pub folder: PathBuf,
    /// An encoder uses a core each, apart from oxipng.
    files: Semaphore,
    /// One at a time, so two uploads can't both take the last free credit.
    tiny_png: Semaphore,
    pictures: Semaphore,
    running: Mutex<HashMap<u64, Arc<Notify>>>,
    closing: watch::Sender<bool>,
    /// Held by whatever uses the folder, so that closing can wait for it.
    using_folder: RwLock<()>,
}

impl Default for Workers {
    fn default() -> Self {
        let cores = thread::available_parallelism().map_or(4, usize::from);
        Self {
            folder: std::env::temp_dir().join(format!("Shekel-work-{}", std::process::id())),
            files: Semaphore::new((cores / 2).max(2)),
            tiny_png: Semaphore::new(1),
            pictures: Semaphore::new(2),
            running: Mutex::default(),
            closing: watch::Sender::new(false),
            using_folder: RwLock::default(),
        }
    }
}

const CANCELLED: &str = "Cancelled.";
const STOPPED: &str =
    "This file stopped the compressor, so it may be damaged. Check that it opens in another app.";

impl Workers {
    /// `job` is the window's number for this work, to cancel it by. Works even if the
    /// cancelling comes first.
    fn cancelled(&self, job: u64) -> Arc<Notify> {
        self.running.lock().unwrap_or_else(|e| e.into_inner()).entry(job).or_default().clone()
    }

    pub fn cancel(&self, job: u64) {
        self.cancelled(job).notify_one();
    }

    pub async fn use_folder(&self) -> RwLockReadGuard<'_, ()> {
        self.using_folder.read().await
    }

    /// Stops the work and removes the results that wait to be saved. For when the app
    /// closes: they are copies of the user's files. Only ever this Shekel's own folder.
    pub async fn close(&self) {
        self.closing.send_replace(true);
        // A file being saved gets the time to finish.
        let _alone = tokio::time::timeout(Duration::from_secs(5), self.using_folder.write()).await;
        // Windows can hold a file for a moment after the process that wrote it has ended.
        for _ in 0..20 {
            match fs::remove_dir_all(&self.folder) {
                Err(e) if e.kind() != std::io::ErrorKind::NotFound => {
                    tokio::time::sleep(Duration::from_millis(100)).await;
                }
                _ => return,
            }
        }
    }

    pub async fn compress(
        &self, job: u64, input: PathBuf, kind: MediaKind, recipe: Recipe, key: Option<String>,
        started: impl Fn(),
    ) -> Result<Answer, String> {
        let _using = self.use_folder().await;
        let cancelled = self.cancelled(job);
        let mut closing = self.closing.subscribe();
        let answer = tokio::select! {
            answer = self.wait_and_compress(&cancelled, input, kind, recipe, key, started) => answer,
            // Dropping the work ends its process.
            _ = closing.wait_for(|closing| *closing) => Err(CANCELLED.into()),
        };
        self.running.lock().unwrap_or_else(|e| e.into_inner()).remove(&job);
        answer
    }

    async fn wait_and_compress(
        &self, cancelled: &Notify, input: PathBuf, kind: MediaKind, recipe: Recipe, key: Option<String>,
        started: impl Fn(),
    ) -> Result<Answer, String> {
        let uploads = kind == MediaKind::Image && recipe.image_engine == Engine::TinyPng;
        let gate = if uploads { &self.tiny_png } else { &self.files };
        let _place = tokio::select! {
            place = gate.acquire() => place.map_err(|e| e.to_string())?,
            () = cancelled.notified() => return Err(CANCELLED.into()),
        };
        started();
        let key = key.filter(|_| uploads);
        let job = Job::Compress { input, kind, recipe: recipe.into(), key, work: self.folder.clone() };
        let mut worker = Worker::start(&job).await?;
        let answer = tokio::select! {
            answer = worker.answer() => answer,
            () = cancelled.notified() => {
                if !uploads {
                    // Dropping the worker ends it.
                    return Err(CANCELLED.into());
                }
                // Once an upload starts it is paid for, so the result is worth waiting for.
                // Before that, the engine stops by itself.
                worker.ask_to_stop().await;
                worker.answer().await
            }
        };
        answer.and_then(|a| serde_json::from_slice(&a).ok()).ok_or_else(|| STOPPED.into())
    }

    pub async fn picture(&self, input: PathBuf, side: Option<u32>) -> Option<Vec<u8>> {
        let _place = self.pictures.acquire().await.ok()?;
        Worker::start(&Job::Picture { input, side }).await.ok()?.answer().await
    }
}

struct Worker {
    process: tokio::process::Child,
    input: tokio::process::ChildStdin,
    output: tokio::process::ChildStdout,
    answer: Vec<u8>,
}

impl Worker {
    async fn start(job: &Job) -> Result<Self, String> {
        let failed = |e: std::io::Error| format!("Shekel couldn’t start the compressor: {e}");
        let mut command = tokio::process::Command::new(std::env::current_exe().map_err(failed)?);
        command
            .arg(FLAG)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .kill_on_drop(true);
        // Without this a console window flashes for every file.
        #[cfg(windows)]
        command.creation_flags(0x0800_0000);
        let mut process = command.spawn().map_err(failed)?;
        let (Some(mut input), Some(output)) = (process.stdin.take(), process.stdout.take()) else {
            return Err(STOPPED.into());
        };
        let mut line = serde_json::to_vec(job).map_err(|e| e.to_string())?;
        line.push(b'\n');
        input.write_all(&line).await.map_err(failed)?;
        Ok(Self { process, input, output, answer: Vec::new() })
    }

    async fn ask_to_stop(&mut self) {
        let _ = self.input.write_all(b"cancel\n").await;
    }

    /// `None` if it crashed. Can be called again after being interrupted.
    async fn answer(&mut self) -> Option<Vec<u8>> {
        self.output.read_to_end(&mut self.answer).await.ok()?;
        let done = self.process.wait().await.ok()?;
        done.success().then(|| std::mem::take(&mut self.answer))
    }
}
