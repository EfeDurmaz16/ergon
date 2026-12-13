# Books in Tauri 2

This Rust library shows two independent roles on a trusted development Mac. It talks only to a Connect gateway on IPv4 loopback. Keep credentials in the Rust hosts. The test uses synthetic data and the Tauri mock runtime, with no GUI or bundled application.

## Assistant app

Add a path dependency on `ergon-tauri-example` in a Tauri 2 app. Use this in place of a fresh builder before calling `.run(...)`.

```rust
let builder = ergon_tauri_example::attach(tauri::Builder::default(), port, client_token)?;
```

The local webview named `main` can call `invoke("search_books", { query: "Swift" })`. Rust discovers the allowed read and requests it with the read-only flag. The renderer cannot choose endpoints, tokens or tool names. Keep remote IPC disabled, load only trusted content and render returned strings as text. The example installs a single invoke handler. Merge the command into your command list if you already have one.

## Books app

In a separate Rust host, call `Books::register(port, provider_token).await?`. Keep the instance alive and poll serially every 250 ms while active.

```rust
books.poll(|caller, title| async move {
    confirm_bookmark_in_native_ui(caller, title).await
}).await?;
```

Supply the native dialog function. Show both arguments and deny on dismissal. Both `assistant` and `reader` can search. Only `assistant` can request a bookmark. Each write requires a new host decision followed by a successful claim before the in-memory set changes. If completion fails, inspect `books.bookmarks()` before considering another request. Closing the host discards the set.

## Verify

Run in this directory on macOS with Rust 2024 edition support.

```sh
cargo fmt --check
cargo clippy --all-targets -- -D warnings
cargo test
```

For the integration test, start a fresh [Connect gateway](../../README.md) without another Books provider. Export matching throwaway `ERGON_CLIENT_TOKEN`, `ERGON_PROVIDER_TOKEN` and `ERGON_PORT` (default 4783) in the test shell. This test process plays both roles and replaces any Books registration.

```sh
cargo test gateway_round_trip -- --ignored
```

The test invokes the Tauri search command and expects `Swift by Example`. A separate Rust test client requests a denied bookmark and then an approved one. The test submits expired claim and completion IDs before the search. Both must leave the set unchanged and allow the next read. Stale sessions stop polling and require registration. Both decisions are scripted for this test.
