use std::env;
use std::error::Error;
use std::path::Path;

use omnimusic_sync_server::{build_app, init_db};
use tokio::net::TcpListener;

const DEFAULT_DB_PATH: &str = "omnimusic-sync.sqlite3";
const DEFAULT_BIND_ADDR: &str = "127.0.0.1:8787";

#[tokio::main]
async fn main() {
    if let Err(err) = run().await {
        eprintln!("fatal: {err}");
        std::process::exit(1);
    }
}

async fn run() -> Result<(), Box<dyn Error>> {
    let db_path = env::var("OMNIMUSIC_SYNC_DB").unwrap_or_else(|_| DEFAULT_DB_PATH.to_owned());
    let bind_addr =
        env::var("OMNIMUSIC_SYNC_BIND").unwrap_or_else(|_| DEFAULT_BIND_ADDR.to_owned());

    if let Some(parent) = Path::new(&db_path).parent() {
        if !parent.as_os_str().is_empty() {
            std::fs::create_dir_all(parent)?;
        }
    }

    let conn = init_db(&db_path)?;
    let app = build_app(conn);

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
