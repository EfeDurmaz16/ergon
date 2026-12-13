use super::*;
use std::{env, future::ready, thread};
use tauri::{
    WebviewWindowBuilder, async_runtime::block_on, ipc::CallbackFn, test::*, webview::InvokeRequest,
};

fn search(
    port: u16,
    token: String,
    label: &str,
    query: &str,
) -> std::result::Result<String, Value> {
    let app = attach(mock_builder(), port, token)
        .unwrap()
        .build(mock_context(noop_assets()))
        .unwrap();
    let window = WebviewWindowBuilder::new(&app, label, Default::default())
        .build()
        .unwrap();
    get_ipc_response(
        &window,
        InvokeRequest {
            cmd: "search_books".into(),
            callback: CallbackFn(0),
            error: CallbackFn(1),
            url: "tauri://localhost/".parse().unwrap(),
            body: json!({"query":query}).into(),
            headers: Default::default(),
            invoke_key: INVOKE_KEY.into(),
        },
    )
    .map(|response| response.deserialize().unwrap())
}

#[test]
fn client_command_rejects_unknown_views_and_oversized_input_before_network() {
    for (label, query) in [("untrusted", "Swift"), ("main", "x".repeat(4097).as_str())] {
        assert_eq!(
            search(4783, "x".repeat(32), label, query),
            Err(json!("invalid request"))
        );
    }
}

#[test]
fn malformed_writes_never_reach_approval() {
    let mut books = Books {
        peer: Peer::new(4783, "x".repeat(32)).unwrap(),
        session: "example".into(),
        bookmarks: BTreeSet::new(),
    };
    let lookup =
        json!({"name": "searchBooks", "arguments": {"query": "Swift"}, "caller": "reader"});
    assert_eq!(
        block_on(books.execute(&lookup, &Value::Null, |_, _| async { panic!() })).unwrap(),
        TITLES[0]
    );
    for (caller, args) in [
        ("reader", json!({"title": TITLES[0]})),
        ("other", json!({"title": TITLES[0]})),
        ("assistant", json!({"title": TITLES[0], "approved": true})),
        ("assistant", json!({"title": "Unknown"})),
    ] {
        let job = json!({"name":"bookmarkBook","arguments":args,"caller":caller});
        assert!(block_on(books.execute(&job, &Value::Null, |_, _| async { panic!() })).is_err());
    }
    assert!(books.bookmarks().is_empty());
}

#[test]
#[ignore = "requires a fresh loopback Connect gateway and synthetic credentials"]
fn gateway_round_trip() {
    let port: u16 = env::var("ERGON_PORT")
        .unwrap_or_else(|_| "4783".into())
        .parse()
        .unwrap();
    let token = env::var("ERGON_CLIENT_TOKEN").unwrap();
    let mut books = block_on(Books::register(
        port,
        env::var("ERGON_PROVIDER_TOKEN").unwrap(),
    ))
    .unwrap();
    // A job delivered before disconnect now has an expired ID. Cover both claim and finish.
    let expired = json!({"id": "expired", "name": "bookmarkBook",
        "arguments": {"title": TITLES[0]}, "caller": "assistant"});
    for approved in [true, false] {
        assert_eq!(
            block_on(books.handle(&expired, |_, _| ready(approved))),
            Ok(true)
        );
    }
    assert!(books.bookmarks().is_empty());
    let session = std::mem::replace(&mut books.session, "stale".into());
    for approved in [true, false] {
        assert_eq!(
            block_on(books.handle(&expired, |_, _| ready(approved))),
            Err(REJECTED)
        );
    }
    books.session = session;

    let provider = thread::spawn(move || {
        for step in 0..3 {
            let mut handled = false;
            for _ in 0..40 {
                handled = block_on(books.poll(|caller, title| {
                    assert!(step > 0);
                    assert_eq!(caller, "assistant");
                    assert_eq!(title, TITLES[0]);
                    ready(step == 2)
                }))
                .unwrap();
                if handled {
                    break;
                }
                thread::sleep(Duration::from_millis(250));
            }
            assert!(handled);
            assert_eq!(books.bookmarks().contains(TITLES[0]), step == 2);
        }
    });
    assert_eq!(
        search(port, token.clone(), "main", "Swift").unwrap(),
        TITLES[0]
    );
    // An independent test client requests writes. No such renderer command is installed.
    let client = Peer::new(port, token).unwrap();
    let bookmark = json!({"appId":"books","name":"bookmarkBook","arguments":{"title": TITLES[0]}});
    assert!(block_on(client.post("call", bookmark.clone())).is_err());
    assert_eq!(
        block_on(client.post("call", bookmark)).unwrap()["value"],
        "Bookmarked Swift by Example"
    );
    provider.join().unwrap();
}
