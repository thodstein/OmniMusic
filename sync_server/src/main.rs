use std::env;
use std::error::Error;
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::time::Duration;

use axum_server::tls_rustls::RustlsConfig;
use axum_server::Handle;
use omnimusic_sync_server::tls::{
    cert_pem_to_der, default_tls_dir, load_or_generate_self_signed, load_pem_config,
    load_pem_config_from_material, spki_sha256_hex, TlsMode, ENV_SELF_SIGNED, ENV_TLS_CERT,
    ENV_TLS_KEY, ENV_TLS_MODE,
};
use omnimusic_sync_server::{build_app_with_config_and_tls, init_db, RateLimitConfig};
use tokio::net::TcpListener;

const DEFAULT_DB_PATH: &str = "omnimusic-sync.sqlite3";
const DEFAULT_BIND_ADDR: &str = "127.0.0.1:8787";
const GRACEFUL_SHUTDOWN_TIMEOUT: Duration = Duration::from_secs(10);

#[derive(Debug, Default, PartialEq, Eq)]
struct CliOptions {
    tls_cert: Option<PathBuf>,
    tls_key: Option<PathBuf>,
    self_signed: Option<String>,
}

enum ResolvedTls {
    Off,
    Pem {
        cert_path: PathBuf,
        key_path: PathBuf,
    },
    SelfSigned {
        hosts: Vec<String>,
    },
}

#[tokio::main]
async fn main() {
    if let Err(err) = run().await {
        eprintln!("fatal: {err}");
        std::process::exit(1);
    }
}

fn print_usage() {
    println!(
        "omnimusic-sync-server v{}\n\n\
         Environment:\n  \
         OMNIMUSIC_SYNC_DB=<path>             SQLite database path (default {DEFAULT_DB_PATH})\n  \
         OMNIMUSIC_SYNC_BIND=<addr>           listen address (default {DEFAULT_BIND_ADDR})\n  \
         OMNIMUSIC_SYNC_TLS=off|pem|self-signed|acme\n  \
         OMNIMUSIC_SYNC_CERT=<pem>            certificate chain for pem mode\n  \
         OMNIMUSIC_SYNC_KEY=<pem>             private key for pem mode\n  \
         OMNIMUSIC_SYNC_SELF_SIGNED=<h[,ip]>  extra hostnames/IPs for self-signed mode\n  \
         OMNIMUSIC_SYNC_DATA=<dir>            data dir; self-signed files go to <dir>/tls/\n\n\
         Arguments:\n  \
         --tls-cert <path>                    PEM certificate chain (implies pem when env unset)\n  \
         --tls-key <path>                     PEM private key\n  \
         --self-signed <host[,ip]>            generate/reuse a self-signed certificate under data/tls/\n  \
         --help                               show this help",
        omnimusic_sync_server::VERSION
    );
}

fn parse_args<I>(args: I) -> Result<CliOptions, String>
where
    I: IntoIterator<Item = String>,
{
    let mut options = CliOptions::default();
    let mut iter = args.into_iter();
    while let Some(arg) = iter.next() {
        let (name, inline_value) = match arg.split_once('=') {
            Some((name, value)) if name.starts_with("--") => {
                (name.to_string(), Some(value.to_string()))
            }
            _ => (arg.clone(), None),
        };
        let mut take_value = |flag: &str| -> Result<String, String> {
            match inline_value.clone() {
                Some(value) if !value.is_empty() => Ok(value),
                Some(_) => Err(format!("{flag} requires a non-empty value")),
                None => iter
                    .next()
                    .ok_or_else(|| format!("{flag} requires a value")),
            }
        };
        match name.as_str() {
            "--tls-cert" => options.tls_cert = Some(PathBuf::from(take_value("--tls-cert")?)),
            "--tls-key" => options.tls_key = Some(PathBuf::from(take_value("--tls-key")?)),
            "--self-signed" => options.self_signed = Some(take_value("--self-signed")?),
            other => return Err(format!("unknown argument {other:?} (use --help)")),
        }
    }
    Ok(options)
}

fn non_empty_env(name: &str) -> Option<String> {
    env::var(name)
        .ok()
        .map(|value| value.trim().to_string())
        .filter(|value| !value.is_empty())
}

fn resolve_tls(options: &CliOptions) -> Result<ResolvedTls, String> {
    let env_mode = non_empty_env(ENV_TLS_MODE);
    let env_self_signed = non_empty_env(ENV_SELF_SIGNED);
    let env_cert = non_empty_env(ENV_TLS_CERT).map(PathBuf::from);
    let env_key = non_empty_env(ENV_TLS_KEY).map(PathBuf::from);

    let mode = match env_mode {
        Some(value) => TlsMode::parse(&value)?,
        None => {
            if options.self_signed.is_some() || env_self_signed.is_some() {
                TlsMode::SelfSigned
            } else if options.tls_cert.is_some()
                || options.tls_key.is_some()
                || env_cert.is_some()
                || env_key.is_some()
            {
                TlsMode::Pem
            } else {
                TlsMode::Off
            }
        }
    };

    match mode {
        TlsMode::Off => Ok(ResolvedTls::Off),
        TlsMode::Pem => {
            let cert_path = options.tls_cert.clone().or(env_cert).ok_or_else(|| {
                "TLS pem mode requires OMNIMUSIC_SYNC_CERT or --tls-cert".to_string()
            })?;
            let key_path = options.tls_key.clone().or(env_key).ok_or_else(|| {
                "TLS pem mode requires OMNIMUSIC_SYNC_KEY or --tls-key".to_string()
            })?;
            Ok(ResolvedTls::Pem {
                cert_path,
                key_path,
            })
        }
        TlsMode::SelfSigned => {
            let raw = options
                .self_signed
                .clone()
                .or(env_self_signed)
                .unwrap_or_else(|| "localhost".to_string());
            let hosts: Vec<String> = raw
                .split([',', ' ', '\t'])
                .map(str::trim)
                .filter(|value| !value.is_empty())
                .map(str::to_string)
                .collect();
            if hosts.is_empty() {
                return Err(
                    "TLS self-signed mode requires a host list (--self-signed <host[,ip]> or OMNIMUSIC_SYNC_SELF_SIGNED)"
                        .to_string(),
                );
            }
            Ok(ResolvedTls::SelfSigned { hosts })
        }
        TlsMode::Acme => Err(
            "OMNIMUSIC_SYNC_TLS=acme is not compiled into this build: automatic ACME \
             (TLS-ALPN-01/HTTP-01) issuance is not available. Use OMNIMUSIC_SYNC_TLS=pem with \
             certificates issued by certbot/acme.sh, or terminate TLS at Caddy/nginx/Traefik \
             (see docs/SYNC_SERVER_DEPLOY.md)."
                .to_string(),
        ),
    }
}

struct TlsServing {
    config: RustlsConfig,
    fingerprint_sha256: String,
}

async fn prepare_tls(tls: &ResolvedTls) -> Result<Option<TlsServing>, Box<dyn Error>> {
    match tls {
        ResolvedTls::Off => Ok(None),
        ResolvedTls::Pem {
            cert_path,
            key_path,
        } => {
            let config = load_pem_config(cert_path, key_path)
                .await
                .map_err(|err| -> Box<dyn Error> { err.into() })?;
            let cert_pem = std::fs::read_to_string(cert_path).map_err(|err| {
                format!(
                    "failed to read TLS certificate {}: {err}",
                    cert_path.display()
                )
            })?;
            let cert_der = cert_pem_to_der(&cert_pem)?;
            let fingerprint_sha256 = spki_sha256_hex(&cert_der)?;
            println!("TLS certificate: {}", cert_path.display());
            println!("TLS private key: {}", key_path.display());
            println!("TLS SHA-256 SPKI fingerprint: {fingerprint_sha256}");
            Ok(Some(TlsServing {
                config,
                fingerprint_sha256,
            }))
        }
        ResolvedTls::SelfSigned { hosts } => {
            let tls_dir = default_tls_dir();
            let (material, generated) = load_or_generate_self_signed(&tls_dir, hosts)?;
            let config = load_pem_config_from_material(&material.cert_pem, &material.key_pem)
                .await
                .map_err(|err| -> Box<dyn Error> { err.into() })?;
            let cert_path = tls_dir.join("cert.pem");
            let key_path = tls_dir.join("key.pem");
            println!(
                "TLS self-signed certificate: {} ({})",
                cert_path.display(),
                if generated { "generated" } else { "reused" }
            );
            println!("TLS private key: {}", key_path.display());
            if generated {
                println!("TLS SANs: {}", material.sans.join(", "));
            }
            println!("TLS SHA-256 SPKI fingerprint: {}", material.spki_sha256_hex);
            Ok(Some(TlsServing {
                config,
                fingerprint_sha256: material.spki_sha256_hex,
            }))
        }
    }
}

async fn run() -> Result<(), Box<dyn Error>> {
    let args: Vec<String> = env::args().skip(1).collect();
    if args.iter().any(|arg| arg == "--help" || arg == "-h") {
        print_usage();
        return Ok(());
    }
    let options = parse_args(args).map_err(|err| format!("invalid arguments: {err}"))?;

    let db_path = env::var("OMNIMUSIC_SYNC_DB").unwrap_or_else(|_| DEFAULT_DB_PATH.to_owned());
    let bind_addr =
        env::var("OMNIMUSIC_SYNC_BIND").unwrap_or_else(|_| DEFAULT_BIND_ADDR.to_owned());
    let tls = resolve_tls(&options).map_err(|err| format!("TLS configuration: {err}"))?;

    if let Some(parent) = Path::new(&db_path).parent() {
        if !parent.as_os_str().is_empty() {
            std::fs::create_dir_all(parent)?;
        }
    }

    let serving = prepare_tls(&tls).await?;
    let conn = init_db(&db_path)?;
    let app = build_app_with_config_and_tls(conn, RateLimitConfig::default(), serving.is_some());

    if let Some(serving) = serving {
        let listener = std::net::TcpListener::bind(&bind_addr)?;
        let local_addr = listener.local_addr()?;
        println!(
            "OmniMusic sync server v{} listening on https://{local_addr} (TLS pin sha256:{})",
            omnimusic_sync_server::VERSION,
            serving.fingerprint_sha256
        );
        println!("SQLite database: {db_path}");

        let handle: Handle<SocketAddr> = Handle::new();
        let shutdown_handle = handle.clone();
        tokio::spawn(async move {
            shutdown_signal().await;
            shutdown_handle.graceful_shutdown(Some(GRACEFUL_SHUTDOWN_TIMEOUT));
        });

        axum_server::from_tcp_rustls(listener, serving.config)?
            .handle(handle)
            .serve(app.into_make_service_with_connect_info::<SocketAddr>())
            .await?;
    } else {
        let listener = TcpListener::bind(&bind_addr).await?;
        let local_addr = listener.local_addr()?;
        println!(
            "OmniMusic sync server v{} listening on http://{local_addr}",
            omnimusic_sync_server::VERSION
        );
        println!("SQLite database: {db_path}");

        axum::serve(
            listener,
            app.into_make_service_with_connect_info::<std::net::SocketAddr>(),
        )
        .with_graceful_shutdown(shutdown_signal())
        .await?;
    }

    println!("OmniMusic sync server stopped");
    Ok(())
}

async fn shutdown_signal() {
    let ctrl_c = async {
        tokio::signal::ctrl_c()
            .await
            .expect("failed to install Ctrl+C handler");
    };

    #[cfg(unix)]
    let terminate = async {
        tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
            .expect("failed to install SIGTERM handler")
            .recv()
            .await;
    };

    #[cfg(not(unix))]
    let terminate = std::future::pending::<()>();

    tokio::select! {
        () = ctrl_c => {},
        () = terminate => {},
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_args_accepts_space_and_equals_forms() {
        let options = parse_args([
            "--tls-cert".to_string(),
            "cert.pem".to_string(),
            "--tls-key=key.pem".to_string(),
            "--self-signed".to_string(),
            "sync.example,10.0.0.2".to_string(),
        ])
        .unwrap();
        assert_eq!(options.tls_cert, Some(PathBuf::from("cert.pem")));
        assert_eq!(options.tls_key, Some(PathBuf::from("key.pem")));
        assert_eq!(
            options.self_signed.as_deref(),
            Some("sync.example,10.0.0.2")
        );
        assert!(parse_args(["--tls-cert".to_string()]).is_err());
        assert!(parse_args(["--unknown".to_string()]).is_err());
    }
}
