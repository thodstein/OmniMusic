mod common;

use common::{fixture_json, spawn_mock, test_network, test_session, MockState};
use deezer_full::{
    deezer_flow_tuners_with_endpoints, flow_tracks_with_tuner_and_endpoints, DeezerEndpoints,
    DeezerGraphQLEndpoints,
};
use serde_json::{json, Value};

fn endpoints_for(base: &str) -> DeezerEndpoints {
    DeezerEndpoints {
        gw_url: format!("{base}/ajax/gw-light.php"),
        media_url: format!("{base}/v1/get_url"),
        rest_url: base.to_string(),
        user_agent: "OmniMusic-DeezerTest/1.0".to_string(),
    }
}

fn graphql_endpoints_for(base: &str) -> DeezerGraphQLEndpoints {
    DeezerGraphQLEndpoints {
        auth_url: format!("{base}/login/arl?jo=p&rto=c&i=c"),
        api_url: format!("{base}/api"),
    }
}

fn radio_response(tuner: &str) -> Value {
    json!({
        "error": [],
        "results": {
            "data": [
                {"SNG_ID": "3135556", "SNG_TITLE": "Flow Track", "DURATION": 200, "ART_NAME": "Artist"}
            ],
            "tuner": tuner
        }
    })
}

fn flow_header_response(id: &str, title: &str) -> Value {
    json!({
        "error": [],
        "data": {
            "flowConfig": {"id": id, "title": title, "__typename": "FlowConfig"}
        }
    })
}

#[tokio::test]
async fn flow_tuners_renews_pipe_once_and_resolves_headers() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let session = test_session();
    let gw = endpoints_for(&base);
    let graphql = graphql_endpoints_for(&base);

    state.push_flow(200, radio_response("initial"));
    state.push_auth(200, json!({"jwt": "jwt-token-1"}));
    state.push_pipe(200, fixture_json("graphql_tuner.json"));
    state.push_pipe(200, flow_header_response("initial", "Initial Mix"));
    state.push_pipe(200, flow_header_response("future_27", "  Future Mix  "));

    let tuners = deezer_flow_tuners_with_endpoints(&network, &session, &gw, &graphql)
        .await
        .expect("tuners");
    assert_eq!(tuners.len(), 2);
    assert_eq!(tuners[0].id, "initial");
    assert_eq!(tuners[0].title, "Initial Mix");
    assert_eq!(tuners[1].id, "future_27");
    assert_eq!(tuners[1].title, "Future Mix");
    let serialized = serde_json::to_value(&tuners[0]).expect("serialize tuner");
    assert_eq!(serialized, json!({"id": "initial", "title": "Initial Mix"}));

    let captured = state.captured();
    let radio = captured
        .iter()
        .find(|request| request.query_param("method").as_deref() == Some("radio.getUserRadio"))
        .expect("radio request");
    assert_eq!(radio.json_body(), json!({"user_id": "1000001"}));
    assert_eq!(
        radio.header("cookie"),
        Some("arl=synthetic-arl-value; sid=synthetic-sid-value")
    );

    let auth: Vec<_> = captured
        .iter()
        .filter(|request| request.path == "/login/arl")
        .collect();
    assert_eq!(auth.len(), 1);
    assert_eq!(
        auth[0].header("cookie"),
        Some("arl=synthetic-arl-value; sid=synthetic-sid-value")
    );
    assert!(auth[0].header("authorization").is_none());
    assert!(auth[0].body.is_empty());

    let pipe: Vec<_> = captured
        .iter()
        .filter(|request| request.path == "/api")
        .collect();
    assert_eq!(pipe.len(), 3);
    for request in &pipe {
        assert_eq!(request.method, "POST");
        assert_eq!(request.header("authorization"), Some("Bearer jwt-token-1"));
        assert!(request.header("cookie").is_none());
        assert_eq!(request.header("content-type"), Some("application/json"));
        assert_eq!(
            request.header("user-agent"),
            Some("OmniMusic-DeezerTest/1.0")
        );
    }
    assert_eq!(pipe[0].json_body()["operationName"], json!("Tuner"));
    assert_eq!(pipe[0].json_body()["variables"], json!({}));
    assert!(pipe[0].json_body()["query"]
        .as_str()
        .expect("query")
        .starts_with("query Tuner { me { id flowTuner"));
    assert_eq!(
        pipe[1].json_body()["operationName"],
        json!("FlowTunerHeader")
    );
    assert_eq!(
        pipe[1].json_body()["variables"],
        json!({"flowConfigId": "initial"})
    );
    assert!(pipe[1].json_body()["query"]
        .as_str()
        .expect("query")
        .contains("flowConfig(flowConfigId: $flowConfigId)"));
    assert_eq!(
        pipe[2].json_body()["variables"],
        json!({"flowConfigId": "future_27"})
    );
}

#[tokio::test]
async fn flow_tuners_renews_once_after_pipe_unauthorized() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let session = test_session();
    let gw = endpoints_for(&base);
    let graphql = graphql_endpoints_for(&base);

    state.push_flow(200, radio_response("initial"));
    state.push_auth(200, json!({"jwt": "jwt-token-1"}));
    state.push_auth(200, json!({"jwt": "jwt-token-2"}));
    state.push_pipe(401, json!({}));
    state.push_pipe(200, fixture_json("graphql_tuner.json"));
    state.push_pipe(200, flow_header_response("initial", "Initial Mix"));
    state.push_pipe(200, flow_header_response("future_27", "Future Mix"));

    let tuners = deezer_flow_tuners_with_endpoints(&network, &session, &gw, &graphql)
        .await
        .expect("tuners after renew");
    assert_eq!(tuners.len(), 2);
    assert_eq!(tuners[1].id, "future_27");

    let captured = state.captured();
    let auth: Vec<_> = captured
        .iter()
        .filter(|request| request.path == "/login/arl")
        .collect();
    assert_eq!(auth.len(), 2);
    let pipe: Vec<_> = captured
        .iter()
        .filter(|request| request.path == "/api")
        .collect();
    assert_eq!(pipe.len(), 4);
    let auth_headers: Vec<_> = pipe
        .iter()
        .map(|request| request.header("authorization").unwrap_or(""))
        .collect();
    assert_eq!(
        auth_headers,
        vec![
            "Bearer jwt-token-1",
            "Bearer jwt-token-2",
            "Bearer jwt-token-2",
            "Bearer jwt-token-2"
        ]
    );
}

#[tokio::test]
async fn flow_tuners_skips_mismatched_header_and_reports_empty_pipe_errors() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let session = test_session();
    let gw = endpoints_for(&base);
    let graphql = graphql_endpoints_for(&base);

    state.push_flow(200, radio_response(""));
    state.push_auth(200, json!({"jwt": "jwt-token-1"}));
    state.push_pipe(200, fixture_json("graphql_tuner.json"));
    state.push_pipe(200, flow_header_response("other-id", "Wrong"));

    let tuners = deezer_flow_tuners_with_endpoints(&network, &session, &gw, &graphql)
        .await
        .expect("mismatched header skipped");
    assert!(tuners.is_empty());
    let pipe_calls = state
        .captured()
        .into_iter()
        .filter(|request| request.path == "/api")
        .count();
    assert_eq!(pipe_calls, 2);

    // With no reported tuner and a failing discovery query, the pipe error is surfaced.
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let gw = endpoints_for(&base);
    let graphql = graphql_endpoints_for(&base);
    state.push_flow(200, radio_response("bad tuner!"));
    state.push_auth(200, json!({"jwt": "jwt-token-1"}));
    state.push_pipe(200, json!({"errors": [{"message": "failed"}]}));
    let err = deezer_flow_tuners_with_endpoints(&network, &session, &gw, &graphql)
        .await
        .expect_err("pipe error surfaced");
    assert!(err.contains("GraphQL"), "unexpected error: {err}");
}

#[tokio::test]
async fn flow_tuners_require_valid_graphql_session() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let gw = endpoints_for(&base);
    let graphql = graphql_endpoints_for(&base);
    let mut session = test_session();
    session.sid.clear();

    let err = deezer_flow_tuners_with_endpoints(&network, &session, &gw, &graphql)
        .await
        .expect_err("missing sid must fail");
    assert!(err.contains("сессии ARL"), "unexpected error: {err}");
    assert!(state.captured().is_empty());
}

#[tokio::test]
async fn flow_tracks_with_tuner_sends_validated_lowercase_tuner() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let session = test_session();
    let gw = endpoints_for(&base);

    state.push_flow(200, radio_response("initial"));
    state.push_flow(200, radio_response("initial"));

    let tracks =
        flow_tracks_with_tuner_and_endpoints(&network, &session, Some("FUTURE_27"), 10, &gw)
            .await
            .expect("tuned flow");
    assert_eq!(tracks.len(), 1);
    assert_eq!(tracks[0].title, "Flow Track");
    assert_eq!(
        tracks[0].source_hints.get("deezer").map(String::as_str),
        Some("3135556")
    );
    let first = state.last_request();
    assert_eq!(first.method, "POST");
    assert_eq!(
        first.json_body(),
        json!({"user_id": "1000001", "tuner": "future_27"})
    );

    let plain = flow_tracks_with_tuner_and_endpoints(&network, &session, None, 10, &gw)
        .await
        .expect("plain flow");
    assert_eq!(plain.len(), 1);
    assert_eq!(
        state.last_request().json_body(),
        json!({"user_id": "1000001"})
    );

    let captured_before = state.captured().len();
    for bad in ["bad tuner!", "mixed/slash", &"a".repeat(129), ""] {
        let err = flow_tracks_with_tuner_and_endpoints(&network, &session, Some(bad), 10, &gw)
            .await
            .expect_err("invalid tuner must fail");
        assert!(err.contains("тюнера"), "unexpected error: {err}");
    }
    assert_eq!(state.captured().len(), captured_before);

    let empty = flow_tracks_with_tuner_and_endpoints(&network, &session, Some("FUTURE_27"), 0, &gw)
        .await
        .expect("zero limit");
    assert!(empty.is_empty());
    assert_eq!(state.captured().len(), captured_before);
}
