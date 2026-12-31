//! Discord IPC wire protocol: framed JSON messages over a local byte stream.
//!
//! Every frame is `u32` little-endian opcode + `u32` little-endian payload length + JSON payload.

use std::fmt;
use std::io;

use serde_json::Value;
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};

/// Client -> Discord handshake (`{"v":1,"client_id":"..."}`).
pub const OP_HANDSHAKE: u32 = 0;
/// Generic JSON frame: `SET_ACTIVITY` commands, `DISPATCH` events and command responses.
pub const OP_FRAME: u32 = 1;
/// Discord asks the client to close the connection.
pub const OP_CLOSE: u32 = 2;
/// Keep-alive ping; the client answers with [`OP_PONG`] carrying the same payload.
pub const OP_PING: u32 = 3;
/// Keep-alive answer to [`OP_PING`].
pub const OP_PONG: u32 = 4;

/// Size of the `op` + `len` header in bytes.
pub const HEADER_LEN: usize = 8;

/// Hard upper bound for a single frame payload; protects against corrupt or hostile headers.
pub const MAX_FRAME_LEN: usize = 1024 * 1024;

/// A decoded Discord IPC frame.
#[derive(Debug, Clone, PartialEq)]
pub struct Frame {
    pub op: u32,
    pub payload: Value,
}

/// Errors produced by the Discord IPC protocol layer.
#[derive(Debug)]
pub enum RpcError {
    Io(io::Error),
    Json(serde_json::Error),
    Protocol(String),
}

impl fmt::Display for RpcError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            RpcError::Io(error) => write!(formatter, "discord ipc io error: {error}"),
            RpcError::Json(error) => write!(formatter, "discord ipc json error: {error}"),
            RpcError::Protocol(message) => {
                write!(formatter, "discord ipc protocol error: {message}")
            }
        }
    }
}

impl std::error::Error for RpcError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            RpcError::Io(error) => Some(error),
            RpcError::Json(error) => Some(error),
            RpcError::Protocol(_) => None,
        }
    }
}

impl From<io::Error> for RpcError {
    fn from(error: io::Error) -> Self {
        RpcError::Io(error)
    }
}

impl From<serde_json::Error> for RpcError {
    fn from(error: serde_json::Error) -> Self {
        RpcError::Json(error)
    }
}

/// Encodes a raw payload into a complete frame (`op` + `len` + bytes).
pub fn encode_frame_bytes(op: u32, payload: &[u8]) -> Vec<u8> {
    let len = u32::try_from(payload.len()).unwrap_or(u32::MAX);
    let mut out = Vec::with_capacity(HEADER_LEN + payload.len());
    out.extend_from_slice(&op.to_le_bytes());
    out.extend_from_slice(&len.to_le_bytes());
    out.extend_from_slice(payload);
    out
}

/// Encodes a JSON payload into a complete frame (`op` + `len` + JSON body).
pub fn encode_frame(op: u32, payload: &Value) -> Result<Vec<u8>, RpcError> {
    let body = serde_json::to_vec(payload)?;
    Ok(encode_frame_bytes(op, &body))
}

/// Decodes one complete frame from `bytes`; the buffer must hold exactly one frame.
pub fn decode_frame(bytes: &[u8]) -> Result<Frame, RpcError> {
    if bytes.len() < HEADER_LEN {
        return Err(RpcError::Protocol(format!(
            "frame shorter than {HEADER_LEN} bytes: {}",
            bytes.len()
        )));
    }
    let op = u32::from_le_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]);
    let len = u32::from_le_bytes([bytes[4], bytes[5], bytes[6], bytes[7]]) as usize;
    if len > MAX_FRAME_LEN {
        return Err(RpcError::Protocol(format!(
            "frame payload too large: {len} bytes"
        )));
    }
    let total = HEADER_LEN + len;
    if bytes.len() != total {
        return Err(RpcError::Protocol(format!(
            "frame length mismatch: header declares {len} payload bytes but buffer holds {}",
            bytes.len().saturating_sub(HEADER_LEN)
        )));
    }
    let payload = if len == 0 {
        Value::Null
    } else {
        serde_json::from_slice(&bytes[HEADER_LEN..total])?
    };
    Ok(Frame { op, payload })
}

/// Reads exactly one frame from an async stream.
pub async fn read_frame<R: AsyncRead + Unpin>(reader: &mut R) -> Result<Frame, RpcError> {
    let mut header = [0u8; HEADER_LEN];
    reader.read_exact(&mut header).await?;
    let op = u32::from_le_bytes([header[0], header[1], header[2], header[3]]);
    let len = u32::from_le_bytes([header[4], header[5], header[6], header[7]]) as usize;
    if len > MAX_FRAME_LEN {
        return Err(RpcError::Protocol(format!(
            "frame payload too large: {len} bytes"
        )));
    }
    let mut body = vec![0u8; len];
    if len > 0 {
        reader.read_exact(&mut body).await?;
    }
    let payload = if body.is_empty() {
        Value::Null
    } else {
        serde_json::from_slice(&body)?
    };
    Ok(Frame { op, payload })
}

/// Serializes and writes one complete frame, then flushes the stream.
pub async fn write_frame<W: AsyncWrite + Unpin>(
    writer: &mut W,
    frame: &Frame,
) -> Result<(), RpcError> {
    let bytes = encode_frame(frame.op, &frame.payload)?;
    writer.write_all(&bytes).await?;
    writer.flush().await?;
    Ok(())
}

/// Removes one complete frame from `buffer`, leaving any trailing bytes in place.
///
/// Returns `Ok(None)` when more bytes are needed. Used by the worker so a cancelled stream read
/// never loses framing state.
pub(crate) fn take_buffered_frame(buffer: &mut Vec<u8>) -> Result<Option<Frame>, RpcError> {
    if buffer.len() < HEADER_LEN {
        return Ok(None);
    }
    let op = u32::from_le_bytes([buffer[0], buffer[1], buffer[2], buffer[3]]);
    let len = u32::from_le_bytes([buffer[4], buffer[5], buffer[6], buffer[7]]) as usize;
    if len > MAX_FRAME_LEN {
        return Err(RpcError::Protocol(format!(
            "frame payload too large: {len} bytes"
        )));
    }
    let total = HEADER_LEN + len;
    if buffer.len() < total {
        return Ok(None);
    }
    let payload = if len == 0 {
        Value::Null
    } else {
        serde_json::from_slice(&buffer[HEADER_LEN..total])?
    };
    buffer.drain(..total);
    Ok(Some(Frame { op, payload }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use tokio::io::AsyncWriteExt;

    #[test]
    fn frame_roundtrip_preserves_opcode_and_payload() {
        let payload = json!({
            "cmd": "SET_ACTIVITY",
            "args": {"pid": 42, "activity": null},
            "nonce": "1"
        });
        let bytes = encode_frame(OP_FRAME, &payload).expect("encode frame");
        assert_eq!(
            bytes.len(),
            HEADER_LEN + serde_json::to_vec(&payload).expect("json").len()
        );
        assert_eq!(&bytes[..4], &OP_FRAME.to_le_bytes());
        let decoded = decode_frame(&bytes).expect("decode frame");
        assert_eq!(
            decoded,
            Frame {
                op: OP_FRAME,
                payload
            }
        );
    }

    #[test]
    fn encode_uses_little_endian_header() {
        let bytes = encode_frame_bytes(OP_HANDSHAKE, br#"{"v":1}"#);
        assert_eq!(&bytes[0..4], &[0, 0, 0, 0]);
        assert_eq!(&bytes[4..8], &[7, 0, 0, 0]);
        assert_eq!(&bytes[8..], br#"{"v":1}"#);
    }

    #[test]
    fn empty_payload_decodes_as_null() {
        let bytes = encode_frame_bytes(OP_PING, b"");
        let frame = decode_frame(&bytes).expect("decode empty frame");
        assert_eq!(
            frame,
            Frame {
                op: OP_PING,
                payload: Value::Null
            }
        );
    }

    #[test]
    fn decode_rejects_truncated_and_oversized_frames() {
        assert!(matches!(
            decode_frame(&[0, 1, 2]),
            Err(RpcError::Protocol(_))
        ));

        let mut bytes = encode_frame_bytes(OP_FRAME, b"{}");
        bytes.pop();
        assert!(matches!(decode_frame(&bytes), Err(RpcError::Protocol(_))));

        let mut header = Vec::new();
        header.extend_from_slice(&OP_FRAME.to_le_bytes());
        header.extend_from_slice(
            &(u32::try_from(MAX_FRAME_LEN).unwrap_or(u32::MAX) + 1).to_le_bytes(),
        );
        assert!(matches!(decode_frame(&header), Err(RpcError::Protocol(_))));

        let invalid_json = encode_frame_bytes(OP_FRAME, b"not-json");
        assert!(matches!(
            decode_frame(&invalid_json),
            Err(RpcError::Json(_))
        ));
    }

    #[test]
    fn buffered_parser_handles_partial_and_multiple_frames() {
        let first = encode_frame(OP_FRAME, &json!({"a": 1})).expect("encode first");
        let second = encode_frame(OP_PING, &json!("ping")).expect("encode second");
        let mut combined = first.clone();
        combined.extend_from_slice(&second);

        let mut buffer = Vec::new();
        let split_at = first.len().saturating_sub(3);
        buffer.extend_from_slice(&combined[..split_at]);
        assert!(matches!(take_buffered_frame(&mut buffer), Ok(None)));

        buffer.extend_from_slice(&combined[split_at..]);
        assert_eq!(
            take_buffered_frame(&mut buffer).expect("first frame parses"),
            Some(Frame {
                op: OP_FRAME,
                payload: json!({"a": 1})
            })
        );
        let second_frame = take_buffered_frame(&mut buffer)
            .expect("second frame parses")
            .expect("second frame is complete");
        assert_eq!(second_frame.op, OP_PING);
        assert_eq!(second_frame.payload, json!("ping"));
        assert!(matches!(take_buffered_frame(&mut buffer), Ok(None)));
    }

    #[test]
    fn buffered_parser_reports_oversized_and_invalid_frames() {
        let mut header = Vec::new();
        header.extend_from_slice(&OP_FRAME.to_le_bytes());
        header.extend_from_slice(
            &(u32::try_from(MAX_FRAME_LEN).unwrap_or(u32::MAX) + 9).to_le_bytes(),
        );
        let mut buffer = header.clone();
        assert!(matches!(
            take_buffered_frame(&mut buffer),
            Err(RpcError::Protocol(_))
        ));

        let mut invalid = encode_frame_bytes(OP_FRAME, b"{broken");
        assert!(matches!(
            take_buffered_frame(&mut invalid),
            Err(RpcError::Json(_))
        ));
    }

    #[tokio::test]
    async fn async_read_write_roundtrip_through_duplex() {
        let (mut client, mut server) = tokio::io::duplex(256);
        let frame = Frame {
            op: OP_FRAME,
            payload: json!({"hello": "world", "n": 7}),
        };
        write_frame(&mut client, &frame).await.expect("write frame");
        let read = read_frame(&mut server).await.expect("read frame");
        assert_eq!(read, frame);

        client
            .write_all(&encode_frame_bytes(OP_FRAME, b"not-json"))
            .await
            .expect("write raw");
        let error = read_frame(&mut server).await.expect_err("invalid json");
        assert!(matches!(error, RpcError::Json(_)));

        let mut header = Vec::new();
        header.extend_from_slice(&OP_FRAME.to_le_bytes());
        header.extend_from_slice(
            &(u32::try_from(MAX_FRAME_LEN).unwrap_or(u32::MAX) + 5).to_le_bytes(),
        );
        client
            .write_all(&header)
            .await
            .expect("write oversized header");
        let error = read_frame(&mut server)
            .await
            .expect_err("oversized frame must fail");
        assert!(matches!(error, RpcError::Protocol(_)));
    }
}
