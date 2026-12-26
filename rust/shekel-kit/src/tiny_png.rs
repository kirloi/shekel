//! The TinyPNG API, held to the free monthly allowance.
//!
//! Rule: nothing is uploaded unless TinyPNG has just reported a count that leaves room
//! for it. The count is asked for before every upload, not remembered, because other
//! tools may use the same key. Uploads go one at a time, so two can't both take the last
//! credit. An unknown count means no upload.

use std::sync::Mutex;

use base64::Engine as _;
use base64::prelude::BASE64_STANDARD;
use serde_json::json;

use crate::compressor::Cancel;
use crate::private_session;
use crate::recipe::{ImageFormat, ShekelError};

pub const MONTHLY_CAP: u32 = 500;
const SHRINK: &str = "https://api.tinify.com/shrink";
const OUTPUT: &str = "https://api.tinify.com/";

#[derive(Debug, PartialEq, Eq, thiserror::Error)]
pub enum TinyPngError {
    #[error("Add your TinyPNG API key in Settings.")]
    NoKey,
    #[error("TinyPNG didn’t accept the API key. Check it in Settings.")]
    InvalidKey,
    #[error("Not sent: {0} of {MONTHLY_CAP} free compressions are used this month.")]
    LimitReached(u32),
    #[error("Not sent: TinyPNG didn’t say how many compressions are left. Try again later.")]
    UsageUnknown,
    #[error("TinyPNG can’t write {0}. Choose another format.")]
    Unsupported(&'static str),
    #[error("TinyPNG: {0}")]
    Server(String),
}

#[derive(Clone, Debug)]
pub struct Request {
    pub url: String,
    pub authorization: String,
    /// `None` is a GET.
    pub body: Option<Vec<u8>>,
    pub is_json: bool,
}

#[derive(Clone, Debug, Default)]
pub struct Response {
    pub status: u16,
    pub count: Option<u32>,
    pub location: Option<String>,
    pub body: Vec<u8>,
}

type Transport = Box<dyn Fn(Request) -> Result<Response, String> + Send + Sync>;

pub struct TinyPng {
    authorization: String,
    transport: Transport,
    /// Held for a whole upload, which is what keeps them one at a time.
    turn: Mutex<()>,
    used: Mutex<Option<u32>>,
}

impl TinyPng {
    pub fn new(key: &str) -> Self {
        let agent = private_session::agent();
        Self::with_transport(key, move |request| send(&agent, request))
    }

    pub fn with_transport(
        key: &str, transport: impl Fn(Request) -> Result<Response, String> + Send + Sync + 'static,
    ) -> Self {
        Self {
            authorization: format!("Basic {}", BASE64_STANDARD.encode(format!("api:{key}"))),
            transport: Box::new(transport),
            turn: Mutex::new(()),
            used: Mutex::new(None),
        }
    }

    pub fn used(&self) -> Option<u32> {
        *self.used.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// An empty upload is rejected without being charged, and the answer carries the count.
    pub fn refresh_usage(&self) -> Result<u32, TinyPngError> {
        self.record(None);
        let response = self.call(SHRINK, Some(Vec::new()), false)?;
        if matches!(response.status, 401 | 403) {
            return Err(TinyPngError::InvalidKey);
        }
        response.count.ok_or(TinyPngError::UsageUnknown)
    }

    /// Compresses `data`. Converting to another format costs a second credit.
    pub fn compress(
        &self, data: &[u8], from: ImageFormat, to: ImageFormat, cancel: &Cancel,
    ) -> Result<Vec<u8>, ShekelError> {
        if to == ImageFormat::Heic {
            return Err(TinyPngError::Unsupported(to.label()).into());
        }
        let _turn = self.turn.lock().unwrap_or_else(|e| e.into_inner());
        // Not looked at again: once the upload starts it is paid for.
        cancel.check()?;

        let cost = if from == to { 1 } else { 2 };
        let count = self.refresh_usage()?;
        if count + cost > MONTHLY_CAP {
            return Err(TinyPngError::LimitReached(count).into());
        }
        let response = checked(self.call(SHRINK, Some(data.to_vec()), false)?)?;
        // The key goes with the next request, so the address must be TinyPNG's own.
        let url = response
            .location
            .filter(|l| l.starts_with(OUTPUT))
            .ok_or_else(|| TinyPngError::Server("the answer had no download address".into()))?;

        let body = (from != to).then(|| {
            let mut options = json!({ "convert": { "type": format!("image/{}", to.name()) } });
            if to == ImageFormat::Jpeg {
                options["transform"] = json!({ "background": "white" });
            }
            options.to_string().into_bytes()
        });
        let is_json = body.is_some();
        Ok(checked(self.call(&url, body, is_json)?)?.body)
    }

    fn call(&self, url: &str, body: Option<Vec<u8>>, is_json: bool) -> Result<Response, TinyPngError> {
        let request = Request { url: url.into(), authorization: self.authorization.clone(), body, is_json };
        let response = (self.transport)(request).map_err(TinyPngError::Server)?;
        if response.count.is_some() {
            self.record(response.count);
        }
        Ok(response)
    }

    fn record(&self, count: Option<u32>) {
        *self.used.lock().unwrap_or_else(|e| e.into_inner()) = count;
    }
}

fn checked(response: Response) -> Result<Response, TinyPngError> {
    match response.status {
        200..300 => Ok(response),
        401 | 403 => Err(TinyPngError::InvalidKey),
        status => {
            let answer: Option<serde_json::Value> = serde_json::from_slice(&response.body).ok();
            let message = answer.as_ref().and_then(|a| a.get("message")?.as_str());
            Err(TinyPngError::Server(message.map_or(format!("error {status}"), String::from)))
        }
    }
}

fn send(agent: &ureq::Agent, request: Request) -> Result<Response, String> {
    let answer = match request.body {
        None => agent.get(&request.url).header("Authorization", &request.authorization).call(),
        Some(body) => {
            let kind = if request.is_json { "application/json" } else { "application/octet-stream" };
            agent
                .post(&request.url)
                .header("Authorization", &request.authorization)
                .header("Content-Type", kind)
                .send(&body[..])
        }
    };
    let mut answer = answer.map_err(|e| e.to_string())?;
    let header = |name: &str| answer.headers().get(name)?.to_str().ok().map(String::from);
    let (count, location) = (header("Compression-Count").and_then(|c| c.parse().ok()), header("Location"));
    let status = answer.status().as_u16();
    let body = answer.body_mut().with_config().limit(1 << 30).read_to_vec().map_err(|e| e.to_string())?;
    Ok(Response { status, count, location, body })
}
