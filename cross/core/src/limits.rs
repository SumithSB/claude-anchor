//! Live rate limits from api.anthropic.com/api/oauth/usage with the CLI's own token (never refreshed).
//! Port of Limits.swift `fetchLimits`, `parseLimits`, fresh/overflow evaluation.

use crate::model::{Account, Config, LimitWindow, Limits};
use crate::paths::Paths;
use crate::creds;
use serde_json::Value;
use std::collections::HashMap;
use std::sync::{LazyLock, Mutex};
use std::time::Duration;

/// A reading younger than this is shown as is after a failed check: no dimming, no note.
const QUIET_SECS: i64 = 600;

/// Why a check failed.
#[derive(Clone, Copy, PartialEq, Debug)]
enum Fail { Offline, Limited, Server }

impl Fail {
    fn why(self) -> &'static str {
        match self {
            Fail::Offline => "Couldn't reach Anthropic.",
            Fail::Limited => "Anthropic is limiting usage checks.",
            Fail::Server => "Anthropic's usage service returned an error.",
        }
    }
}

/// Per account: (token expiry the 429 was seen on, unix time to wait until). Keyed on the expiry because the token itself is
/// never stored; a fresh sign-in has a new expiry, so the old login's limit doesn't block it.
static BACKOFF: LazyLock<Mutex<HashMap<String, (i64, i64)>>> = LazyLock::new(Default::default);

fn backoff() -> std::sync::MutexGuard<'static, HashMap<String, (i64, i64)>> { BACKOFF.lock().unwrap_or_else(|e| e.into_inner()) }

/// Seconds to wait after a 429: Retry-After as seconds or an HTTP date, 5 minutes without one, clamped to 5 min..1 h.
/// Anthropic sends `Retry-After: 0` with its 429s, yet asking again within 5 minutes is refused again.
pub fn retry_after(header: Option<&str>, now: i64) -> i64 {
    let h = header.map(str::trim).unwrap_or("");
    h.parse::<i64>().ok().or_else(|| chrono::DateTime::parse_from_rfc2822(h).ok().map(|t| t.timestamp() - now)).unwrap_or(300).clamp(300, 3600)
}

/// "12 min ago", "3 h ago", "2 d ago".
fn ago(secs: i64) -> String {
    let s = secs.max(0);
    if s < 3600 { format!("{} min ago", (s / 60).max(1)) } else if s < 86400 { format!("{} h ago", s / 3600) } else { format!("{} d ago", s / 86400) }
}

/// CLAUDE_ANCHOR_USAGE_URL overrides the endpoint. Tests only (point it at an unreachable port).
fn usage_url() -> String {
    std::env::var("CLAUDE_ANCHOR_USAGE_URL").ok().filter(|u| !u.is_empty()).unwrap_or_else(|| "https://api.anthropic.com/api/oauth/usage".into())
}

pub fn parse_limits(v: &Value, fetched_at: i64, stale: bool) -> Limits {
    let win = |k: &str| {
        let w = v.get(k)?;
        Some(LimitWindow { percent: w.get("utilization")?.as_f64()?, resets_at: w.get("resets_at").and_then(Value::as_str).map(String::from) })
    };
    let weekly = win("seven_day");
    // No 5h entry beside a weekly one means no window is running (long idle): nothing used yet, not unknown.
    let five_hour = win("five_hour").or_else(|| weekly.as_ref().map(|_| LimitWindow { percent: 0.0, resets_at: None }));
    Limits { five_hour, weekly, fetched_at, stale, error: None, needs_sign_in: false, note: None }
}

fn failed(now: i64, error: String, needs_sign_in: bool) -> Limits {
    Limits { five_hour: None, weekly: None, fetched_at: now, stale: true, error: Some(error), needs_sign_in, note: None }
}

/// Old numbers whose window has since reset would overstate usage: a passed reset means nothing used yet.
fn aged(mut l: Limits, now: i64) -> Limits {
    let age = |w: Option<LimitWindow>| match w {
        Some(LimitWindow { resets_at: Some(at), .. }) if chrono::DateTime::parse_from_rfc3339(&at).is_ok_and(|t| t.timestamp() <= now) => Some(LimitWindow { percent: 0.0, resets_at: None }),
        w => w,
    };
    l.five_hour = age(l.five_hour.take());
    l.weekly = age(l.weekly.take());
    l
}

/// No live numbers (offline, rate limited, token lapsed while asleep): the newest numbers on hand, the last reading or
/// the CLI's cache. Under 10 minutes old (and not from the future) they are returned as they are; older ones are shown
/// stale with a note saying why and how old, rather than an error that empties the dial. None when there are none.
fn held_over(previous: Option<&Limits>, cached: Option<Limits>, name: &str, expired: bool, fail: Option<Fail>, now: i64) -> Option<Limits> {
    let best = previous.cloned().into_iter().chain(cached)
        .filter(|l| (l.five_hour.is_some() || l.weekly.is_some()) && l.fetched_at <= now) // clock skew
        .max_by_key(|l| l.fetched_at)?;
    let age = now - best.fetched_at;
    let mut l = aged(best, now);
    l.error = None;
    if age < QUIET_SECS { l.stale = false; l.needs_sign_in = false; l.note = None; return Some(l); }
    l.stale = true; l.needs_sign_in = expired;
    l.note = if expired { Some(format!("{name}'s sign-in token expired. Usage updates the next time Claude Code runs on it.")) }
        else if age > 6 * 3600 { Some(format!("{name}'s limits are out of date.")) }
        else { fail.map(|f| format!("{} Showing usage from {}.", f.why(), ago(age))) };
    Some(l)
}

/// Blocking fetch for one account (20 s timeout). Falls back to `previous` or cachedUsageUtilization.
pub fn fetch(a: &Account, paths: &Paths, previous: Option<&Limits>) -> Limits {
    let mut now = chrono::Utc::now().timestamp();
    let (mut expired, mut fail) = (false, None);
    let oauth = creds::oauth(a, paths);
    if let Some(token) = oauth.as_ref().and_then(|o| o["accessToken"].as_str()) {
        let exp = oauth.as_ref().and_then(|o| o["expiresAt"].as_f64()).unwrap_or(0.0);
        if exp / 1000.0 > now as f64 {
            let exp = exp as i64;
            if backoff().get(&a.id).is_some_and(|&(e, until)| e == exp && until > now) {
                fail = Some(Fail::Limited); // told to wait: no request until then, a manual refresh included
            } else {
                let agent = ureq::AgentBuilder::new().timeout(Duration::from_secs(20)).build();
                let res = agent.get(&usage_url()).set("Authorization", &format!("Bearer {token}"))
                    .set("anthropic-beta", "oauth-2025-04-20").set("User-Agent", "claude-anchor").call();
                now = chrono::Utc::now().timestamp(); // a cache written while we waited isn't "from the future"
                match res {
                    Ok(r) if r.status() == 200 => match r.into_json::<Value>() {
                        Ok(o) if o.is_object() => {
                            let l = parse_limits(&o, now, false);
                            if l.five_hour.is_some() || l.weekly.is_some() { backoff().remove(&a.id); return l; }
                            fail = Some(Fail::Server); // 200 but not the shape we know
                        }
                        _ => fail = Some(Fail::Server),
                    },
                    Err(ureq::Error::Status(401, _)) => expired = true,
                    Err(ureq::Error::Status(429, r)) => {
                        backoff().insert(a.id.clone(), (exp, now + retry_after(r.header("Retry-After"), now)));
                        fail = Some(Fail::Limited);
                    }
                    Ok(_) | Err(ureq::Error::Status(..)) => fail = Some(Fail::Server),
                    Err(_) => fail = Some(Fail::Offline), // DNS, refused, timeout
                }
            }
        } else {
            expired = true;
        }
    }
    let cj = creds::claude_json(a, paths);
    let cached = cj["cachedUsageUtilization"]["utilization"].as_object().map(|u| {
        let at = (cj["cachedUsageUtilization"]["fetchedAtMs"].as_f64().unwrap_or(0.0) / 1000.0) as i64;
        parse_limits(&Value::Object(u.clone()), at, true)
    });
    if let Some(l) = held_over(previous, cached, &a.name, expired, fail, now) { return l; }
    match fail {
        Some(Fail::Offline) => failed(now, "Couldn't reach Anthropic. Check your connection; Anchor will try again shortly.".into(), false),
        Some(f) => failed(now, format!("{} Anchor will try again shortly.", f.why()), false),
        None if expired => failed(now, format!("{}'s sign-in expired. Sign in again.", a.name), true),
        None => failed(now, format!("Couldn't read {}'s limits.", a.name), false),
    }
}

/// Fetches every non-pending account in parallel.
pub fn fetch_all(cfg: &Config, paths: &Paths, previous: &HashMap<String, Limits>) -> HashMap<String, Limits> {
    std::thread::scope(|s| {
        let hs: Vec<_> = cfg.accounts.iter().filter(|a| !a.pending)
            .map(|a| (a.id.clone(), s.spawn(move || fetch(a, paths, previous.get(&a.id))))).collect();
        hs.into_iter().filter_map(|(id, h)| h.join().ok().map(|l| (id, l))).collect()
    })
}

/// Accounts that just became fresh (not fresh in `before`, fresh in `after`), for notifications.
/// Like Swift, an account with no earlier reading never counts. Sorted by id.
pub fn newly_fresh(before: &HashMap<String, Limits>, after: &HashMap<String, Limits>) -> Vec<String> {
    let mut v: Vec<String> = after.iter()
        .filter(|(id, l)| l.is_fresh() && before.get(*id).is_some_and(|b| !b.is_fresh())).map(|(id, _)| id.clone()).collect();
    v.sort();
    v
}

/// Port of Limits.swift `evaluateOverflow` decision: when auto-overflow is on and the default account is at or
/// over the threshold, the account to switch to (fresh first, then lowest peak, errors and pending skipped).
/// The caller owns the 10 minute "last move" throttle, setting the default, and the banner/notification
/// ("Switched to X. Y hit N% of its 5h|weekly limit."). `last_account` is the last conversation's account;
/// the caller offers "continue there" only when it equals the default being left.
pub fn overflow_suggestion(cfg: &Config, limits: &HashMap<String, Limits>, _last_account: Option<&str>) -> Option<String> {
    let cur = cfg.active()?;
    let thr = cfg.overflow_threshold;
    if !cfg.auto_overflow || limits.get(&cur.id)?.peak() < thr { return None; }
    cfg.accounts.iter().filter(|a| !a.pending && a.id != cur.id)
        .filter_map(|a| limits.get(&a.id).filter(|l| l.error.is_none() && l.peak() < thr).map(|l| (a, l)))
        .min_by(|(_, x), (_, y)| (!x.is_fresh()).cmp(&!y.is_fresh()).then(x.peak().total_cmp(&y.peak())))
        .map(|(a, _)| a.id.clone())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::Ordering::SeqCst;

    fn acct(id: &str, dir: &str) -> Account {
        Account { id: id.into(), name: id.into(), flag: "a".into(), dir: dir.into(), email: None, plan: None, pending: false }
    }
    fn lim(five: f64, weekly: f64) -> Limits {
        Limits { five_hour: Some(LimitWindow { percent: five, resets_at: None }), weekly: Some(LimitWindow { percent: weekly, resets_at: None }),
                 fetched_at: 0, stale: false, error: None, needs_sign_in: false, note: None }
    }

    #[test]
    fn parses_fixture() {
        let v: Value = serde_json::from_str(r#"{"five_hour":{"utilization":42.5,"resets_at":"2026-01-01T10:00:00.123456+00:00"},
            "seven_day":{"utilization":7,"resets_at":null},"seven_day_opus":null}"#).unwrap();
        let l = parse_limits(&v, 5, false);
        assert_eq!(l.five_hour.unwrap(), LimitWindow { percent: 42.5, resets_at: Some("2026-01-01T10:00:00.123456+00:00".into()) });
        assert_eq!(l.weekly.unwrap().percent, 7.0);
        assert_eq!(l.fetched_at, 5);
        assert!(parse_limits(&serde_json::json!({"five_hour":{}}), 0, false).five_hour.is_none());
        let idle = parse_limits(&serde_json::json!({"seven_day":{"utilization":12}}), 0, false);
        assert_eq!(idle.five_hour, Some(LimitWindow { percent: 0.0, resets_at: None }), "no 5h window running reads as unused");
    }

    /// A server on a free port that answers every request with `resp`; returns its URL and a request counter.
    fn stub(resp: &'static str) -> (String, std::sync::Arc<std::sync::atomic::AtomicUsize>) {
        use std::io::{Read, Write};
        let l = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}/", l.local_addr().unwrap());
        let hits = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let h = hits.clone();
        std::thread::spawn(move || for mut s in l.incoming().flatten() {
            let _ = s.read(&mut [0u8; 4096]);
            h.fetch_add(1, SeqCst);
            let _ = s.write_all(resp.as_bytes());
        });
        (url, hits)
    }

    #[test]
    fn retry_after_header() {
        assert_eq!(retry_after(Some("120"), 0), 300);
        assert_eq!(retry_after(Some("600"), 0), 600);
        assert_eq!(retry_after(Some(" 0 "), 0), 300);
        assert_eq!(retry_after(Some("99999"), 0), 3600);
        assert_eq!(retry_after(None, 0), 300);
        assert_eq!(retry_after(Some("soon"), 0), 300);
        assert_eq!(retry_after(Some("Wed, 21 Oct 2015 07:28:00 GMT"), 1445412480 - 450), 450);
        assert_eq!(retry_after(Some("Wed, 21 Oct 2015 07:28:00 GMT"), 1445412480 + 90), 300, "a date in the past");
    }

    #[test]
    fn recent_readings_are_quiet_old_ones_say_how_old() {
        let prev = |age: i64| Limits { fetched_at: 10_000 - age, stale: true, note: Some("x".into()), needs_sign_in: true, ..lim(40.0, 5.0) };
        let q = held_over(Some(&prev(599)), None, "w", true, Some(Fail::Offline), 10_000).unwrap();
        assert!(!q.stale && q.note.is_none() && q.error.is_none() && !q.needs_sign_in && q.fetched_at == 10_000 - 599);
        let n = held_over(Some(&prev(600)), None, "w", false, Some(Fail::Limited), 10_000).unwrap();
        assert!(n.stale && n.note.as_deref() == Some("Anthropic is limiting usage checks. Showing usage from 10 min ago."));
        assert!(held_over(Some(&prev(-5)), None, "w", false, Some(Fail::Server), 10_000).is_none(), "a future date is ignored");
        let newer = Limits { fetched_at: 9_990, ..lim(77.0, 5.0) };
        assert_eq!(held_over(Some(&prev(3000)), Some(newer), "w", false, None, 10_000).unwrap().five_hour.unwrap().percent, 77.0, "the CLI cache wins when newer");
        assert_eq!(ago(3 * 3600 + 5), "3 h ago");
        assert_eq!(ago(2 * 86400), "2 d ago");
    }

    // These set CLAUDE_ANCHOR_USAGE_URL (process-wide), so they run in one test to avoid racing.
    #[test]
    fn fetch_paths_without_network() {
        std::env::set_var("CLAUDE_ANCHOR_USAGE_URL", "http://127.0.0.1:9");
        let t = tempfile::tempdir().unwrap();
        let p = Paths::from_home(t.path());
        let d = t.path().join("w");
        std::fs::create_dir_all(&d).unwrap();
        let a = acct("work", d.to_str().unwrap());

        // No credentials, no cache.
        let l = fetch(&a, &p, None);
        assert_eq!(l.error.as_deref(), Some("Couldn't read work's limits.")); assert!(!l.needs_sign_in);

        // Expired token: no network call (the URL is unreachable, which would say "Couldn't reach").
        std::fs::write(d.join(".credentials.json"), r#"{"claudeAiOauth":{"accessToken":"t","expiresAt":1000}}"#).unwrap();
        let l = fetch(&a, &p, None);
        assert_eq!(l.error.as_deref(), Some("work's sign-in expired. Sign in again.")); assert!(l.needs_sign_in);

        // Any cache beats the error, kept with a note.
        let now_ms = chrono::Utc::now().timestamp_millis();
        let cache = |ms: i64| format!(r#"{{"cachedUsageUtilization":{{"fetchedAtMs":{ms},"utilization":{{"five_hour":{{"utilization":30}}}}}}}}"#);
        std::fs::write(d.join(".claude.json"), cache(now_ms - 60_000)).unwrap();
        let l = fetch(&a, &p, None);
        assert!(l.error.is_none() && !l.stale && !l.needs_sign_in && l.note.is_none() && l.five_hour.unwrap().percent == 30.0, "under 10 minutes old: shown as is");
        std::fs::write(d.join(".claude.json"), cache(now_ms - 20 * 60_000)).unwrap();
        let l = fetch(&a, &p, None);
        assert!(l.error.is_none() && l.stale && l.needs_sign_in && l.five_hour.unwrap().percent == 30.0);
        assert!(l.note.as_deref().unwrap().contains("sign-in token expired"));
        std::fs::write(d.join(".claude.json"), cache(now_ms - 7 * 3600 * 1000)).unwrap();
        let l = fetch(&a, &p, None);
        assert!(l.error.is_none() && l.needs_sign_in && l.five_hour.is_some(), "a lapsed token keeps the old numbers");
        // An earlier error doesn't hide good numbers.
        let gone = Limits { five_hour: None, weekly: None, error: Some("x".into()), ..lim(0.0, 0.0) };
        assert_eq!(fetch(&a, &p, Some(&gone)).five_hour.unwrap().percent, 30.0);
        std::fs::remove_file(d.join(".claude.json")).unwrap();

        // Valid token, unreachable server: previous is returned stale with the note; else a connection error.
        let exp = now_ms + 3_600_000;
        std::fs::write(d.join(".credentials.json"), format!(r#"{{"claudeAiOauth":{{"accessToken":"t","expiresAt":{exp}}}}}"#)).unwrap();
        let prev = Limits { fetched_at: now_ms / 1000 - 3000, ..lim(50.0, 10.0) };
        let l = fetch(&a, &p, Some(&prev));
        assert!(l.stale && l.five_hour.as_ref().unwrap().percent == 50.0);
        assert_eq!(l.note.as_deref(), Some("Couldn't reach Anthropic. Showing usage from 50 min ago."));
        assert_eq!(l.fetched_at, prev.fetched_at, "the original time is kept");
        let l = fetch(&a, &p, None);
        assert!(l.error.as_deref().unwrap().starts_with("Couldn't reach Anthropic. Check your connection"));
        std::fs::write(d.join(".claude.json"), cache(now_ms - 60_000)).unwrap();
        let l = fetch(&a, &p, None);
        assert!(!l.stale && l.note.is_none() && l.error.is_none(), "a minute-old CLI reading needs no apology");
        std::fs::write(d.join(".claude.json"), cache(now_ms - 12 * 60_000)).unwrap();
        assert_eq!(fetch(&a, &p, None).note.as_deref(), Some("Couldn't reach Anthropic. Showing usage from 12 min ago."));
        std::fs::write(d.join(".claude.json"), cache(now_ms - 7 * 3600 * 1000)).unwrap();
        assert_eq!(fetch(&a, &p, None).note.as_deref(), Some("work's limits are out of date."));

        // Rate limited and server errors say so, with the age; 429 is not asked again until Retry-After, a new login is.
        let (url, hits) = stub("HTTP/1.1 429 Too Many Requests\r\nRetry-After: 120\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        std::env::set_var("CLAUDE_ANCHOR_USAGE_URL", url);
        let rl = acct("rl", d.to_str().unwrap());
        let old = Limits { fetched_at: now_ms / 1000 - 12 * 60, ..lim(50.0, 10.0) };
        assert_eq!(fetch(&rl, &p, Some(&old)).note.as_deref(), Some("Anthropic is limiting usage checks. Showing usage from 12 min ago."));
        assert_eq!(hits.load(SeqCst), 1);
        let again = fetch(&rl, &p, Some(&old));
        assert_eq!((hits.load(SeqCst), again.five_hour.unwrap().percent), (1, 50.0), "no request before Retry-After");
        let exp2 = exp + 7_000;
        std::fs::write(d.join(".credentials.json"), format!(r#"{{"claudeAiOauth":{{"accessToken":"t2","expiresAt":{exp2}}}}}"#)).unwrap();
        fetch(&rl, &p, Some(&old));
        assert_eq!(hits.load(SeqCst), 2, "a fresh sign-in isn't held back by the old login's limit");
        let (url, _) = stub("HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        std::env::set_var("CLAUDE_ANCHOR_USAGE_URL", url);
        assert_eq!(fetch(&acct("srv", d.to_str().unwrap()), &p, Some(&old)).note.as_deref(), Some("Anthropic's usage service returned an error. Showing usage from 12 min ago."));
        std::fs::remove_file(d.join(".claude.json")).unwrap();
        assert!(fetch(&acct("srv2", d.to_str().unwrap()), &p, None).error.unwrap().starts_with("Anthropic's usage service returned an error."));

        // fetch_all skips pending accounts.
        let mut cfg = Config::default();
        let mut pend = acct("new", "/nope"); pend.pending = true;
        cfg.accounts = vec![a, pend];
        std::env::set_var("CLAUDE_ANCHOR_USAGE_URL", "http://127.0.0.1:9");
        let all = fetch_all(&cfg, &p, &HashMap::new());
        assert_eq!(all.len(), 1); assert!(all.contains_key("work"));
    }

    #[test]
    fn aged_zeroes_passed_resets() {
        let w = |p, at: i64| Some(LimitWindow { percent: p, resets_at: Some(chrono::DateTime::from_timestamp(at, 0).unwrap().to_rfc3339()) });
        let old = Limits { five_hour: w(56.0, 940), weekly: w(23.0, 4600), ..lim(0.0, 0.0) };
        let a = aged(old.clone(), 1000);
        assert_eq!(a.five_hour, Some(LimitWindow { percent: 0.0, resets_at: None }));
        assert_eq!(a.weekly, old.weekly);
    }

    #[test]
    fn newly_fresh_needs_a_used_reading_before() {
        let m = |v: &[(&str, Limits)]| v.iter().map(|(k, l)| (k.to_string(), l.clone())).collect::<HashMap<_, _>>();
        let before = m(&[("a", lim(80.0, 5.0)), ("b", lim(0.0, 0.0)), ("c", lim(60.0, 0.0))]);
        let after = m(&[("a", lim(0.0, 5.0)), ("b", lim(0.0, 0.0)), ("c", lim(61.0, 0.0)), ("d", lim(0.0, 0.0))]);
        assert_eq!(newly_fresh(&before, &after), vec!["a"]);
        let mut stale = lim(0.0, 0.0); stale.stale = true;
        assert!(newly_fresh(&before, &m(&[("c", stale)])).is_empty());
    }

    #[test]
    fn overflow_picks_fresh_then_lowest() {
        let mut cfg = Config {
            accounts: ["a", "b", "c", "d"].iter().map(|i| acct(i, "/x")).collect(),
            default_id: "a".into(),
            ..Config::default()
        };
        let hot = lim(95.0, 10.0);
        let mut err = lim(0.0, 0.0); err.error = Some("x".into());
        let m = |v: Vec<(&str, Limits)>| v.into_iter().map(|(k, l)| (k.to_string(), l)).collect::<HashMap<_, _>>();
        let ls = m(vec![("a", hot.clone()), ("b", lim(40.0, 10.0)), ("c", lim(20.0, 30.0)), ("d", err.clone())]);
        assert_eq!(overflow_suggestion(&cfg, &ls, None).as_deref(), Some("c"));
        let ls = m(vec![("a", hot.clone()), ("b", lim(40.0, 10.0)), ("c", lim(20.0, 30.0)), ("d", lim(0.0, 3.0))]);
        assert_eq!(overflow_suggestion(&cfg, &ls, None).as_deref(), Some("d"));
        assert_eq!(overflow_suggestion(&cfg, &m(vec![("a", lim(10.0, 10.0)), ("b", lim(0.0, 0.0))]), None), None);
        assert_eq!(overflow_suggestion(&cfg, &m(vec![("a", hot.clone()), ("b", lim(99.0, 0.0))]), None), None);
        cfg.auto_overflow = false;
        assert_eq!(overflow_suggestion(&cfg, &m(vec![("a", hot), ("b", lim(0.0, 0.0))]), None), None);
    }
}
