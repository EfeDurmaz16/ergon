//! A Tauri client command and a separate Rust provider for a trusted loopback gateway.
use reqwest::{Client, redirect, retry};
use serde_json::{Value, json};
use std::{collections::BTreeSet, time::Duration};
use tauri::{Builder, Runtime, State, Webview};

type Result<T> = std::result::Result<T, &'static str>;
const EXPIRED: &str = "expired";
const REJECTED: &str = "gateway rejected request";
const INVALID: &str = "invalid gateway reply";
const OFFLINE: &str = "gateway unavailable";

struct Peer {
    http: Client,
    port: u16,
    token: String,
}

impl Peer {
    fn new(port: u16, token: String) -> Result<Self> {
        if port == 0
            || !(32..=256).contains(&token.len())
            || !token.bytes().all(|b| b.is_ascii_alphanumeric())
        {
            return Err("invalid configuration");
        }
        let http = Client::builder()
            .no_proxy()
            .redirect(redirect::Policy::none())
            .retry(retry::never())
            .timeout(Duration::from_secs(50))
            .build()
            .map_err(|_| OFFLINE)?;
        Ok(Self { http, port, token })
    }

    async fn post(&self, route: &str, body: Value) -> Result<Value> {
        let url = format!("http://127.0.0.1:{}/v1/{route}", self.port);
        let mut response = self
            .http
            .post(url)
            .bearer_auth(&self.token)
            .json(&body)
            .send()
            .await
            .map_err(|_| OFFLINE)?;
        let status = response.status();
        let mut data = Vec::new();
        while let Some(chunk) = response.chunk().await.map_err(|_| OFFLINE)? {
            if data.len() + chunk.len() > 65536 {
                return Err(INVALID);
            }
            data.extend_from_slice(&chunk);
        }
        let body: Value = serde_json::from_slice(&data).map_err(|_| INVALID)?;
        if status.is_success() {
            Ok(body)
        } else if status == 409
            && matches!(route, "claim" | "finish")
            && body == json!({"error": "expired"})
        {
            Err(EXPIRED)
        } else {
            Err(REJECTED)
        }
    }
}

/// Install on a builder with one trusted local webview named main.
pub fn attach<R: Runtime>(
    builder: Builder<R>,
    port: u16,
    client_token: String,
) -> Result<Builder<R>> {
    Ok(builder
        .manage(Peer::new(port, client_token)?)
        .invoke_handler(tauri::generate_handler![search_books]))
}

#[tauri::command]
async fn search_books<R: Runtime>(
    webview: Webview<R>,
    peer: State<'_, Peer>,
    query: String,
) -> Result<String> {
    if webview.label() != "main" || query.len() > 4096 {
        return Err("invalid request");
    }
    let apps = peer.post("apps", json!({})).await?;
    let online = apps["apps"].as_array().ok_or(INVALID)?.iter().any(|app| {
        app["appId"] == "books"
            && app["tools"].as_array().is_some_and(|tools| {
                tools
                    .iter()
                    .any(|t| t["name"] == "searchBooks" && t["effect"] == "read")
            })
    });
    if !online {
        return Err("books unavailable");
    }
    let reply = peer
        .post(
            "call",
            json!({
                "appId": "books", "name": "searchBooks", "arguments": {"query": query}, "readOnly": true
            }),
        )
        .await?;
    reply["value"]
        .as_str()
        .filter(|s| s.len() <= 4096)
        .map(String::from)
        .ok_or(INVALID)
}

fn opaque(value: &Value) -> Result<&str> {
    value
        .as_str()
        .filter(|s| {
            (1..=128).contains(&s.len())
                && s.bytes()
                    .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
        })
        .ok_or(INVALID)
}

const TITLES: [&str; 2] = ["Swift by Example", "A Guide to Urban Trees"];

fn tool(name: &str, effect: &str, description: &str, field: &str) -> Value {
    json!({
        "name": name, "effect": effect, "description": description,
        "inputSchema": {
            "type": "object", "properties": {(field): {"type": "string"}},
            "required": [field], "additionalProperties": false
        }
    })
}

/// Keep this in the provider process, outside the Tauri invoke handler.
pub struct Books {
    peer: Peer,
    session: String,
    bookmarks: BTreeSet<String>,
}

impl Books {
    pub async fn register(port: u16, provider_token: String) -> Result<Self> {
        let peer = Peer::new(port, provider_token)?;
        let reply = peer
            .post(
                "register",
                json!({"appId": "books", "tools": [
                    tool("searchBooks", "read", "Find a book by a keyword in its title.", "query"),
                    tool("bookmarkBook", "approval", "Bookmark an exact book title.", "title")
                ]}),
            )
            .await?;
        let session = opaque(&reply["session"])?.to_owned();
        Ok(Self {
            peer,
            session,
            bookmarks: BTreeSet::new(),
        })
    }

    pub fn bookmarks(&self) -> &BTreeSet<String> {
        &self.bookmarks
    }

    /// Poll serially. The trusted host decides each bookmark using the caller and exact title.
    pub async fn poll<F: Future<Output = bool>>(
        &mut self,
        confirm: impl FnOnce(String, String) -> F,
    ) -> Result<bool> {
        let response = self
            .peer
            .post("poll", json!({"appId": "books", "session": self.session}))
            .await?;
        let job = response.get("job").ok_or(INVALID)?;
        if job.is_null() {
            return Ok(false);
        }
        self.handle(job, confirm).await
    }

    async fn handle<F: Future<Output = bool>>(
        &mut self,
        job: &Value,
        confirm: impl FnOnce(String, String) -> F,
    ) -> Result<bool> {
        if job.as_object().is_none_or(|fields| fields.len() != 4) {
            return Err(INVALID);
        }
        let id = opaque(&job["id"])?;
        let mut body = json!({"appId": "books", "session": self.session, "id": id});
        match self.execute(job, &body, confirm).await {
            Ok(value) => {
                body["ok"] = json!(true);
                body["value"] = json!(value);
            }
            // A cancelled job is consumed. Session and transport errors still stop polling.
            Err(EXPIRED) => return Ok(true),
            Err(error @ ("denied" | "failed")) => {
                body["ok"] = json!(false);
                body["error"] = json!(error);
            }
            Err(error) => return Err(error),
        }
        match self.peer.post("finish", body).await {
            Ok(ack) if ack == json!({"ok": true}) => Ok(true),
            Ok(_) => Err(INVALID),
            Err(EXPIRED) => Ok(true),
            Err(error) => Err(error),
        }
    }

    async fn execute<F: Future<Output = bool>>(
        &mut self,
        job: &Value,
        claim: &Value,
        confirm: impl FnOnce(String, String) -> F,
    ) -> Result<String> {
        let args = job["arguments"]
            .as_object()
            .filter(|a| a.len() == 1)
            .ok_or("failed")?;
        let caller = job["caller"].as_str().ok_or("denied")?;
        match (job["name"].as_str(), caller) {
            (Some("searchBooks"), "assistant" | "reader") => {
                let query = args
                    .get("query")
                    .and_then(Value::as_str)
                    .filter(|s| s.len() <= 4096)
                    .ok_or("failed")?
                    .to_lowercase();
                Ok(TITLES
                    .into_iter()
                    .find(|title| title.to_lowercase().contains(&query))
                    .unwrap_or("No matching book.")
                    .to_owned())
            }
            (Some("bookmarkBook"), "assistant") => {
                let title = args
                    .get("title")
                    .and_then(Value::as_str)
                    .filter(|t| TITLES.contains(t))
                    .ok_or("failed")?;
                if !confirm(caller.to_owned(), title.to_owned()).await {
                    return Err("denied");
                }
                let ack = self.peer.post("claim", claim.clone()).await?;
                if ack != json!({"ok": true}) {
                    return Err(INVALID);
                }
                self.bookmarks.insert(title.to_owned());
                Ok(format!("Bookmarked {title}"))
            }
            _ => Err("failed"),
        }
    }
}

#[cfg(test)]
mod tests;
