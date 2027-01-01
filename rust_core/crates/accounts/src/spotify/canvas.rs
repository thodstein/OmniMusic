//! Minimal protobuf wire codec for Spotify Canvas (`canvaz-cache/v0/canvases`).
//!
//! Ported from `reference/Spotui/spotify/src/main/kotlin/com/metrolist/spotify/SpotifyCanvas.kt`:
//!
//! ```text
//! EntityCanvazRequest { repeated Entity { string entity_uri = 1 } = 1 }
//! EntityCanvazResponse { repeated Canvaz { string url = 2; string entity_uri = 5 } = 1 }
//! ```

const WIRE_VARINT: u32 = 0;
const WIRE_FIXED64: u32 = 1;
const WIRE_LEN_DELIMITED: u32 = 2;
const WIRE_FIXED32: u32 = 5;

fn write_varint(out: &mut Vec<u8>, mut value: u64) {
    loop {
        let bits = (value & 0x7F) as u8;
        value >>= 7;
        if value != 0 {
            out.push(bits | 0x80);
        } else {
            out.push(bits);
            break;
        }
    }
}

fn write_len_delimited(out: &mut Vec<u8>, field: u32, payload: &[u8]) {
    write_varint(out, ((field as u64) << 3) | WIRE_LEN_DELIMITED as u64);
    write_varint(out, payload.len() as u64);
    out.extend_from_slice(payload);
}

/// Encodes `EntityCanvazRequest` with a single `Entity { entity_uri }`.
pub fn encode_canvas_request(entity_uri: &str) -> Vec<u8> {
    let uri_bytes = entity_uri.as_bytes();
    let mut entity = Vec::with_capacity(uri_bytes.len() + 4);
    write_len_delimited(&mut entity, 1, uri_bytes);

    let mut request = Vec::with_capacity(entity.len() + 4);
    write_len_delimited(&mut request, 1, &entity);
    request
}

struct Reader<'a> {
    data: &'a [u8],
    pos: usize,
}

impl<'a> Reader<'a> {
    fn new(data: &'a [u8]) -> Self {
        Self { data, pos: 0 }
    }

    fn has_more(&self) -> bool {
        self.pos < self.data.len()
    }

    fn read_varint(&mut self) -> Option<u64> {
        let mut result: u64 = 0;
        let mut shift: u32 = 0;
        while self.pos < self.data.len() {
            let byte = *self.data.get(self.pos)?;
            self.pos += 1;
            result |= u64::from(byte & 0x7F).checked_shl(shift)?;
            if byte & 0x80 == 0 {
                return Some(result);
            }
            shift += 7;
            if shift >= 64 {
                return None;
            }
        }
        None
    }

    fn read_tag(&mut self) -> Option<(u32, u32)> {
        let tag = self.read_varint()?;
        let field = u32::try_from(tag >> 3).ok()?;
        let wire = (tag & 0x07) as u32;
        Some((field, wire))
    }

    fn read_bytes(&mut self) -> Option<&'a [u8]> {
        let len = usize::try_from(self.read_varint()?).ok()?;
        let end = self.pos.checked_add(len)?;
        let slice = self.data.get(self.pos..end)?;
        self.pos = end;
        Some(slice)
    }

    fn skip(&mut self, wire: u32) -> Option<()> {
        match wire {
            WIRE_VARINT => {
                self.read_varint()?;
                Some(())
            }
            WIRE_FIXED64 => {
                self.pos = self.pos.checked_add(8)?;
                (self.pos <= self.data.len()).then_some(())
            }
            WIRE_LEN_DELIMITED => {
                let len = usize::try_from(self.read_varint()?).ok()?;
                self.pos = self.pos.checked_add(len)?;
                (self.pos <= self.data.len()).then_some(())
            }
            WIRE_FIXED32 => {
                self.pos = self.pos.checked_add(4)?;
                (self.pos <= self.data.len()).then_some(())
            }
            _ => None,
        }
    }
}

fn read_canvaz_url(canvaz: &[u8]) -> Option<String> {
    let mut reader = Reader::new(canvaz);
    while reader.has_more() {
        let (field, wire) = reader.read_tag()?;
        if field == 2 && wire == WIRE_LEN_DELIMITED {
            let bytes = reader.read_bytes()?;
            let url = String::from_utf8_lossy(bytes).trim().to_string();
            if !url.is_empty() {
                return Some(url);
            }
        } else {
            reader.skip(wire)?;
        }
    }
    None
}

/// Walks `EntityCanvazResponse` and returns the first non-empty `Canvaz.url` (field 2).
pub fn decode_first_canvas_url(data: &[u8]) -> Option<String> {
    let mut reader = Reader::new(data);
    while reader.has_more() {
        let (field, wire) = reader.read_tag()?;
        if field == 1 && wire == WIRE_LEN_DELIMITED {
            let canvaz = reader.read_bytes()?;
            if let Some(url) = read_canvaz_url(canvaz) {
                return Some(url);
            }
        } else {
            reader.skip(wire)?;
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn request_bytes_match_protobuf_wire_fixture() {
        let uri = "spotify:track:ct1";
        assert_eq!(uri.len(), 17);
        let mut expected = vec![0x0A, 0x13, 0x0A, 0x11];
        expected.extend_from_slice(uri.as_bytes());
        assert_eq!(encode_canvas_request(uri), expected);
        // Deterministic roundtrip of the encoder's own length prefixes.
        assert_eq!(expected.len(), 21);
    }

    #[test]
    fn decodes_hand_built_canvaz_response_fixture() {
        let url = "https://canvas.example/c1.mp4";
        assert_eq!(url.len(), 29);
        let mut canvaz = vec![0x12, 0x1D];
        canvaz.extend_from_slice(url.as_bytes());
        canvaz.extend_from_slice(&[0x2A, 0x11]); // field 5 (entity_uri), wire 2
        canvaz.extend_from_slice(b"spotify:track:ct1");
        assert_eq!(canvaz.len(), 50);
        let mut response = vec![0x0A, 0x32];
        response.extend_from_slice(&canvaz);

        assert_eq!(decode_first_canvas_url(&response).as_deref(), Some(url));
    }

    #[test]
    fn skips_unknown_fields_and_returns_none_when_empty_or_truncated() {
        // Response with an unknown varint field before the canvas and a canvas without a URL
        // followed by a canvas that has one.
        let mut response = Vec::new();
        write_varint(&mut response, (9 << 3) | WIRE_VARINT as u64);
        write_varint(&mut response, 150);
        // Canvas #1: only field 5 (entity_uri), no url.
        let mut skipped_canvaz = Vec::new();
        write_len_delimited(&mut skipped_canvaz, 5, b"spotify:track:none");
        write_len_delimited(&mut response, 1, &skipped_canvaz);
        // Canvas #2: unknown fixed32 field + url.
        let mut canvaz = Vec::new();
        write_varint(&mut canvaz, (7 << 3) | WIRE_FIXED32 as u64);
        canvaz.extend_from_slice(&[1, 2, 3, 4]);
        write_len_delimited(&mut canvaz, 2, b"https://canvas.example/second.mp4");
        write_len_delimited(&mut response, 1, &canvaz);

        assert_eq!(
            decode_first_canvas_url(&response).as_deref(),
            Some("https://canvas.example/second.mp4")
        );
        assert_eq!(decode_first_canvas_url(&[]), None);
        assert_eq!(decode_first_canvas_url(&[0x0A, 0x7F, 0x01]), None);
        assert_eq!(decode_first_canvas_url(&response[..5]), None);
        // Unknown wire type (3 = start group) must not panic.
        assert_eq!(decode_first_canvas_url(&[(1 << 3) | 3]), None);
    }
}
