//! SOAP envelope building, UPnP error parsing and DIDL-Lite metadata helpers.

use roxmltree::{Document, Node};

use crate::error::CastError;

/// Default AVTransport service type used in `SOAPACTION` headers and SOAP action elements.
pub const AVTRANSPORT_SERVICE_TYPE: &str = "urn:schemas-upnp-org:service:AVTransport:1";

/// Escapes the five XML predefined entities so values can be embedded in element text or
/// attribute values.
pub fn xml_escape(input: &str) -> String {
    let mut out = String::with_capacity(input.len() + 16);
    for ch in input.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&apos;"),
            other => out.push(other),
        }
    }
    out
}

/// Builds a SOAP 1.1 envelope for a UPnP action call.
///
/// Argument names and values are XML-escaped; the same escaping applies to `metadata_xml`
/// passed as a value to `SetAVTransportURI`.
pub fn build_soap_envelope(service_type: &str, action: &str, args: &[(&str, &str)]) -> String {
    let mut out = String::with_capacity(512);
    out.push_str("<?xml version=\"1.0\" encoding=\"utf-8\"?>\r\n");
    out.push_str(
        "<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" \
         s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body>",
    );
    out.push_str("<u:");
    out.push_str(action);
    out.push_str(" xmlns:u=\"");
    out.push_str(&xml_escape(service_type));
    out.push_str("\">");
    for (name, value) in args {
        out.push('<');
        out.push_str(name);
        out.push('>');
        out.push_str(&xml_escape(value));
        out.push_str("</");
        out.push_str(name);
        out.push('>');
    }
    out.push_str("</u:");
    out.push_str(action);
    out.push_str("></s:Body></s:Envelope>");
    out
}

/// Builds a DIDL-Lite metadata document describing a single audio track.
///
/// The result is meant to be passed as `CurrentURIMetaData` to `SetAVTransportURI`.
pub fn didl_lite_title(title: &str, mime: &str, url: &str) -> String {
    format!(
        "<DIDL-Lite xmlns=\"urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/\" \
         xmlns:dc=\"http://purl.org/dc/elements/1.1/\" \
         xmlns:upnp=\"urn:schemas-upnp-org:metadata-1-0/upnp/\">\
         <item id=\"0\" parentID=\"-1\" restricted=\"1\">\
         <dc:title>{title}</dc:title>\
         <upnp:class>object.item.audioItem.musicTrack</upnp:class>\
         <res protocolInfo=\"http-get:*:{mime}:*\">{url}</res>\
         </item></DIDL-Lite>",
        title = xml_escape(title),
        mime = xml_escape(mime),
        url = xml_escape(url),
    )
}

/// Detects a UPnP control error (`UPnPError/errorCode/errorDescription`) in a SOAP response.
///
/// Returns `None` when the body is not valid XML or contains no `UPnPError` element.
pub fn parse_upnp_error(body: &str) -> Option<CastError> {
    let document = Document::parse(body).ok()?;
    let error_node = document.descendants().find(|node| {
        node.is_element() && node.tag_name().name().eq_ignore_ascii_case("UPnPError")
    })?;
    let code = child_value(error_node, "errorCode")
        .and_then(|value| value.parse::<i32>().ok())
        .unwrap_or(0);
    let description = child_value(error_node, "errorDescription").unwrap_or_default();
    Some(CastError::Upnp { code, description })
}

/// Extracts the trimmed text of the first element with the given local name (namespace agnostic).
pub fn extract_soap_value(body: &str, tag: &str) -> Option<String> {
    let document = Document::parse(body).ok()?;
    document
        .descendants()
        .find(|node| node.is_element() && node.tag_name().name().eq_ignore_ascii_case(tag))
        .and_then(|node| node.text())
        .map(|text| text.trim().to_string())
}

fn child_value(parent: Node<'_, '_>, name: &str) -> Option<String> {
    parent
        .children()
        .find(|node| node.is_element() && node.tag_name().name().eq_ignore_ascii_case(name))
        .and_then(|node| node.text())
        .map(|text| text.trim().to_string())
}

/// Formats seconds as UPnP `REL_TIME` (`HH:MM:SS`).
pub fn format_rel_time(seconds: u64) -> String {
    let hours = seconds / 3600;
    let minutes = (seconds % 3600) / 60;
    let secs = seconds % 60;
    format!("{hours:02}:{minutes:02}:{secs:02}")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn escapes_xml_entities() {
        assert_eq!(
            xml_escape("Rock & Roll <\"Live\"> '99'"),
            "Rock &amp; Roll &lt;&quot;Live&quot;&gt; &apos;99&apos;"
        );
    }

    #[test]
    fn builds_soap_envelope_with_escaped_values() {
        let metadata = didl_lite_title("Rock & Roll", "audio/flac", "http://10.0.0.2:1/x?y=1&z=2");
        let envelope = build_soap_envelope(
            AVTRANSPORT_SERVICE_TYPE,
            "SetAVTransportURI",
            &[
                ("InstanceID", "0"),
                ("CurrentURI", "http://10.0.0.2:1/x?y=1&z=2"),
                ("CurrentURIMetaData", &metadata),
            ],
        );
        let document = Document::parse(&envelope).expect("envelope must be well-formed XML");
        let root = document.root_element();
        assert_eq!(root.tag_name().name(), "Envelope");
        let action = document
            .descendants()
            .find(|node| node.is_element() && node.tag_name().name() == "SetAVTransportURI")
            .expect("action element");
        assert_eq!(
            action.tag_name().namespace(),
            Some(AVTRANSPORT_SERVICE_TYPE)
        );
        let uri = document
            .descendants()
            .find(|node| node.is_element() && node.tag_name().name() == "CurrentURI")
            .and_then(|node| node.text())
            .expect("CurrentURI text");
        assert_eq!(uri, "http://10.0.0.2:1/x?y=1&z=2");
        let metadata_text = document
            .descendants()
            .find(|node| node.is_element() && node.tag_name().name() == "CurrentURIMetaData")
            .and_then(|node| node.text())
            .expect("CurrentURIMetaData text");
        assert_eq!(metadata_text, metadata);
        assert!(metadata.contains("Rock &amp; Roll"));
    }

    #[test]
    fn builds_didl_lite_metadata() {
        let didl = didl_lite_title(
            "Track One",
            "audio/mpeg",
            "http://192.168.1.5:9/tok/track.mp3",
        );
        let document = Document::parse(&didl).expect("DIDL must be valid XML");
        let title = document
            .descendants()
            .find(|node| node.is_element() && node.tag_name().name() == "title")
            .and_then(|node| node.text());
        assert_eq!(title, Some("Track One"));
        let res = document
            .descendants()
            .find(|node| node.is_element() && node.tag_name().name() == "res")
            .expect("res element");
        assert_eq!(
            res.attribute("protocolInfo"),
            Some("http-get:*:audio/mpeg:*")
        );
        assert_eq!(res.text(), Some("http://192.168.1.5:9/tok/track.mp3"));
        let class = document
            .descendants()
            .find(|node| node.is_element() && node.tag_name().name() == "class")
            .and_then(|node| node.text());
        assert_eq!(class, Some("object.item.audioItem.musicTrack"));
    }

    #[test]
    fn parses_upnp_error_fault() {
        let body = r#"<?xml version="1.0"?>
<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
  <s:Body>
    <s:Fault>
      <faultcode>s:Client</faultcode>
      <faultstring>UPnPError</faultstring>
      <detail>
        <UPnPError xmlns="urn:schemas-upnp-org:control-1-0">
          <errorCode>701</errorCode>
          <errorDescription>Transition not available</errorDescription>
        </UPnPError>
      </detail>
    </s:Fault>
  </s:Body>
</s:Envelope>"#;
        match parse_upnp_error(body) {
            Some(CastError::Upnp { code, description }) => {
                assert_eq!(code, 701);
                assert_eq!(description, "Transition not available");
            }
            other => panic!("expected UPnP error, got {other:?}"),
        }
    }

    #[test]
    fn no_upnp_error_in_success_body() {
        let body = r#"<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body><u:PlayResponse xmlns:u="urn:schemas-upnp-org:service:AVTransport:1"/></s:Body></s:Envelope>"#;
        assert!(parse_upnp_error(body).is_none());
        assert!(parse_upnp_error("not xml").is_none());
    }

    #[test]
    fn extracts_soap_values() {
        let body = r#"<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body><u:GetTransportInfoResponse xmlns:u="urn:schemas-upnp-org:service:AVTransport:1"><CurrentTransportState>PLAYING</CurrentTransportState><CurrentTransportStatus>OK</CurrentTransportStatus><CurrentSpeed>1</CurrentSpeed></u:GetTransportInfoResponse></s:Body></s:Envelope>"#;
        assert_eq!(
            extract_soap_value(body, "CurrentTransportState").as_deref(),
            Some("PLAYING")
        );
        assert_eq!(
            extract_soap_value(body, "CurrentTransportStatus").as_deref(),
            Some("OK")
        );
        assert_eq!(extract_soap_value(body, "Missing"), None);
        assert_eq!(extract_soap_value("not xml", "Anything"), None);
    }

    #[test]
    fn formats_rel_time() {
        assert_eq!(format_rel_time(0), "00:00:00");
        assert_eq!(format_rel_time(125), "00:02:05");
        assert_eq!(format_rel_time(3661), "01:01:01");
        assert_eq!(format_rel_time(360_000), "100:00:00");
    }
}
