use std::sync::{Arc, Mutex, mpsc};
use std::thread;
use std::time::Duration;

use shekel_kit::tiny_png::{MONTHLY_CAP, Request, Response, TinyPng, TinyPngError};
use shekel_kit::{Cancel, ImageFormat, ShekelError};

/// Stands in for api.tinify.com and charges like it does.
struct FakeServer {
    count: u32,
    uploads: u32,
    hides_count: bool,
    location: &'static str,
}

impl FakeServer {
    fn new(count: u32) -> Arc<Mutex<Self>> {
        let location = "https://api.tinify.com/output/abc";
        Arc::new(Mutex::new(Self { count, uploads: 0, hides_count: false, location }))
    }

    fn respond(&mut self, request: &Request) -> Response {
        let mut response = Response { status: 200, body: b"ok".to_vec(), ..Default::default() };
        let has_body = request.body.as_ref().is_some_and(|b| !b.is_empty());
        if request.url.ends_with("/shrink") {
            if has_body {
                self.uploads += 1;
                self.count += 1;
                response.status = 201;
                response.location = Some(self.location.into());
            } else {
                response.status = 400;
            }
        } else if has_body {
            self.count += 1;
        }
        response.count = (!self.hides_count).then_some(self.count);
        response
    }
}

fn client(server: &Arc<Mutex<FakeServer>>) -> TinyPng {
    let server = server.clone();
    TinyPng::with_transport("test", move |request| Ok(server.lock().unwrap().respond(&request)))
}

fn compress(client: &TinyPng, to: ImageFormat) -> Result<Vec<u8>, ShekelError> {
    client.compress(&[1, 2, 3], ImageFormat::Png, to, &Cancel::default())
}

fn error(result: Result<Vec<u8>, ShekelError>) -> TinyPngError {
    match result {
        Err(ShekelError::TinyPng(error)) => error,
        other => panic!("{other:?}"),
    }
}

#[test]
fn uses_the_last_free_credit() {
    let server = FakeServer::new(499);
    compress(&client(&server), ImageFormat::Png).unwrap();
    assert_eq!(server.lock().unwrap().count, 500);
}

#[test]
fn refuses_past_the_limit() {
    let server = FakeServer::new(500);
    assert_eq!(error(compress(&client(&server), ImageFormat::Png)), TinyPngError::LimitReached(500));
    assert_eq!(server.lock().unwrap().uploads, 0);
}

#[test]
fn conversion_needs_two_credits() {
    let server = FakeServer::new(499);
    assert_eq!(error(compress(&client(&server), ImageFormat::Webp)), TinyPngError::LimitReached(499));
    assert_eq!(server.lock().unwrap().uploads, 0);
    let roomy = FakeServer::new(498);
    compress(&client(&roomy), ImageFormat::Webp).unwrap();
    assert_eq!(roomy.lock().unwrap().count, 500);
}

#[test]
fn parallel_requests_never_pass_the_limit() {
    let server = FakeServer::new(490);
    let client = client(&server);
    thread::scope(|scope| {
        for i in 0..40 {
            let to = if i % 2 == 0 { ImageFormat::Png } else { ImageFormat::Webp };
            let client = &client;
            scope.spawn(move || compress(client, to));
        }
    });
    let count = server.lock().unwrap().count;
    assert!((MONTHLY_CAP - 1..=MONTHLY_CAP).contains(&count), "{count}");
}

#[test]
fn sees_credits_spent_elsewhere() {
    let server = FakeServer::new(498);
    let client = client(&server);
    compress(&client, ImageFormat::Png).unwrap();
    server.lock().unwrap().count += 1;
    assert_eq!(error(compress(&client, ImageFormat::Png)), TinyPngError::LimitReached(500));
}

#[test]
fn cancelling_keeps_a_paid_result() {
    let server = FakeServer::new(3);
    let (started, uploading) = mpsc::channel();
    let inside = server.clone();
    let client = TinyPng::with_transport("test", move |request| {
        let response = inside.lock().unwrap().respond(&request);
        if response.status == 201 {
            started.send(()).unwrap();
            thread::sleep(Duration::from_millis(50));
        }
        Ok(response)
    });
    let cancel = Cancel::default();
    let result = thread::scope(|scope| {
        let job = scope.spawn(|| client.compress(&[1], ImageFormat::Png, ImageFormat::Png, &cancel));
        uploading.recv().unwrap();
        cancel.cancel();
        job.join().unwrap()
    });
    assert_eq!(result.unwrap(), b"ok");
    // Cancelled before it starts, nothing is spent.
    let again = client.compress(&[1], ImageFormat::Png, ImageFormat::Png, &cancel);
    assert!(matches!(again, Err(ShekelError::Cancelled)));
    assert_eq!(server.lock().unwrap().uploads, 1);
}

#[test]
fn unknown_count_means_no_upload() {
    let server = FakeServer::new(3);
    server.lock().unwrap().hides_count = true;
    assert_eq!(error(compress(&client(&server), ImageFormat::Png)), TinyPngError::UsageUnknown);
    assert_eq!(server.lock().unwrap().uploads, 0);
}

#[test]
fn key_is_not_sent_to_another_host() {
    for location in
        ["https://example.com/output/abc", "https://api.tinify.com.example.com/a", "http://api.tinify.com/a"]
    {
        let server = FakeServer::new(3);
        server.lock().unwrap().location = location;
        assert!(matches!(error(compress(&client(&server), ImageFormat::Png)), TinyPngError::Server(_)));
    }
}

#[test]
fn rejected_key_says_so() {
    for status in [401, 403] {
        // Refused when asked for the count: the picture is never sent.
        let client = TinyPng::with_transport("wrong", move |request| {
            assert!(request.body.is_some_and(|b| b.is_empty()), "the picture was sent");
            Ok(Response { status, ..Default::default() })
        });
        assert_eq!(client.refresh_usage(), Err(TinyPngError::InvalidKey));
        assert_eq!(error(compress(&client, ImageFormat::Png)), TinyPngError::InvalidKey);
        assert_eq!(client.used(), None);
    }
    // Refused later, at the upload itself.
    let client = TinyPng::with_transport("revoked", |request| {
        let status = if request.body.is_some_and(|b| b.is_empty()) { 400 } else { 401 };
        Ok(Response { status, count: Some(3), ..Default::default() })
    });
    assert_eq!(error(compress(&client, ImageFormat::Png)), TinyPngError::InvalidKey);
}
