use super::providers::ProviderId;
use crate::online_http::ConsentRequest;
use reqwest::blocking::{RequestBuilder, Response};
use std::cell::Cell;
use std::sync::Mutex;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

thread_local! {
    static HTTP: Cell<Option<&'static BulkHttp>> = const { Cell::new(None) };
    static TRANSIENT: Cell<bool> = const { Cell::new(false) };
}

const MAX_RETRIES: u32 = 3;
const MAX_WAIT: Duration = Duration::from_secs(10);

pub(super) struct BulkHttp {
    cooldowns: Mutex<[Option<Instant>; 6]>,
}

pub(super) fn install(http: &'static BulkHttp) {
    HTTP.set(Some(http));
}

pub(super) fn active() -> bool {
    HTTP.get().is_some()
}

pub(super) fn mark_transient() {
    if active() {
        TRANSIENT.set(true);
    }
}

pub(super) fn take_transient() -> bool {
    TRANSIENT.replace(false)
}

pub(super) trait ProviderSend {
    #[flutter_rust_bridge::frb(ignore)]
    fn send_for(self, provider: ProviderId) -> Result<Response, String>;
}

impl ProviderSend for RequestBuilder {
    #[flutter_rust_bridge::frb(ignore)]
    fn send_for(self, provider: ProviderId) -> Result<Response, String> {
        let http = HTTP.get();
        let Some(http) = http else {
            return self.send_with_consent();
        };
        let mut first = Some(self);
        let retry = first.as_ref().and_then(RequestBuilder::try_clone);
        let result = http.request(
            provider,
            || {
                !super::cache::is_cancelled(Some(&super::cache::CANCEL_BULK_DOWNLOAD))
                    && crate::api::simple::require_online_consent().is_ok()
            },
            || {
                first
                    .take()
                    .or_else(|| retry.as_ref().and_then(RequestBuilder::try_clone))
                    .ok_or_else(|| "Bulk lyrics request cannot be replayed".to_owned())?
                    .send_with_consent()
            },
            |response| response.status().as_u16(),
            |response| {
                response
                    .headers()
                    .get(reqwest::header::RETRY_AFTER)
                    .and_then(|value| value.to_str().ok())
            },
        );
        if result.as_ref().map_or(true, |response| {
            let status = response.status();
            !status.is_success() && status != reqwest::StatusCode::NOT_FOUND
        }) {
            mark_transient();
        }
        result
    }
}

impl BulkHttp {
    pub(super) fn new() -> Self {
        Self {
            cooldowns: Mutex::new([None; 6]),
        }
    }

    pub(super) fn request<R>(
        &self,
        provider: ProviderId,
        allowed: impl Fn() -> bool,
        mut send: impl FnMut() -> Result<R, String>,
        status: impl Fn(&R) -> u16,
        retry_after: impl Fn(&R) -> Option<&str>,
    ) -> Result<R, String> {
        for attempt in 0..=MAX_RETRIES {
            loop {
                if !allowed() {
                    return Err("Bulk lyrics request stopped".to_owned());
                }
                let remaining = self.cooldowns.lock().unwrap()[provider as usize]
                    .map(|deadline| deadline.saturating_duration_since(Instant::now()))
                    .unwrap_or_default();
                if remaining.is_zero() {
                    break;
                }
                if remaining > MAX_WAIT {
                    return Err("Bulk lyrics provider cooling down".to_owned());
                }
                std::thread::sleep(remaining.min(Duration::from_millis(20)));
            }
            // The transport also checks consent immediately before a real send.
            if !allowed() {
                return Err("Bulk lyrics request stopped".to_owned());
            }
            let response = send()?;
            if status(&response) != 429 {
                return Ok(response);
            }
            let now = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap_or_default();
            let delay = retry_after(&response)
                .and_then(|raw| parse_retry_after(raw, now))
                .unwrap_or_else(|| backoff(attempt, now.subsec_nanos()));
            let instant = Instant::now();
            let deadline = instant
                .checked_add(delay)
                .unwrap_or_else(|| instant + Duration::from_secs(365 * 24 * 60 * 60));
            let mut cooldowns = self.cooldowns.lock().unwrap();
            let slot = &mut cooldowns[provider as usize];
            *slot = Some(slot.map_or(deadline, |previous| previous.max(deadline)));
        }
        Err("Bulk lyrics provider throttled".to_owned())
    }
}

fn backoff(attempt: u32, entropy: u32) -> Duration {
    Duration::from_millis((250_u64 << attempt.min(MAX_RETRIES)) + u64::from(entropy % 151))
}

fn parse_retry_after(value: &str, now: Duration) -> Option<Duration> {
    if let Ok(seconds) = value.trim().parse::<u64>() {
        return Some(Duration::from_secs(seconds));
    }
    // IMF-fixdate, the format HTTP senders generate.
    let mut fields = value.split_ascii_whitespace();
    let weekday = fields.next()?;
    if !["Mon,", "Tue,", "Wed,", "Thu,", "Fri,", "Sat,", "Sun,"].contains(&weekday) {
        return None;
    }
    let day: u64 = fields.next()?.parse().ok()?;
    let month = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    ]
    .iter()
    .position(|&name| Some(name) == fields.clone().next())?;
    fields.next();
    let year_raw = fields.next()?;
    if year_raw.len() != 4 {
        return None;
    }
    let year: u64 = year_raw.parse().ok()?;
    let mut time = fields.next()?.split(':');
    let hour: u64 = time.next()?.parse().ok()?;
    let minute: u64 = time.next()?.parse().ok()?;
    let second: u64 = time.next()?.parse().ok()?;
    if fields.next() != Some("GMT")
        || fields.next().is_some()
        || time.next().is_some()
        || hour > 23
        || minute > 59
        || second > 59
        || year == 0
    {
        return None;
    }
    let leap = |y| y % 4 == 0 && (y % 100 != 0 || y % 400 == 0);
    let lengths = [
        31,
        if leap(year) { 29 } else { 28 },
        31,
        30,
        31,
        30,
        31,
        31,
        30,
        31,
        30,
        31,
    ];
    if day == 0 || day > lengths[month] {
        return None;
    }
    if year < 1970 {
        return Some(Duration::ZERO);
    }
    let days_before_year = |y: u64| 365 * y + y / 4 - y / 100 + y / 400;
    let days = days_before_year(year - 1) - days_before_year(1969)
        + lengths[..month].iter().sum::<u64>()
        + day
        - 1;
    let date = Duration::from_secs(days * 86400 + hour * 3600 + minute * 60 + second);
    Some(date.saturating_sub(now))
}

#[test]
fn retry_after_decodes_delta_seconds_and_http_date() {
    let now = Duration::from_secs(784_111_770);
    assert_eq!(parse_retry_after("12", now), Some(Duration::from_secs(12)));
    assert_eq!(
        parse_retry_after("Sun, 06 Nov 1994 08:49:37 GMT", now),
        Some(Duration::from_secs(7)),
    );
    assert_eq!(
        parse_retry_after("Thu, 31 Feb 1994 08:49:37 GMT", now),
        None
    );
    assert!(backoff(0, 100) < backoff(1, 0));
    assert_ne!(backoff(0, 100), backoff(0, 0));
}

#[test]
fn shared_cooldown_blocks_only_the_throttled_provider() {
    for header in ["3600", "Fri, 31 Dec 9999 23:59:59 GMT"] {
        let http = BulkHttp::new();
        let requests = Cell::new(0);
        let first = http.request(
            ProviderId::Lrclib,
            || true,
            || {
                requests.set(requests.get() + 1);
                Ok(429)
            },
            |status| *status,
            |_| Some(header),
        );
        assert!(first.is_err());
        let second = http.request(
            ProviderId::Lrclib,
            || true,
            || {
                requests.set(requests.get() + 1);
                Ok(200)
            },
            |status| *status,
            |_| None,
        );
        assert!(second.is_err());
        assert_eq!(requests.get(), 1);
        assert_eq!(
            http.request(
                ProviderId::Kugou,
                || true,
                || Ok(200),
                |status| *status,
                |_| None
            ),
            Ok(200),
        );
    }
}

#[test]
fn missing_retry_after_is_bounded_and_wait_can_be_cancelled() {
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::mpsc;

    let http = BulkHttp::new();
    let requests = Cell::new(0);
    let started = Instant::now();
    assert!(http
        .request(
            ProviderId::Lrclib,
            || true,
            || {
                requests.set(requests.get() + 1);
                Ok(429)
            },
            |status| *status,
            |_| None,
        )
        .is_err());
    assert_eq!(requests.get(), 4);
    assert!(started.elapsed() >= Duration::from_millis(1750));

    let http = BulkHttp::new();
    let permit = AtomicBool::new(true);
    let (tx, rx) = mpsc::channel();
    std::thread::scope(|scope| {
        let http = &http;
        let permit = &permit;
        let worker = scope.spawn(move || {
            http.request(
                ProviderId::Lrclib,
                || permit.load(Ordering::SeqCst),
                || {
                    tx.send(()).unwrap();
                    Ok(429)
                },
                |status| *status,
                |_| Some("2"),
            )
        });
        rx.recv().unwrap();
        while http.cooldowns.lock().unwrap()[ProviderId::Lrclib as usize].is_none() {
            std::thread::yield_now();
        }
        let cancelled = Instant::now();
        permit.store(false, Ordering::SeqCst);
        assert!(worker.join().unwrap().is_err());
        assert!(cancelled.elapsed() < Duration::from_millis(350));
        assert!(rx.try_recv().is_err());
    });
}
