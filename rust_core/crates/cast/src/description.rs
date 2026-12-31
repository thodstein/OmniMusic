//! UPnP device description fetching and parsing.
//!
//! Extracts identity fields and the list of services, resolving relative
//! `controlURL` / `eventSubURL` / `SCPDURL` values against the description location
//! (or the device `<URLBase>` when present).

use std::time::Duration;

use roxmltree::{Document, Node};
use serde::{Deserialize, Serialize};
use url::Url;

use crate::error::CastError;

/// Timeout applied to the device description HTTP GET.
pub const DESCRIPTION_TIMEOUT: Duration = Duration::from_secs(10);

/// One service entry of a UPnP device description.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct UpnpService {
    /// Service type URN, for example `urn:schemas-upnp-org:service:AVTransport:1`.
    pub service_type: String,
    /// Optional service identifier (`urn:upnp-org:serviceId:AVTransport`).
    #[serde(default)]
    pub service_id: Option<String>,
    /// Absolute control URL resolved against the description base URL.
    #[serde(default)]
    pub control_url: Option<String>,
    /// Absolute event subscription URL resolved against the description base URL.
    #[serde(default)]
    pub event_sub_url: Option<String>,
    /// Absolute SCPD URL resolved against the description base URL.
    #[serde(default)]
    pub scpd_url: Option<String>,
}

/// Parsed UPnP device description.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DeviceDescription {
    /// URL the description was fetched from (or the location passed to the parser).
    pub location: String,
    /// Human readable device name (`friendlyName`).
    pub friendly_name: String,
    /// Device vendor (`manufacturer`).
    pub manufacturer: String,
    /// Device model (`modelName`).
    pub model_name: String,
    /// Unique device name (`UDN`, typically `uuid:...`).
    pub udn: String,
    /// Device type URN (`deviceType`), for example `urn:schemas-upnp-org:device:MediaRenderer:1`.
    pub device_type: String,
    /// Services exposed by the root device.
    #[serde(default)]
    pub services: Vec<UpnpService>,
}

/// Fetches and parses a device description document from `location_url`.
pub async fn fetch_device_description(
    client: &reqwest::Client,
    location_url: &str,
) -> Result<DeviceDescription, CastError> {
    let location =
        Url::parse(location_url).map_err(|e| CastError::Url(format!("{location_url}: {e}")))?;
    let response = client
        .get(location)
        .timeout(DESCRIPTION_TIMEOUT)
        .send()
        .await
        .map_err(|e| CastError::Http(format!("GET {location_url}: {e}")))?;
    let status = response.status();
    if !status.is_success() {
        return Err(CastError::HttpStatus {
            status: status.as_u16(),
            target: location_url.to_string(),
        });
    }
    let final_url = response.url().to_string();
    let body = response
        .text()
        .await
        .map_err(|e| CastError::Http(format!("reading body from {location_url}: {e}")))?;
    parse_device_description(&body, &final_url)
}

/// Parses a UPnP device description XML document.
///
/// `location_url` is the URL the document was fetched from and is used as the base for
/// relative service URLs. A `<URLBase>` element, when present and valid, takes precedence.
pub fn parse_device_description(
    xml: &str,
    location_url: &str,
) -> Result<DeviceDescription, CastError> {
    let location =
        Url::parse(location_url).map_err(|e| CastError::Url(format!("{location_url}: {e}")))?;
    let document = Document::parse(xml).map_err(|e| CastError::Xml(e.to_string()))?;
    let root = document.root_element();
    let device_node = if root.tag_name().name().eq_ignore_ascii_case("device") {
        root
    } else {
        root.children()
            .find(|node| node.is_element() && node.tag_name().name().eq_ignore_ascii_case("device"))
            .ok_or_else(|| CastError::Xml("missing <device> element".to_string()))?
    };
    let base = root
        .children()
        .find(|node| node.is_element() && node.tag_name().name().eq_ignore_ascii_case("URLBase"))
        .and_then(|node| node.text())
        .map(str::trim)
        .filter(|text| !text.is_empty())
        .and_then(|text| Url::parse(text).ok())
        .unwrap_or_else(|| location.clone());

    let friendly_name = child_text(device_node, "friendlyName").unwrap_or_default();
    let manufacturer = child_text(device_node, "manufacturer").unwrap_or_default();
    let model_name = child_text(device_node, "modelName").unwrap_or_default();
    let udn = child_text(device_node, "UDN").unwrap_or_default();
    let device_type = child_text(device_node, "deviceType").unwrap_or_default();

    let mut services = Vec::new();
    if let Some(service_list) = device_node.children().find(|node| {
        node.is_element() && node.tag_name().name().eq_ignore_ascii_case("serviceList")
    }) {
        for service in service_list.children().filter(|node| {
            node.is_element() && node.tag_name().name().eq_ignore_ascii_case("service")
        }) {
            let Some(service_type) = child_text(service, "serviceType") else {
                continue;
            };
            let control_url = child_text(service, "controlURL")
                .map(|raw| resolve_url(&base, &raw))
                .transpose()?;
            let event_sub_url = child_text(service, "eventSubURL")
                .map(|raw| resolve_url(&base, &raw))
                .transpose()?;
            let scpd_url = child_text(service, "SCPDURL")
                .map(|raw| resolve_url(&base, &raw))
                .transpose()?;
            services.push(UpnpService {
                service_type,
                service_id: child_text(service, "serviceId"),
                control_url,
                event_sub_url,
                scpd_url,
            });
        }
    }

    Ok(DeviceDescription {
        location: location_url.to_string(),
        friendly_name,
        manufacturer,
        model_name,
        udn,
        device_type,
        services,
    })
}

fn child_text<'a, 'input>(parent: Node<'a, 'input>, name: &str) -> Option<String> {
    parent
        .children()
        .find(|node| node.is_element() && node.tag_name().name().eq_ignore_ascii_case(name))
        .and_then(|node| node.text())
        .map(|text| text.trim().to_string())
        .filter(|text| !text.is_empty())
}

fn resolve_url(base: &Url, raw: &str) -> Result<String, CastError> {
    base.join(raw.trim())
        .map(|url| url.to_string())
        .map_err(|e| CastError::Url(format!("cannot resolve {raw} against {base}: {e}")))
}

#[cfg(test)]
mod tests {
    use super::*;

    const LOCATION: &str = "http://192.168.1.10:49152/desc/device.xml";

    const DESCRIPTION: &str = r#"<?xml version="1.0"?>
<root xmlns="urn:schemas-upnp-org:device-1-0">
  <specVersion><major>1</major><minor>0</minor></specVersion>
  <device>
    <deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>
    <friendlyName>Living Room TV</friendlyName>
    <manufacturer>Example Corp</manufacturer>
    <modelName>Renderer 9000</modelName>
    <UDN>uuid:11111111-2222-3333-4444-555555555555</UDN>
    <serviceList>
      <service>
        <serviceType>urn:schemas-upnp-org:service:ConnectionManager:1</serviceType>
        <serviceId>urn:upnp-org:serviceId:ConnectionManager</serviceId>
        <controlURL>/ctl/ConnectionManager</controlURL>
        <eventSubURL>/evt/ConnectionManager</eventSubURL>
        <SCPDURL>/scpd/ConnectionManager.xml</SCPDURL>
      </service>
      <service>
        <serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
        <serviceId>urn:upnp-org:serviceId:AVTransport</serviceId>
        <controlURL>ctl/avtransport</controlURL>
        <eventSubURL>evt/avtransport</eventSubURL>
        <SCPDURL>scpd/avtransport.xml</SCPDURL>
      </service>
    </serviceList>
    <deviceList>
      <device>
        <deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>
        <friendlyName>Embedded Device</friendlyName>
        <UDN>uuid:embedded</UDN>
      </device>
    </deviceList>
  </device>
</root>"#;

    #[test]
    fn parses_identity_and_services() {
        let description =
            parse_device_description(DESCRIPTION, LOCATION).expect("description must parse");
        assert_eq!(description.location, LOCATION);
        assert_eq!(description.friendly_name, "Living Room TV");
        assert_eq!(description.manufacturer, "Example Corp");
        assert_eq!(description.model_name, "Renderer 9000");
        assert_eq!(description.udn, "uuid:11111111-2222-3333-4444-555555555555");
        assert_eq!(
            description.device_type,
            "urn:schemas-upnp-org:device:MediaRenderer:1"
        );
        assert_eq!(description.services.len(), 2);
        let connection_manager = &description.services[0];
        assert_eq!(
            connection_manager.service_type,
            "urn:schemas-upnp-org:service:ConnectionManager:1"
        );
        assert_eq!(
            connection_manager.control_url.as_deref(),
            Some("http://192.168.1.10:49152/ctl/ConnectionManager")
        );
        assert_eq!(
            connection_manager.event_sub_url.as_deref(),
            Some("http://192.168.1.10:49152/evt/ConnectionManager")
        );
        assert_eq!(
            connection_manager.scpd_url.as_deref(),
            Some("http://192.168.1.10:49152/scpd/ConnectionManager.xml")
        );
    }

    #[test]
    fn resolves_relative_control_urls() {
        let description =
            parse_device_description(DESCRIPTION, LOCATION).expect("description must parse");
        let av_transport = &description.services[1];
        assert_eq!(
            av_transport.service_type,
            "urn:schemas-upnp-org:service:AVTransport:1"
        );
        assert_eq!(
            av_transport.service_id.as_deref(),
            Some("urn:upnp-org:serviceId:AVTransport")
        );
        assert_eq!(
            av_transport.control_url.as_deref(),
            Some("http://192.168.1.10:49152/desc/ctl/avtransport")
        );
        assert_eq!(
            av_transport.event_sub_url.as_deref(),
            Some("http://192.168.1.10:49152/desc/evt/avtransport")
        );
        assert_eq!(
            av_transport.scpd_url.as_deref(),
            Some("http://192.168.1.10:49152/desc/scpd/avtransport.xml")
        );
    }

    #[test]
    fn url_base_takes_precedence() {
        let xml = r#"<root xmlns="urn:schemas-upnp-org:device-1-0">
  <URLBase>http://192.168.1.50:8080/base/</URLBase>
  <device>
    <friendlyName>Base Device</friendlyName>
    <UDN>uuid:base</UDN>
    <serviceList>
      <service>
        <serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
        <controlURL>/absolute/control</controlURL>
      </service>
      <service>
        <serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType>
        <controlURL>relative/control</controlURL>
      </service>
    </serviceList>
  </device>
</root>"#;
        let description =
            parse_device_description(xml, LOCATION).expect("description with URLBase must parse");
        assert_eq!(
            description.services[0].control_url.as_deref(),
            Some("http://192.168.1.50:8080/absolute/control")
        );
        assert_eq!(
            description.services[1].control_url.as_deref(),
            Some("http://192.168.1.50:8080/base/relative/control")
        );
        assert!(description.services[0].event_sub_url.is_none());
        assert!(description.services[0].scpd_url.is_none());
    }

    #[test]
    fn rejects_invalid_documents() {
        assert!(matches!(
            parse_device_description("<root><device>", LOCATION),
            Err(CastError::Xml(_))
        ));
        assert!(matches!(
            parse_device_description("<root></root>", LOCATION),
            Err(CastError::Xml(_))
        ));
        assert!(matches!(
            parse_device_description(DESCRIPTION, "not a url"),
            Err(CastError::Url(_))
        ));
    }
}
