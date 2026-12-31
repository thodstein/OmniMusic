//! Platform transport abstraction for the Discord IPC endpoint.
//!
//! On Windows the endpoint is a named pipe (`\\.\pipe\discord-ipc-N`), on Unix a domain socket
//! (`$XDG_RUNTIME_DIR`/`$TMPDIR`/`/tmp` + `discord-ipc-N`). Both expose the same framed byte
//! stream, so the rest of the crate only ever talks to [`Transport`].

use std::io;
use std::path::Path;
use std::pin::Pin;
use std::task::{Context, Poll};

use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};

/// A connected Discord IPC byte stream.
pub enum Transport {
    #[cfg(windows)]
    NamedPipe(tokio::net::windows::named_pipe::NamedPipeClient),
    #[cfg(unix)]
    Unix(tokio::net::UnixStream),
}

impl Transport {
    /// Connects to the Discord IPC endpoint at `path`.
    ///
    /// The path is used as-is: callers (and tests) decide between discovered endpoints and overrides.
    pub async fn connect_path(path: &Path) -> io::Result<Self> {
        #[cfg(windows)]
        {
            let client =
                tokio::net::windows::named_pipe::ClientOptions::new().open(path.as_os_str())?;
            Ok(Transport::NamedPipe(client))
        }
        #[cfg(unix)]
        {
            let stream = tokio::net::UnixStream::connect(path).await?;
            Ok(Transport::Unix(stream))
        }
        #[cfg(not(any(windows, unix)))]
        {
            let _ = path;
            Err(io::Error::new(
                io::ErrorKind::Unsupported,
                "discord ipc transport is only implemented for Windows and Unix",
            ))
        }
    }

    #[cfg(not(any(windows, unix)))]
    fn unsupported() -> io::Error {
        io::Error::new(
            io::ErrorKind::Unsupported,
            "discord ipc transport is only implemented for Windows and Unix",
        )
    }
}

impl AsyncRead for Transport {
    fn poll_read(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        match self.get_mut() {
            #[cfg(windows)]
            Transport::NamedPipe(pipe) => Pin::new(pipe).poll_read(cx, buf),
            #[cfg(unix)]
            Transport::Unix(stream) => Pin::new(stream).poll_read(cx, buf),
            #[cfg(not(any(windows, unix)))]
            _ => Poll::Ready(Err(Self::unsupported())),
        }
    }
}

impl AsyncWrite for Transport {
    fn poll_write(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<io::Result<usize>> {
        match self.get_mut() {
            #[cfg(windows)]
            Transport::NamedPipe(pipe) => Pin::new(pipe).poll_write(cx, buf),
            #[cfg(unix)]
            Transport::Unix(stream) => Pin::new(stream).poll_write(cx, buf),
            #[cfg(not(any(windows, unix)))]
            _ => Poll::Ready(Err(Self::unsupported())),
        }
    }

    fn poll_flush(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        match self.get_mut() {
            #[cfg(windows)]
            Transport::NamedPipe(pipe) => Pin::new(pipe).poll_flush(cx),
            #[cfg(unix)]
            Transport::Unix(stream) => Pin::new(stream).poll_flush(cx),
            #[cfg(not(any(windows, unix)))]
            _ => Poll::Ready(Err(Self::unsupported())),
        }
    }

    fn poll_shutdown(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        match self.get_mut() {
            #[cfg(windows)]
            Transport::NamedPipe(pipe) => Pin::new(pipe).poll_shutdown(cx),
            #[cfg(unix)]
            Transport::Unix(stream) => Pin::new(stream).poll_shutdown(cx),
            #[cfg(not(any(windows, unix)))]
            _ => Poll::Ready(Err(Self::unsupported())),
        }
    }
}
