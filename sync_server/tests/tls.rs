use std::net::SocketAddr;
use std::sync::Arc;
use std::time::Duration;

use axum::body::Body;
use axum::http::{Method, Request, StatusCode};
use axum::Router;
use axum_server::tls_rustls::RustlsConfig;
use axum_server::Handle;
use rustls::pki_types::{CertificateDer, ServerName};
use rustls::RootCertStore;
use tempfile::TempDir;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;
use tokio::task::JoinHandle;
use tokio_rustls::TlsConnector;
use tower::ServiceExt;

use omnimusic_sync_server::tls::{
    generate_self_signed, load_pem_config, load_pem_config_from_material, spki_sha256_hex,
    SelfSignedMaterial,
};
use omnimusic_sync_server::{build_app, build_app_with_config_and_tls, init_db, RateLimitConfig};

fn client_config(cert_der: &[u8]) -> rustls::ClientConfig {
    let mut roots = RootCertStore::empty();
    roots
        .add(CertificateDer::from(cert_der.to_vec()))
        .expect("trust test certificate");
    #[allow(deprecated)]
    let provider = rustls::crypto::ring::default_provider();
    rustls::ClientConfig::builder_with_provider(Arc::new(provider))
        .with_safe_default_protocol_versions()
        .expect("protocol versions")
        .with_root_certificates(roots)
        .with_no_client_auth()
}

struct RunningServer {
    addr: SocketAddr,
    handle: Handle<SocketAddr>,
    join: JoinHandle<()>,
    _tempdir: TempDir,
}

impl RunningServer {
    async fn stop(self) {
        self.handle.graceful_shutdown(Some(Duration::from_secs(1)));
        let _ = tokio::time::timeout(Duration::from_secs(2), self.join).await;
    }
}

async fn spawn_tls_server(config: RustlsConfig, hsts: bool) -> RunningServer {
    let tempdir = tempfile::tempdir().expect("tempdir");
    let db_path = tempdir.path().join("tls-test.sqlite3");
    let conn = init_db(&db_path).expect("init db");
    let app: Router = build_app_with_config_and_tls(conn, RateLimitConfig::default(), hsts);
    spawn_router_tls(config, app, tempdir).await
}

async fn spawn_router_tls(config: RustlsConfig, app: Router, tempdir: TempDir) -> RunningServer {
    let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("bind");
    let addr = listener.local_addr().expect("local addr");
    let handle: Handle<SocketAddr> = Handle::new();
    let server = axum_server::from_tcp_rustls(listener, config)
        .expect("tls server")
        .handle(handle.clone());
    let join = tokio::spawn(async move {
        let _ = server
            .serve(app.into_make_service_with_connect_info::<SocketAddr>())
            .await;
    });
    // Give the accept loop a moment to start.
    tokio::time::sleep(Duration::from_millis(50)).await;
    RunningServer {
        addr,
        handle,
        join,
        _tempdir: tempdir,
    }
}

async fn https_get(
    addr: SocketAddr,
    server_name: &str,
    config: rustls::ClientConfig,
    path: &str,
) -> Result<String, String> {
    let tcp = tokio::time::timeout(Duration::from_secs(3), TcpStream::connect(addr))
        .await
        .map_err(|_| "connect timed out".to_string())?
        .map_err(|err| format!("connect failed: {err}"))?;
    let connector = TlsConnector::from(Arc::new(config));
    let name = ServerName::try_from(server_name.to_string())
        .map_err(|err| format!("invalid server name: {err}"))?;
    let mut stream = tokio::time::timeout(Duration::from_secs(3), connector.connect(name, tcp))
        .await
        .map_err(|_| "tls handshake timed out".to_string())?
        .map_err(|err| format!("tls handshake failed: {err}"))?;
    let request =
        format!("GET {path} HTTP/1.1\r\nHost: {server_name}\r\nConnection: close\r\n\r\n");
    stream
        .write_all(request.as_bytes())
        .await
        .map_err(|err| format!("write failed: {err}"))?;
    let mut response = Vec::new();
    tokio::time::timeout(Duration::from_secs(3), stream.read_to_end(&mut response))
        .await
        .map_err(|_| "read timed out".to_string())?
        .map_err(|err| format!("read failed: {err}"))?;
    Ok(String::from_utf8_lossy(&response).into_owned())
}

async fn material_config(material: &SelfSignedMaterial) -> RustlsConfig {
    load_pem_config_from_material(&material.cert_pem, &material.key_pem)
        .await
        .expect("rustls config from material")
}

#[tokio::test]
async fn tls_handshake_trusts_generated_cert_and_sets_hsts() {
    let material = generate_self_signed(&["localhost".into(), "127.0.0.1".into()]).unwrap();
    let config = material_config(&material).await;
    let server = spawn_tls_server(config, true).await;

    let response = https_get(
        server.addr,
        "localhost",
        client_config(&material.cert_der),
        "/health",
    )
    .await
    .expect("handshake with localhost");
    assert!(
        response.starts_with("HTTP/1.1 200"),
        "unexpected response: {response}"
    );
    let lower = response.to_ascii_lowercase();
    assert!(lower.contains("\"status\":\"ok\""), "{response}");
    assert!(
        lower.contains("strict-transport-security: max-age=31536000"),
        "{response}"
    );
    assert!(
        lower.contains("x-content-type-options: nosniff"),
        "{response}"
    );

    let ip_response = https_get(
        server.addr,
        "127.0.0.1",
        client_config(&material.cert_der),
        "/health",
    )
    .await
    .expect("handshake with IP SAN");
    assert!(ip_response.starts_with("HTTP/1.1 200"));

    server.stop().await;
}

#[tokio::test]
async fn tls_rejects_wrong_hostname() {
    let material = generate_self_signed(&["localhost".into(), "127.0.0.1".into()]).unwrap();
    let config = material_config(&material).await;
    let server = spawn_tls_server(config, true).await;

    let result = https_get(
        server.addr,
        "wrong.example",
        client_config(&material.cert_der),
        "/health",
    )
    .await;
    let error = result.expect_err("wrong hostname must be rejected");
    assert!(
        error.contains("tls handshake failed"),
        "unexpected error: {error}"
    );

    server.stop().await;
}

#[tokio::test]
async fn pem_mode_loads_files_and_serves() {
    let material = generate_self_signed(&["localhost".into(), "127.0.0.1".into()]).unwrap();
    let dir = tempfile::tempdir().unwrap();
    let cert_path = dir.path().join("cert.pem");
    let key_path = dir.path().join("key.pem");
    std::fs::write(&cert_path, &material.cert_pem).unwrap();
    std::fs::write(&key_path, &material.key_pem).unwrap();

    let config = load_pem_config(&cert_path, &key_path)
        .await
        .expect("load PEM files");
    let server = spawn_tls_server(config, true).await;

    let response = https_get(
        server.addr,
        "localhost",
        client_config(&material.cert_der),
        "/health",
    )
    .await
    .expect("handshake with PEM-loaded server");
    assert!(response.starts_with("HTTP/1.1 200"), "{response}");

    // Fingerprint computed from the on-disk PEM matches the generated material.
    let (_, pem) = x509_parser::pem::parse_x509_pem(material.cert_pem.as_bytes()).unwrap();
    assert_eq!(
        spki_sha256_hex(&pem.contents).unwrap(),
        material.spki_sha256_hex
    );

    server.stop().await;
}

#[tokio::test]
async fn pem_mode_reports_missing_files() {
    let dir = tempfile::tempdir().unwrap();
    let missing_cert = dir.path().join("absent-cert.pem");
    let missing_key = dir.path().join("absent-key.pem");
    let error = load_pem_config(&missing_cert, &missing_key)
        .await
        .expect_err("missing files must fail");
    assert!(error.contains("not found"), "{error}");
}

#[tokio::test]
async fn off_mode_is_plain_http_without_hsts() {
    let tempdir = tempfile::tempdir().unwrap();
    let conn = init_db(tempdir.path().join("plain.sqlite3")).unwrap();
    let app = build_app(conn);
    let response = app
        .oneshot(
            Request::builder()
                .method(Method::GET)
                .uri("/health")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    assert!(response
        .headers()
        .get("strict-transport-security")
        .is_none());
    assert_eq!(
        response
            .headers()
            .get("x-content-type-options")
            .and_then(|value| value.to_str().ok()),
        Some("nosniff")
    );
}
