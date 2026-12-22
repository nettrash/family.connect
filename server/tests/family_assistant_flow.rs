//! The family's own assistant (#154, docs/protocol.md, "The family's own
//! assistant"): the owner's instructions, and the facts the family saves,
//! end to end against a mock provider that answers both chat and
//! embeddings requests.

mod common;
use axum::Router;
use axum::extract::{Path, State};
use axum::response::{IntoResponse, Json, Response};
use axum::routing::post;
use common::{TestServer, assert_error, spawn_server_with_config};
use family_connect::config::Config;
use family_connect::handlers_auth::scrub_account;
use serde_json::{Value, json};
use std::net::SocketAddr;
use std::sync::{Arc, Mutex};
use std::time::Duration;

const SERVER_PROMPT: &str = "You are the server's assistant.";
const TEXT_DEPLOYMENT: &str = "test-gpt";
const EMBEDDINGS_DEPLOYMENT: &str = "test-embeddings";

/// The words the facts' vectors are made of: one dimension per word, so a
/// question shares a direction with exactly the facts that share its words.
const VOCABULARY: [&str; 6] = ["wifi", "password", "peanuts", "birthday", "dog", "garden"];

/// Every request the provider was sent, by surface.
#[derive(Default)]
struct Mock {
    chats: Mutex<Vec<Value>>,
    embeddings: Mutex<Vec<Vec<String>>>,
    /// While set, the embeddings surface answers 500.
    embeddings_down: Mutex<bool>,
}

impl Mock {
    fn chats(&self) -> Vec<Value> {
        self.chats.lock().expect("mock lock").clone()
    }
    fn embeddings(&self) -> Vec<Vec<String>> {
        self.embeddings.lock().expect("mock lock").clone()
    }
}

/// A vector over [`VOCABULARY`], plus a small constant so no text is the
/// zero vector.
fn vector_of(text: &str) -> Vec<f32> {
    let lower = text.to_lowercase();
    let mut vector: Vec<f32> = VOCABULARY
        .iter()
        .map(|word| {
            #[allow(clippy::cast_precision_loss)]
            let count = lower.matches(word).count() as f32;
            count
        })
        .collect();
    vector.push(0.05);
    vector
}

async fn mock_chat(State(mock): State<Arc<Mock>>, Json(body): Json<Value>) -> Response {
    mock.chats.lock().expect("mock lock").push(body);
    (
        [(axum::http::header::CONTENT_TYPE, "text/event-stream")],
        concat!(
            "data: {\"choices\":[{\"delta\":{\"content\":\"Noted.\"}}]}\n\n",
            "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}],",
            "\"usage\":{\"prompt_tokens\":100,\"completion_tokens\":5}}\n\n",
            "data: [DONE]\n\n",
        ),
    )
        .into_response()
}

/// Two tokens per input, and the vectors in REVERSE order of `index`, so a
/// server that paired them by position would compare the wrong facts.
async fn mock_embeddings(
    Path(deployment): Path<String>,
    State(mock): State<Arc<Mock>>,
    Json(body): Json<Value>,
) -> Response {
    assert_eq!(
        deployment, EMBEDDINGS_DEPLOYMENT,
        "embeddings go to their own deployment"
    );
    let inputs: Vec<String> = body["input"]
        .as_array()
        .expect("input is a list")
        .iter()
        .map(|input| input.as_str().expect("a string").to_string())
        .collect();
    mock.embeddings
        .lock()
        .expect("mock lock")
        .push(inputs.clone());
    if *mock.embeddings_down.lock().expect("mock lock") {
        return (axum::http::StatusCode::INTERNAL_SERVER_ERROR, "down").into_response();
    }
    let data: Vec<Value> = inputs
        .iter()
        .enumerate()
        .rev()
        .map(|(index, input)| json!({"index": index, "embedding": vector_of(input)}))
        .collect();
    Json(json!({"data": data, "usage": {"prompt_tokens": 2 * inputs.len(), "total_tokens": 2 * inputs.len()}}))
        .into_response()
}

async fn spawn_mock() -> (Arc<Mock>, SocketAddr) {
    let mock = Arc::new(Mock::default());
    let router = Router::new()
        .route(
            "/openai/deployments/{deployment}/chat/completions",
            post(mock_chat),
        )
        .route(
            "/openai/deployments/{deployment}/embeddings",
            post(mock_embeddings),
        )
        .with_state(mock.clone());
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
        .await
        .expect("binding the mock provider port");
    let addr = listener.local_addr().expect("mock local addr");
    tokio::spawn(async move {
        axum::serve(listener, router)
            .await
            .expect("mock provider crashed");
    });
    (mock, addr)
}

fn assistant_config(cfg: &mut Config, addr: SocketAddr) {
    cfg.ai.enabled = true;
    cfg.ai.endpoint = format!("http://{addr}");
    cfg.ai.deployment = TEXT_DEPLOYMENT.to_string();
    cfg.ai.api_key = "test-key".to_string();
    cfg.ai.processor = "Microsoft — Azure OpenAI".to_string();
    cfg.ai.title = "Assistant".to_string();
    cfg.ai.system_prompt = SERVER_PROMPT.to_string();
}

/// A server whose assistant can embed.
async fn server(addr: SocketAddr) -> TestServer {
    server_tweaked(addr, |_| {}).await
}

async fn server_tweaked(addr: SocketAddr, extra: impl FnOnce(&mut Config)) -> TestServer {
    spawn_server_with_config(move |cfg| {
        assistant_config(cfg, addr);
        cfg.ai.embeddings.deployment.deployment = EMBEDDINGS_DEPLOYMENT.to_string();
        extra(cfg);
    })
    .await
}

/// An owner and a member of one family.
async fn family(ts: &TestServer) -> (String, String, i64) {
    let (owner, _) = ts.register("olive", "Olive").await;
    let (family_id, code) = ts.create_family(&owner, "The Smiths").await;
    ts.set_open_policy(&owner).await;
    let (member, _) = ts.register("junior", "Junior").await;
    ts.join(&member, &code, "joined").await;
    (owner, member, family_id)
}

fn facts_path(family_id: i64) -> String {
    format!("/families/{family_id}/assistant/facts")
}

async fn add_fact(ts: &TestServer, token: &str, family_id: i64, text: &str) -> reqwest::Response {
    ts.post(token, &facts_path(family_id), json!({"text": text}))
        .await
}

/// Add a fact that must be taken, and return it.
async fn added(ts: &TestServer, token: &str, family_id: i64, text: &str) -> Value {
    let response = add_fact(ts, token, family_id, text).await;
    assert_eq!(response.status(), 201, "adding {text:?}");
    let body: Value = response.json().await.expect("JSON");
    body["fact"].clone()
}

async fn facts(ts: &TestServer, token: &str, family_id: i64) -> Vec<Value> {
    let response = ts.get(token, &facts_path(family_id)).await;
    assert_eq!(response.status(), 200);
    let body: Value = response.json().await.expect("JSON");
    body["facts"].as_array().cloned().expect("a list")
}

async fn patch(ts: &TestServer, token: &str, body: Value) -> reqwest::Response {
    ts.patch(token, "/families/mine", body).await
}

async fn my_family(ts: &TestServer, token: &str) -> Value {
    let response = ts.get(token, "/families/mine").await;
    assert_eq!(response.status(), 200);
    response.json().await.expect("JSON")
}

async fn ai_chat_id(ts: &TestServer, token: &str) -> i64 {
    let body: Value = ts.get(token, "/chats").await.json().await.expect("JSON");
    body["chats"]
        .as_array()
        .expect("chats")
        .iter()
        .map(|entry| &entry["chat"])
        .find(|chat| chat["kind"] == "ai")
        .and_then(|chat| chat["id"].as_i64())
        .expect("the assistant chat")
}

async fn messages_in(ts: &TestServer, token: &str, chat_id: i64) -> Vec<Value> {
    let body: Value = ts
        .get(token, &format!("/chats/{chat_id}/messages"))
        .await
        .json()
        .await
        .expect("JSON");
    body["messages"].as_array().cloned().unwrap_or_default()
}

async fn eventually<T>(what: &str, mut probe: impl AsyncFnMut() -> Option<T>) -> T {
    let deadline = tokio::time::Instant::now() + Duration::from_secs(60);
    loop {
        if let Some(found) = probe().await {
            return found;
        }
        assert!(tokio::time::Instant::now() < deadline, "{what}");
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
}

/// Ask in the member's own assistant chat and wait for the FINISHED answer
/// and its `ai_usage` row; return the system prompt the provider was sent.
async fn ask(ts: &TestServer, mock: &Mock, token: &str, question: &str) -> String {
    let chat_id = ai_chat_id(ts, token).await;
    let before = mock.chats().len();
    let sent = ts
        .post_message(token, chat_id, &uuid::Uuid::new_v4().to_string(), question)
        .await;
    assert_eq!(sent.status(), 201);
    let asked: Value = sent.json().await.expect("JSON");
    let asked_id = asked["message"]["id"].as_i64().expect("an id");
    let answer = eventually("the assistant never finished", async || {
        messages_in(ts, token, chat_id)
            .await
            .into_iter()
            .find(|message| {
                message["id"].as_i64().is_some_and(|id| id > asked_id)
                    && message["edit_seq"].as_i64().is_some()
            })
    })
    .await;
    let answer_id = answer["id"].as_i64().expect("an id");
    eventually("the answer was never counted", async || {
        let counted: i64 =
            sqlx::query_scalar("SELECT count(*) FROM ai_usage WHERE message_id = $1")
                .bind(answer_id)
                .fetch_one(&ts.state.pool)
                .await
                .expect("count");
        (counted == 1).then_some(())
    })
    .await;
    let chats = mock.chats();
    assert_eq!(chats.len(), before + 1, "one chat request per question");
    system_prompt_of(chats.last().expect("a chat request"))
}

fn system_prompt_of(request: &Value) -> String {
    request["messages"]
        .as_array()
        .expect("messages")
        .iter()
        .find(|message| message["role"] == "system")
        .and_then(|message| message["content"].as_str())
        .expect("a system message")
        .to_string()
}

const INSTRUCTIONS_INTRO: &str = "The family you are answering wrote these instructions for you.";
const FACTS_INTRO: &str = "Facts this family saved for you to know";

#[tokio::test]
#[ignore = "requires PostgreSQL"]
async fn the_owner_writes_the_instructions_and_every_member_reads_them() {
    let (mock, addr) = spawn_mock().await;
    let ts = server(addr).await;
    let (owner, member, family_id) = family(&ts).await;

    // Empty by default, on both reads, for both of them.
    for token in [&owner, &member] {
        assert_eq!(my_family(&ts, token).await["family"]["ai_instructions"], "");
        let me: Value = ts.get(token, "/me").await.json().await.expect("JSON");
        assert_eq!(me["family"]["ai_instructions"], "");
    }
    let untuned = ask(&ts, &mock, &member, "Hello").await;
    assert!(untuned.starts_with(SERVER_PROMPT), "{untuned}");
    assert!(!untuned.contains(INSTRUCTIONS_INTRO), "{untuned}");

    // Only the owner writes them; null, overlong and control characters are
    // refused before anything is written.
    assert_error(
        patch(&ts, &member, json!({"ai_instructions": "Be rude."})).await,
        403,
        "not_family_owner",
    )
    .await;
    assert_error(
        patch(&ts, &owner, json!({"ai_instructions": null})).await,
        400,
        "validation",
    )
    .await;
    assert_error(
        patch(&ts, &owner, json!({"ai_instructions": "x".repeat(2001)})).await,
        400,
        "validation",
    )
    .await;
    let response = patch(
        &ts,
        &owner,
        json!({"ai_instructions": "  Answer briefly.\r\nCall Grandma \"Babushka\".  "}),
    )
    .await;
    assert_eq!(response.status(), 200);
    let written = "Answer briefly.\nCall Grandma \"Babushka\".";
    let body: Value = response.json().await.expect("JSON");
    assert_eq!(body["family"]["ai_instructions"], written);
    for token in [&owner, &member] {
        assert_eq!(
            my_family(&ts, token).await["family"]["ai_instructions"],
            written
        );
        let me: Value = ts.get(token, "/me").await.json().await.expect("JSON");
        assert_eq!(me["family"]["ai_instructions"], written);
        assert_eq!(me["families"][0]["ai_instructions"], written);
    }
    // Another setting leaves them alone.
    let body: Value = patch(&ts, &owner, json!({"ai_greeting": true}))
        .await
        .json()
        .await
        .expect("JSON");
    assert_eq!(body["family"]["ai_instructions"], written);

    // Sealed under the family's key (#59).
    let sealed: Vec<u8> = sqlx::query_scalar("SELECT ai_instructions FROM families WHERE id = $1")
        .bind(family_id)
        .fetch_one(&ts.state.pool)
        .await
        .expect("the row");
    assert_eq!(sealed[0], 0x01);
    assert!(
        !sealed.windows(9).any(|window| window == b"Babushka\""),
        "the instructions are not stored in the clear"
    );

    // After the server's prompt, before the language line, which stays last.
    let tuned = ask(&ts, &mock, &member, "Hello again").await;
    let server_at = tuned.find(SERVER_PROMPT).expect("the server's prompt");
    let family_at = tuned.find(INSTRUCTIONS_INTRO).expect("the family's");
    assert_eq!(server_at, 0, "{tuned}");
    assert!(family_at > server_at);
    assert!(tuned.contains(written), "{tuned}");
    let untuned_tail = untuned.rsplit("\n\n").next().expect("a last part");
    assert!(
        tuned.ends_with(untuned_tail),
        "the language line is still the last word: {tuned}"
    );

    // "" clears them, and the prompt is again what it was.
    let body: Value = patch(&ts, &owner, json!({"ai_instructions": ""}))
        .await
        .json()
        .await
        .expect("JSON");
    assert_eq!(body["family"]["ai_instructions"], "");
    let cleared: Option<Vec<u8>> =
        sqlx::query_scalar("SELECT ai_instructions FROM families WHERE id = $1")
            .bind(family_id)
            .fetch_one(&ts.state.pool)
            .await
            .expect("the row");
    assert_eq!(cleared, None);
    assert_eq!(ask(&ts, &mock, &member, "Hello").await, untuned);
    assert!(
        mock.embeddings().is_empty(),
        "instructions alone send nothing to the embeddings deployment"
    );
}

#[tokio::test]
#[ignore = "requires PostgreSQL"]
async fn every_member_reads_the_facts_and_the_owner_decides_who_adds_them() {
    let (_mock, addr) = spawn_mock().await;
    let ts = server(addr).await;
    let (owner, member, family_id) = family(&ts).await;
    let member_id = ts.user_id(&member).await;

    let family = &my_family(&ts, &member).await;
    assert_eq!(family["family"]["ai_facts"], false);
    assert_eq!(family["family"]["ai_facts_editors"], "owner");
    assert_eq!(family["assistant"]["instructions"], true);
    assert_eq!(family["assistant"]["facts"], true);

    // Owner only, by default.
    assert_error(
        add_fact(&ts, &member, family_id, "The dog is Rex.").await,
        403,
        "not_family_owner",
    )
    .await;
    let owners = added(
        &ts,
        &owner,
        family_id,
        "  The wifi password is summer2026. ",
    )
    .await;
    assert_eq!(owners["text"], "The wifi password is summer2026.");
    assert_eq!(owners["added_by"], ts.user_id(&owner).await);
    // Every member reads the list.
    assert_eq!(facts(&ts, &member, family_id).await, vec![owners.clone()]);

    // Bad texts and bad settings are refused.
    assert_error(
        add_fact(&ts, &owner, family_id, "   ").await,
        400,
        "validation",
    )
    .await;
    assert_error(
        add_fact(&ts, &owner, family_id, &"x".repeat(501)).await,
        400,
        "validation",
    )
    .await;
    assert_eq!(
        add_fact(&ts, &owner, family_id, &"x".repeat(500))
            .await
            .status(),
        201
    );
    assert_error(
        patch(&ts, &owner, json!({"ai_facts_editors": "everyone"})).await,
        400,
        "validation",
    )
    .await;
    assert_error(
        patch(&ts, &member, json!({"ai_facts_editors": "members"})).await,
        403,
        "not_family_owner",
    )
    .await;

    // Every member, once the owner says so.
    let body: Value = patch(&ts, &owner, json!({"ai_facts_editors": "members"}))
        .await
        .json()
        .await
        .expect("JSON");
    assert_eq!(body["family"]["ai_facts_editors"], "members");
    let members = added(&ts, &member, family_id, "The dog is Rex.").await;
    assert_eq!(members["added_by"], member_id);
    let second = added(&ts, &member, family_id, "Mia's birthday is 3 May.").await;

    // A member removes their own and nobody else's; the owner any.
    let path = |fact: &Value| format!("{}/{}", facts_path(family_id), fact["id"]);
    assert_error(
        ts.delete(&member, &path(&owners)).await,
        403,
        "not_fact_author",
    )
    .await;
    assert_eq!(ts.delete(&member, &path(&members)).await.status(), 204);
    assert_error(
        ts.delete(&member, &path(&members)).await,
        404,
        "fact_not_found",
    )
    .await;
    // Back to owner only: the author may still take back their own words.
    patch(&ts, &owner, json!({"ai_facts_editors": "owner"})).await;
    assert_error(
        add_fact(&ts, &member, family_id, "More.").await,
        403,
        "not_family_owner",
    )
    .await;
    let third = added(&ts, &owner, family_id, "The garden gate sticks.").await;
    assert_eq!(ts.delete(&member, &path(&second)).await.status(), 204);
    assert_eq!(ts.delete(&owner, &path(&third)).await.status(), 204);

    // All at once: the owner only.
    assert_error(
        ts.delete(&member, &facts_path(family_id)).await,
        403,
        "not_family_owner",
    )
    .await;
    assert_eq!(facts(&ts, &member, family_id).await.len(), 2);
    assert_eq!(
        ts.delete(&owner, &facts_path(family_id)).await.status(),
        204
    );
    assert!(facts(&ts, &member, family_id).await.is_empty());
}

#[tokio::test]
#[ignore = "requires PostgreSQL"]
async fn with_the_switch_off_nothing_leaves_and_turning_it_on_sends_the_closest_facts() {
    let (mock, addr) = spawn_mock().await;
    let ts = server(addr).await;
    let (owner, member, family_id) = family(&ts).await;

    // Saved with the switch off: stored, sealed, and not embedded.
    let saved = [
        "The wifi password at the summer house is summer2026.",
        "Mia is allergic to peanuts.",
        "Grandpa's birthday is 3 May.",
        "The dog is called Rex.",
        "The garden gate sticks; lift it.",
        "The wifi in the flat has no password.",
        "Mia's dog walker comes on Tuesdays.",
    ];
    for text in saved {
        added(&ts, &owner, family_id, text).await;
    }
    assert!(
        mock.embeddings().is_empty(),
        "nothing leaves while it is off"
    );
    let rows: Vec<(Vec<u8>, Option<Vec<u8>>)> =
        sqlx::query_as("SELECT text, embedding FROM assistant_facts WHERE family_id = $1")
            .bind(family_id)
            .fetch_all(&ts.state.pool)
            .await
            .expect("rows");
    assert_eq!(rows.len(), saved.len());
    for (text, embedding) in &rows {
        assert_eq!(text[0], 0x01, "sealed");
        assert!(!text.windows(7).any(|window| window == b"peanuts"));
        assert!(embedding.is_none());
    }
    // A question sends no fact and asks for no embedding.
    let prompt = ask(&ts, &mock, &member, "What is the wifi password?").await;
    assert!(!prompt.contains(FACTS_INTRO), "{prompt}");
    assert!(mock.embeddings().is_empty());

    // On: the saved facts are embedded in the background, all of them.
    let response = patch(&ts, &owner, json!({"ai_facts": true})).await;
    assert_eq!(response.status(), 200);
    eventually("the saved facts were never embedded", async || {
        let pending: i64 = sqlx::query_scalar(
            "SELECT count(*) FROM assistant_facts WHERE family_id = $1 AND embedding IS NULL",
        )
        .bind(family_id)
        .fetch_one(&ts.state.pool)
        .await
        .expect("count");
        (pending == 0).then_some(())
    })
    .await;
    let catch_up = mock.embeddings();
    assert_eq!(catch_up.len(), 1, "one request for seven facts");
    assert_eq!(catch_up[0].len(), saved.len());
    let sealed: Vec<u8> =
        sqlx::query_scalar("SELECT embedding FROM assistant_facts WHERE family_id = $1 LIMIT 1")
            .bind(family_id)
            .fetch_one(&ts.state.pool)
            .await
            .expect("an embedding");
    assert_eq!(sealed[0], 0x01, "the embedding is sealed too");

    // A question is embedded ALONE — every fact already has a vector — and
    // the closest five go with it, closest first, as background.
    let prompt = ask(&ts, &mock, &member, "What is the wifi password?").await;
    let embedded = mock.embeddings();
    assert_eq!(embedded.len(), 2);
    assert_eq!(embedded[1], vec!["What is the wifi password?".to_string()]);
    let note = &prompt[prompt.find(FACTS_INTRO).expect("the facts note")..];
    let listed: Vec<&str> = note
        .lines()
        .filter_map(|line| line.strip_prefix("- "))
        .collect();
    assert_eq!(listed.len(), 5, "{note}");
    assert_eq!(listed[0], saved[0], "both words match: the closest");
    assert_eq!(listed[1], saved[5]);
    assert!(
        prompt.find(FACTS_INTRO) > prompt.find(SERVER_PROMPT),
        "after the server's prompt"
    );
    // Booked with the answer: the chat's 100 + 5 and the question's 2.
    let usage: (i32, i32) = sqlx::query_as(
        "SELECT prompt_tokens, completion_tokens FROM ai_usage
         WHERE family_id = $1 AND message_id IS NOT NULL
         ORDER BY id DESC LIMIT 1",
    )
    .bind(family_id)
    .fetch_one(&ts.state.pool)
    .await
    .expect("usage");
    assert_eq!(usage, (102, 5));
    // And the catch-up's 14, against whoever turned it on.
    let caught_up: i64 = sqlx::query_scalar(
        "SELECT sum(prompt_tokens) FROM ai_usage WHERE family_id = $1 AND message_id IS NULL",
    )
    .bind(family_id)
    .fetch_one(&ts.state.pool)
    .await
    .expect("usage");
    assert_eq!(caught_up, 14);

    // A fact saved while it is on is embedded when it is saved.
    added(&ts, &owner, family_id, "The car key is in the blue bowl.").await;
    let embedded = mock.embeddings();
    assert_eq!(
        embedded.last().expect("a request"),
        &vec!["The car key is in the blue bowl.".to_string()]
    );

    // Off again: kept, and nothing sent.
    let requests = mock.embeddings().len();
    patch(&ts, &owner, json!({"ai_facts": false})).await;
    let prompt = ask(&ts, &mock, &member, "What is the wifi password?").await;
    assert!(!prompt.contains(FACTS_INTRO), "{prompt}");
    assert_eq!(mock.embeddings().len(), requests);
    assert_eq!(facts(&ts, &member, family_id).await.len(), saved.len() + 1);
}

#[tokio::test]
#[ignore = "requires PostgreSQL"]
async fn a_failed_embedding_never_fails_a_save_or_an_answer() {
    let (mock, addr) = spawn_mock().await;
    let ts = server(addr).await;
    let (owner, member, family_id) = family(&ts).await;
    patch(&ts, &owner, json!({"ai_facts": true})).await;

    *mock.embeddings_down.lock().expect("mock lock") = true;
    added(&ts, &owner, family_id, "The wifi password is summer2026.").await;
    let prompt = ask(&ts, &mock, &member, "What is the wifi password?").await;
    assert!(
        !prompt.contains(FACTS_INTRO),
        "answered without them: {prompt}"
    );

    // Back up: the next question catches the fact up in its own request.
    *mock.embeddings_down.lock().expect("mock lock") = false;
    let prompt = ask(&ts, &mock, &member, "What is the wifi password?").await;
    assert!(
        prompt.contains("- The wifi password is summer2026."),
        "{prompt}"
    );
    assert_eq!(
        mock.embeddings().last().expect("a request"),
        &vec![
            "What is the wifi password?".to_string(),
            "The wifi password is summer2026.".to_string()
        ]
    );
    // Stored: the question after that is embedded alone.
    ask(&ts, &mock, &member, "And the wifi?").await;
    assert_eq!(
        mock.embeddings().last().expect("a request"),
        &vec!["And the wifi?".to_string()]
    );

    // A vector from another deployment is another space: embedded again.
    sqlx::query("UPDATE assistant_facts SET embedding_model = 'retired' WHERE family_id = $1")
        .bind(family_id)
        .execute(&ts.state.pool)
        .await
        .expect("retag");
    ask(&ts, &mock, &member, "Wifi?").await;
    assert_eq!(
        mock.embeddings().last().expect("a request"),
        &vec![
            "Wifi?".to_string(),
            "The wifi password is summer2026.".to_string()
        ]
    );
}

/// `[ai.embeddings] query_prefix` goes in front of every QUESTION and never
/// in front of a fact: not when one is saved, and not when one waiting for
/// a vector travels with a question.
#[tokio::test]
#[ignore = "requires PostgreSQL"]
async fn the_query_prefix_goes_with_each_question_and_never_with_a_fact() {
    // No word of VOCABULARY in it, so the ranking below is the question's.
    const PREFIX: &str = "Instruct: Find the family facts that answer the question\nQuery:";
    let (mock, addr) = spawn_mock().await;
    let ts = server_tweaked(addr, |cfg| {
        cfg.ai.embeddings.query_prefix = PREFIX.to_string();
    })
    .await;
    let (owner, member, family_id) = family(&ts).await;
    patch(&ts, &owner, json!({"ai_facts": true})).await;

    // Saved: embedded as written.
    added(&ts, &owner, family_id, "The wifi password is summer2026.").await;
    assert_eq!(
        mock.embeddings().last().expect("a request"),
        &vec!["The wifi password is summer2026.".to_string()]
    );

    // One left waiting, then caught up with a question: only the question
    // has the prefix.
    *mock.embeddings_down.lock().expect("mock lock") = true;
    added(&ts, &owner, family_id, "The dog is called Rex.").await;
    *mock.embeddings_down.lock().expect("mock lock") = false;
    let prompt = ask(&ts, &mock, &member, "What is the wifi password?").await;
    assert_eq!(
        mock.embeddings().last().expect("a request"),
        &vec![
            format!("{PREFIX}What is the wifi password?"),
            "The dog is called Rex.".to_string()
        ]
    );
    let note = &prompt[prompt.find(FACTS_INTRO).expect("the facts note")..];
    let first = note.lines().find_map(|line| line.strip_prefix("- "));
    assert_eq!(first, Some("The wifi password is summer2026."), "{note}");
    assert!(
        !prompt.contains("Instruct:"),
        "the prefix never reaches the chat: {prompt}"
    );

    // Every fact has a vector now: the next question goes alone, prefixed.
    ask(&ts, &mock, &member, "And the dog?").await;
    assert_eq!(
        mock.embeddings().last().expect("a request"),
        &vec![format!("{PREFIX}And the dog?")]
    );
}

#[tokio::test]
#[ignore = "requires PostgreSQL"]
async fn one_familys_facts_never_reach_another_familys_question() {
    let (mock, addr) = spawn_mock().await;
    let ts = server(addr).await;
    let (owner, member, family_id) = family(&ts).await;
    patch(&ts, &owner, json!({"ai_facts": true})).await;
    added(
        &ts,
        &owner,
        family_id,
        "The Smiths' wifi password is smith.",
    )
    .await;

    let (other_owner, _) = ts.register("jones", "Jones").await;
    let (other_family, _) = ts.create_family(&other_owner, "The Joneses").await;
    patch(&ts, &other_owner, json!({"ai_facts": true})).await;
    added(
        &ts,
        &other_owner,
        other_family,
        "The Joneses' wifi password is jones.",
    )
    .await;

    let smiths = ask(&ts, &mock, &member, "What is the wifi password?").await;
    assert!(smiths.contains("smith."), "{smiths}");
    assert!(!smiths.contains("jones."), "{smiths}");
    let joneses = ask(&ts, &mock, &other_owner, "What is the wifi password?").await;
    assert!(joneses.contains("jones."), "{joneses}");
    assert!(!joneses.contains("smith."), "{joneses}");

    // Nor is one family's list read through another's id.
    assert_error(
        ts.get(&member, &facts_path(other_family)).await,
        404,
        "family_not_found",
    )
    .await;
}

/// A fact is its author's words going to the model, so it leaves the server
/// only while its author agrees to the assistant (#262). One who stops has
/// their facts neither embedded nor sent — not even one saved while facts
/// were off — and they come back when the author agrees again. The family's
/// list shows them throughout.
#[tokio::test]
#[ignore = "requires PostgreSQL"]
async fn a_fact_leaves_the_server_only_while_its_author_agrees_to_the_assistant() {
    let (mock, addr) = spawn_mock().await;
    let ts = server(addr).await;
    let (owner, member, family_id) = family(&ts).await;
    patch(&ts, &owner, json!({"ai_facts_editors": "members"})).await;
    let owners = "The wifi password at the summer house is summer2026.";
    let members = "Junior's dog is called Rex.";
    // Saved while facts are off: nothing embedded yet.
    added(&ts, &owner, family_id, owners).await;
    added(&ts, &member, family_id, members).await;
    let stopped = ts
        .post(&member, "/me/assistant-consent", json!({"granted": false}))
        .await;
    assert_eq!(stopped.status(), 200);

    // On: the catch-up embeds the owner's fact alone.
    patch(&ts, &owner, json!({"ai_facts": true})).await;
    let embedded = async || -> i64 {
        sqlx::query_scalar(
            "SELECT count(*) FROM assistant_facts WHERE family_id = $1 AND embedding IS NOT NULL",
        )
        .bind(family_id)
        .fetch_one(&ts.state.pool)
        .await
        .expect("count")
    };
    eventually("the owner's fact was never embedded", async || {
        (embedded().await > 0).then_some(())
    })
    .await;
    assert_eq!(mock.embeddings(), vec![vec![owners.to_string()]]);
    assert_eq!(embedded().await, 1, "the member's fact is left alone");

    // A question carries the owner's fact, and neither sends nor catches up
    // the member's.
    let question = "What is the wifi password?";
    let prompt = ask(&ts, &mock, &owner, question).await;
    assert!(prompt.contains(owners), "{prompt}");
    assert!(!prompt.contains(members), "{prompt}");
    assert_eq!(
        mock.embeddings().last().expect("a request"),
        &vec![question.to_string()]
    );
    assert_eq!(facts(&ts, &owner, family_id).await.len(), 2, "still listed");

    // Agreeing again brings it back: caught up with the next question, and sent.
    let agreed = ts
        .post(&member, "/me/assistant-consent", json!({"granted": true}))
        .await;
    assert_eq!(agreed.status(), 200);
    let prompt = ask(&ts, &mock, &owner, question).await;
    assert!(prompt.contains(members), "{prompt}");
    assert_eq!(
        mock.embeddings().last().expect("a request"),
        &vec![question.to_string(), members.to_string()]
    );
}

#[tokio::test]
#[ignore = "requires PostgreSQL"]
async fn deleting_an_account_takes_its_facts_and_leaving_a_family_does_not() {
    let (_mock, addr) = spawn_mock().await;
    let ts = server(addr).await;
    let (owner, member, family_id) = family(&ts).await;
    patch(&ts, &owner, json!({"ai_facts_editors": "members"})).await;
    added(&ts, &owner, family_id, "The owner's fact.").await;
    added(&ts, &member, family_id, "The member's fact.").await;
    let (third, _) = ts.register("third", "Third").await;
    let code = my_family(&ts, &owner).await["family"]["invite_code"]
        .as_str()
        .expect("the owner sees the code")
        .to_string();
    ts.join(&third, &code, "joined").await;
    added(&ts, &third, family_id, "The leaver's fact.").await;

    // Leaving keeps them: the family saved them for itself.
    assert_eq!(
        ts.post(&third, "/families/leave", json!({})).await.status(),
        204
    );
    assert_eq!(facts(&ts, &owner, family_id).await.len(), 3);

    // Deleting the account takes them, with their embeddings.
    let member_id = ts.user_id(&member).await;
    scrub_account(&ts.state, member_id, None)
        .await
        .expect("the scrub runs");
    let left: Vec<String> = facts(&ts, &owner, family_id)
        .await
        .iter()
        .map(|fact| fact["text"].as_str().expect("text").to_string())
        .collect();
    assert_eq!(left, vec!["The owner's fact.", "The leaver's fact."]);
}

#[tokio::test]
#[ignore = "requires PostgreSQL"]
async fn adding_a_fact_needs_the_members_consent_and_the_every_family_ceiling() {
    let (_mock, addr) = spawn_mock().await;
    let ts = server_tweaked(addr, |cfg| cfg.limits.max_assistant_facts = 2).await;
    let (owner, _) = ts.register("olive", "Olive").await;
    let (family_id, code) = ts.create_family(&owner, "The Smiths").await;
    ts.set_open_policy(&owner).await;
    patch(&ts, &owner, json!({"ai_facts_editors": "members"})).await;
    let (shy, _) = ts.register_without_assistant_consent("shy", "Shy").await;
    ts.join(&shy, &code, "joined").await;

    assert_error(
        add_fact(&ts, &shy, family_id, "A fact.").await,
        403,
        "assistant_consent_required",
    )
    .await;
    added(&ts, &owner, family_id, "One.").await;
    added(&ts, &owner, family_id, "Two.").await;
    assert_error(
        add_fact(&ts, &owner, family_id, "Three.").await,
        409,
        "facts_full",
    )
    .await;
}

#[tokio::test]
#[ignore = "requires PostgreSQL"]
async fn without_an_embeddings_deployment_the_server_offers_the_instructions_alone() {
    let (_mock, addr) = spawn_mock().await;
    let ts = spawn_server_with_config(move |cfg| assistant_config(cfg, addr)).await;
    let (owner, member, family_id) = family(&ts).await;

    let family = my_family(&ts, &member).await;
    assert_eq!(family["assistant"]["instructions"], true);
    assert_eq!(family["assistant"]["facts"], false);
    assert_error(
        add_fact(&ts, &owner, family_id, "A fact.").await,
        403,
        "facts_unavailable",
    )
    .await;
    // The list still reads (and could still be emptied).
    assert!(facts(&ts, &member, family_id).await.is_empty());
    assert_eq!(
        patch(&ts, &owner, json!({"ai_instructions": "Be brief."}))
            .await
            .status(),
        200
    );
}
