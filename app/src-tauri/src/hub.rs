//! HTTP to a hub. Small blocking client, 5 second timeout, no proxy, no redirects.
//! Every URL passes the allow-list first, so a bad config or a bad hub reply cannot reach another host.

use crate::allow;
use serde::Serialize;
use std::sync::OnceLock;
use std::time::{Duration, Instant};

pub const TIMEOUT: Duration = Duration::from_secs(5);

#[derive(Debug, Clone)]
pub struct Reply {
    pub status: u16,
    pub body: String,
}

fn agent() -> &'static ureq::Agent {
    static AGENT: OnceLock<ureq::Agent> = OnceLock::new();
    AGENT.get_or_init(|| {
        ureq::Agent::config_builder()
            .timeout_global(Some(TIMEOUT))
            .http_status_as_error(false)
            .max_redirects(0)
            .proxy(None)
            .build()
            .into()
    })
}

fn finish(res: Result<ureq::http::Response<ureq::Body>, ureq::Error>, what: &str) -> Result<Reply, String> {
    let resp = res.map_err(|e| describe(&e, what))?;
    let status = resp.status().as_u16();
    let body = resp.into_body().read_to_string().map_err(|e| describe(&e, what))?;
    Ok(Reply { status, body })
}

fn describe(e: &ureq::Error, what: &str) -> String {
    match e {
        ureq::Error::Timeout(_) => format!("{what}: no answer within {} seconds", TIMEOUT.as_secs()),
        other => format!("{what}: {other}"),
    }
}

/// The hub lists the desktop apps that connect to it by this header. It holds no secret and no user data.
const CLIENT_HEADER: &str = "X-Brain-Client";

fn client_header() -> String {
    static ID: OnceLock<String> = OnceLock::new();
    let id = ID.get_or_init(|| client_value(env!("CARGO_PKG_VERSION"), std::env::consts::OS, &machine_name()));
    with_latest(id, known_latest().as_deref())
}

fn with_latest(id: &str, latest: Option<&str>) -> String {
    match latest.map(clean_value).filter(|v| !v.is_empty()) {
        Some(v) => format!("{id}; latest={v}"),
        None => id.to_string(),
    }
}

/// The newest release the update check found, so the hub can mark an old app.
fn known_latest() -> Option<String> {
    #[cfg(not(target_os = "macos"))]
    return crate::updates::available().or_else(crate::updates::pending);
    #[cfg(target_os = "macos")]
    None
}

fn clean_value(s: &str) -> String {
    let kept: String = s.chars().filter(|c| (c.is_ascii_graphic() && *c != ';' && *c != '=') || *c == ' ').collect();
    kept.trim().chars().take(64).collect::<String>().trim_end().to_string()
}

fn client_value(version: &str, os: &str, machine: &str) -> String {
    format!(
        "kind=desktop; version={}; os={}; machine={}",
        clean_value(version),
        clean_value(os),
        clean_value(machine)
    )
}

/// The computer's name: COMPUTERNAME on Windows, the kernel host name on Linux.
fn machine_name() -> String {
    let named = |s: Option<String>| s.map(|s| s.trim().to_string()).filter(|s| !s.is_empty());
    named(std::env::var("COMPUTERNAME").ok())
        .or_else(|| named(std::fs::read_to_string("/proc/sys/kernel/hostname").ok()))
        .or_else(|| named(std::fs::read_to_string("/etc/hostname").ok()))
        .or_else(|| named(std::env::var("HOSTNAME").ok()))
        .unwrap_or_default()
}

/// GET `path` on the hub at `base`.
pub fn get(base: &str, path: &str) -> Result<Reply, String> {
    get_within(base, path, TIMEOUT)
}

/// GET with its own time limit, for a route that does slow work (the hub's updater).
pub fn get_within(base: &str, path: &str, limit: Duration) -> Result<Reply, String> {
    let url = allow::join_path(base, path)?;
    let req = agent().get(url.as_str()).header("Accept", "application/json").header(CLIENT_HEADER, client_header()).config().timeout_global(Some(limit)).build();
    finish(req.call(), "Hub unreachable")
}

/// POST a JSON body to `path` on the hub at `base`. No Origin header is sent, which the hub accepts.
pub fn post_json(base: &str, path: &str, body: &str) -> Result<Reply, String> {
    let url = allow::join_path(base, path)?;
    finish(
        agent()
            .post(url.as_str())
            .header("Content-Type", "application/json")
            .header("Accept", "application/json")
            .header(CLIENT_HEADER, client_header())
            .send(body),
        "Hub unreachable",
    )
}

#[derive(Serialize, Clone, Debug, PartialEq)]
pub struct Health {
    pub url: String,
    pub ok: bool,
    pub ms: u64,
    pub error: Option<String>,
}

/// `GET /healthz` must answer `ok`.
pub fn healthz(base: &str) -> Health {
    let started = Instant::now();
    let result = get(base, "/healthz").and_then(|r| {
        if r.status == 200 && r.body.trim() == "ok" {
            Ok(())
        } else {
            Err(format!("Unexpected /healthz reply (HTTP {})", r.status))
        }
    });
    let ms = started.elapsed().as_millis() as u64;
    match result {
        Ok(()) => Health { url: base.to_string(), ok: true, ms, error: None },
        Err(e) => Health { url: base.to_string(), ok: false, ms, error: Some(e) },
    }
}

/// A hub's own version and its update state. Hub and app versions are separate and may differ.
#[derive(Serialize, Clone, Debug, Default, PartialEq)]
pub struct Versions {
    /// The version the hub runs (`GET /api/hub-update/health`).
    pub running: Option<String>,
    /// The version installed on disk (`GET /api/hub-update`). Newer than `running`: the hub waits for a restart.
    pub installed: Option<String>,
    /// A newer release the hub's updater found.
    pub available: Option<String>,
    /// For Settings: "Hub 0.1.11", "Hub 0.1.11 · 0.1.12 installed, restart pending", or "Hub version unknown".
    pub note: String,
}

fn number(v: &str) -> Option<[u64; 3]> {
    let mut out = [0; 3];
    let mut parts = v.trim().trim_start_matches('v').split('.');
    for slot in &mut out {
        *slot = parts.next()?.parse().ok()?;
    }
    parts.next().is_none().then_some(out)
}

/// True when `a` is a higher version than `b`. Unreadable versions are never newer.
pub fn newer(a: &str, b: &str) -> bool {
    matches!((number(a), number(b)), (Some(x), Some(y)) if x > y)
}

fn json_field(reply: Result<Reply, String>, key: &str) -> Option<serde_json::Value> {
    let r = reply.ok().filter(|r| r.status == 200)?;
    serde_json::from_str::<serde_json::Value>(&r.body).ok()?.get(key).cloned()
}

/// Build the versions from the two replies. Any missing field (an older hub, no updater) is simply left out.
pub fn versions_from(health: Result<Reply, String>, status: Result<Reply, String>) -> Versions {
    let text = |v: Option<serde_json::Value>| v.and_then(|v| v.as_str().map(str::to_owned)).filter(|s| number(s).is_some());
    let running = text(json_field(health, "version"));
    let status = status.ok().filter(|r| r.status == 200).and_then(|r| serde_json::from_str::<serde_json::Value>(&r.body).ok());
    let field = |k: &str| text(status.as_ref().and_then(|s| s.get(k).cloned()));
    let installed = field("version").filter(|v| running.as_deref().is_some_and(|r| newer(v, r)));
    let base = installed.as_deref().or(running.as_deref()).unwrap_or("");
    let available = field("latest").filter(|v| newer(v, base));
    let note = match (&running, &installed, &available) {
        (None, _, _) => "Hub version unknown".to_owned(),
        (Some(r), Some(i), _) => format!("Hub {r} · {i} installed, restart pending"),
        (Some(r), None, Some(a)) => format!("Hub {r} · {a} available"),
        (Some(r), None, None) => format!("Hub {r}"),
    };
    Versions { running, installed, available, note }
}

/// Read the hub's versions. The status route runs the hub's updater, so call this only when Settings opens.
pub fn versions(base: &str) -> Versions {
    let health = get(base, "/api/hub-update/health");
    if versions_from(health.clone(), Err(String::new())).running.is_none() {
        return versions_from(health, Err(String::new())); // an older or unreachable hub: do not run its updater
    }
    versions_from(health, get_within(base, "/api/hub-update", Duration::from_secs(45)))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Write};
    use std::net::TcpListener;
    use std::thread;

    /// Serve one canned HTTP reply on a loopback port. Returns the base URL.
    fn serve_once(status_line: &'static str, body: &'static str) -> String {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = l.local_addr().unwrap().port();
        thread::spawn(move || {
            if let Ok((mut s, _)) = l.accept() {
                let mut buf = [0u8; 2048];
                let _ = s.read(&mut buf);
                let r = format!("HTTP/1.1 {status_line}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len());
                let _ = s.write_all(r.as_bytes());
            }
        });
        format!("http://127.0.0.1:{port}")
    }

    fn ok(body: &str) -> Result<Reply, String> {
        Ok(Reply { status: 200, body: body.into() })
    }

    #[test]
    fn client_header_value() {
        assert_eq!(client_value("0.1.17", "linux", "g51"), "kind=desktop; version=0.1.17; os=linux; machine=g51");
        // a name with ; = or non-ASCII cannot add a key or break the header
        let odd = client_value("0.1.17", "windows", " PC;kind=mac=\u{e9}\n ");
        assert_eq!(odd, "kind=desktop; version=0.1.17; os=windows; machine=PCkindmac");
        assert!(client_value("1", "linux", &"a".repeat(100)).ends_with(&format!("={}", "a".repeat(64))));
        assert!(client_value("1", "linux", &format!("{}studio", " ".repeat(70))).ends_with("machine=studio"));
        assert!(client_value("1", "linux", &format!("{} b", "a".repeat(63))).ends_with(&format!("={}", "a".repeat(63))));
        assert_eq!(with_latest("id", Some("0.1.20")), "id; latest=0.1.20");
        assert_eq!(with_latest("id", Some(" ;= ")), "id");
        assert_eq!(with_latest("id", Some("0.2;kind=mac")), "id; latest=0.2kindmac");
        assert_eq!(with_latest("id", None), "id");
    }

    #[test]
    fn header_reaches_the_hub() {
        for post in [false, true] {
            let l = TcpListener::bind("127.0.0.1:0").unwrap();
            let port = l.local_addr().unwrap().port();
            let got = thread::spawn(move || {
                let (mut s, _) = l.accept().unwrap();
                let mut req = Vec::new();
                let mut buf = [0u8; 4096];
                // read the head, and the "{}" body of the POST, so closing the socket sends no reset
                while !req.windows(4).any(|w| w == b"\r\n\r\n") || (post && !req.ends_with(b"{}")) {
                    let n = s.read(&mut buf).unwrap();
                    if n == 0 {
                        break;
                    }
                    req.extend_from_slice(&buf[..n]);
                }
                let _ = s.write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok");
                String::from_utf8_lossy(&req).to_lowercase()
            });
            let base = format!("http://127.0.0.1:{port}");
            if post { post_json(&base, "/x", "{}") } else { get(&base, "/healthz") }.unwrap();
            assert!(got.join().unwrap().contains("x-brain-client: kind=desktop; version="), "post={post}");
        }
    }

    #[test]
    fn version_order() {
        assert!(newer("0.1.12", "0.1.11") && newer("0.2.0", "0.1.99") && newer("1.0.0", "0.9.9"));
        assert!(!newer("0.1.11", "0.1.11") && !newer("0.1.9", "0.1.10") && !newer("dev", "0.1.0") && !newer("0.1", "0.0.9"));
    }

    #[test]
    fn hub_version_notes() {
        let health = || ok(r#"{"version":"0.1.11","ready":true}"#);
        assert_eq!(versions_from(health(), ok(r#"{"state":"up_to_date","version":"0.1.11"}"#)).note, "Hub 0.1.11");
        let v = versions_from(health(), ok(r#"{"state":"up_to_date","version":"0.1.12","latest":"0.1.12"}"#));
        assert_eq!((v.note.as_str(), v.installed.as_deref(), v.available), ("Hub 0.1.11 · 0.1.12 installed, restart pending", Some("0.1.12"), None));
        let v = versions_from(health(), ok(r#"{"state":"available","version":"0.1.11","latest":"0.1.13"}"#));
        assert_eq!(v.note, "Hub 0.1.11 · 0.1.13 available");
        // An older hub: no update routes. A hub without the updater: 502.
        assert_eq!(versions_from(Ok(Reply { status: 404, body: "".into() }), Err("x".into())).note, "Hub version unknown");
        assert_eq!(versions_from(health(), Ok(Reply { status: 502, body: "{}".into() })).note, "Hub 0.1.11");
        assert_eq!(versions_from(ok(r#"{"version":"dev"}"#), ok("{}")).note, "Hub version unknown");
    }

    #[test]
    fn healthz_ok_and_not_ok() {
        assert!(healthz(&serve_once("200 OK", "ok\n")).ok);
        let h = healthz(&serve_once("200 OK", "<html>"));
        assert!(!h.ok && h.error.is_some());
        assert!(!healthz(&serve_once("500 Internal Server Error", "ok")).ok);
    }

    #[test]
    fn refused_connection_is_a_clear_error() {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = l.local_addr().unwrap().port();
        drop(l);
        let h = healthz(&format!("http://127.0.0.1:{port}"));
        assert!(!h.ok);
        assert!(h.error.unwrap().contains("Hub unreachable"));
    }

    #[test]
    fn disallowed_host_never_connects() {
        let e = get("https://example.com", "/healthz").unwrap_err();
        assert!(e.contains("not allowed"), "{e}");
        assert!(!healthz("http://192.168.1.1").ok);
    }

    #[test]
    fn redirects_are_not_followed() {
        let base = serve_once("302 Found", "");
        let r = get(&base, "/x").unwrap();
        assert_eq!(r.status, 302);
    }

    #[test]
    fn get_returns_non_200_status_without_error() {
        let r = get(&serve_once("404 Not Found", "nope"), "/api/search?q=x").unwrap();
        assert_eq!((r.status, r.body.as_str()), (404, "nope"));
    }
}
