//! DLNA/UPnP AVTransport renderer control over SOAP.

use std::time::Duration;

use reqwest::Client;
use serde::{Deserialize, Serialize};

use crate::description::{fetch_device_description, DeviceDescription, UpnpService};
use crate::error::CastError;
use crate::soap::{
    build_soap_envelope, extract_soap_value, format_rel_time, parse_upnp_error,
    AVTRANSPORT_SERVICE_TYPE,
};

/// Timeout applied to each SOAP control request.
pub const SOAP_TIMEOUT: Duration = Duration::from_secs(10);
const SOAP_CONTENT_TYPE: &str = "text/xml; charset=\"utf-8\"";
const INSTANCE_ID: &str = "0";
const AVTRANSPORT_SERVICE_TYPE_PREFIX: &str = "service:AVTransport:";

/// Result of `GetTransportInfo` (enriched with `GetMediaInfo` when needed).
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct TransportInfo {
    /// `CurrentTransportState`, for example `PLAYING`, `PAUSED_PLAYBACK`, `STOPPED`.
    pub state: String,
    /// `CurrentTransportStatus`, for example `OK` or `ERROR_OCCURRED`.
    pub status: String,
    /// Media or track duration formatted as `HH:MM:SS`, when reported by the renderer.
    #[serde(default)]
    pub media_duration: Option<String>,
    /// URI of the media currently loaded on the renderer, when reported.
    #[serde(default)]
    pub current_uri: Option<String>,
}

/// Controls a UPnP AVTransport renderer.
#[derive(Debug, Clone)]
pub struct DlnaRenderer {
    /// Device description the renderer was built from.
    pub device: DeviceDescription,
    /// AVTransport service type used in the `SOAPACTION` header.
    pub service_type: String,
    /// Absolute AVTransport control URL.
    pub control_url: String,
    /// HTTP client used for SOAP calls.
    pub client: Client,
}

impl DlnaRenderer {
    /// Builds a renderer from a device description, selecting the AVTransport service
    /// (preferring revision 1, then any `service:AVTransport:*`).
    pub fn new(device: DeviceDescription, client: Client) -> Result<Self, CastError> {
        let selected =
            select_av_transport(&device.services).ok_or(CastError::MissingAvTransport)?;
        let control_url = selected
            .control_url
            .clone()
            .ok_or(CastError::MissingAvTransport)?;
        let service_type = selected.service_type.clone();
        Ok(Self {
            device,
            service_type,
            control_url,
            client,
        })
    }

    /// Builds a renderer with an explicit AVTransport service type and control URL.
    pub fn with_av_transport(
        device: DeviceDescription,
        service_type: impl Into<String>,
        control_url: impl Into<String>,
        client: Client,
    ) -> Self {
        Self {
            device,
            service_type: service_type.into(),
            control_url: control_url.into(),
            client,
        }
    }

    /// Fetches the device description at `location_url` and connects to its AVTransport service.
    pub async fn connect(location_url: &str, client: Client) -> Result<Self, CastError> {
        let device = fetch_device_description(&client, location_url).await?;
        Self::new(device, client)
    }

    /// Loads a media URI into the renderer (`SetAVTransportURI`) with optional DIDL-Lite metadata.
    pub async fn set_av_transport_uri(
        &self,
        uri: &str,
        metadata_xml: Option<&str>,
    ) -> Result<(), CastError> {
        let metadata = metadata_xml.unwrap_or("");
        self.invoke(
            "SetAVTransportURI",
            &[
                ("InstanceID", INSTANCE_ID),
                ("CurrentURI", uri),
                ("CurrentURIMetaData", metadata),
            ],
        )
        .await
        .map(|_| ())
    }

    /// Starts playback with the given transport speed (DLNA players use `1`).
    pub async fn play(&self, speed: &str) -> Result<(), CastError> {
        self.invoke("Play", &[("InstanceID", INSTANCE_ID), ("Speed", speed)])
            .await
            .map(|_| ())
    }

    /// Starts playback at normal speed (`1`).
    pub async fn play_normal(&self) -> Result<(), CastError> {
        self.play("1").await
    }

    /// Pauses playback.
    pub async fn pause(&self) -> Result<(), CastError> {
        self.invoke("Pause", &[("InstanceID", INSTANCE_ID)])
            .await
            .map(|_| ())
    }

    /// Stops playback.
    pub async fn stop(&self) -> Result<(), CastError> {
        self.invoke("Stop", &[("InstanceID", INSTANCE_ID)])
            .await
            .map(|_| ())
    }

    /// Seeks to an absolute position measured from the start of the media (`REL_TIME`).
    pub async fn seek_abs_time(&self, seconds: u64) -> Result<(), CastError> {
        let target = format_rel_time(seconds);
        self.invoke(
            "Seek",
            &[
                ("InstanceID", INSTANCE_ID),
                ("Unit", "REL_TIME"),
                ("Target", &target),
            ],
        )
        .await
        .map(|_| ())
    }

    /// Queries transport state, status, duration and current URI.
    ///
    /// `GetTransportInfo` provides state and status. When the renderer does not include
    /// duration or URI in that response, `GetMediaInfo` is queried as a best-effort
    /// enrichment; only `GetTransportInfo` failures fail the call.
    pub async fn get_transport_info(&self) -> Result<TransportInfo, CastError> {
        let body = self
            .invoke("GetTransportInfo", &[("InstanceID", INSTANCE_ID)])
            .await?;
        let mut info = TransportInfo {
            state: extract_soap_value(&body, "CurrentTransportState").unwrap_or_default(),
            status: extract_soap_value(&body, "CurrentTransportStatus").unwrap_or_default(),
            media_duration: extract_soap_value(&body, "CurrentMediaDuration")
                .or_else(|| extract_soap_value(&body, "CurrentTrackDuration")),
            current_uri: extract_soap_value(&body, "AVTransportURI")
                .or_else(|| extract_soap_value(&body, "CurrentURI")),
        };
        if info.current_uri.is_none() || info.media_duration.is_none() {
            if let Ok(media) = self
                .invoke("GetMediaInfo", &[("InstanceID", INSTANCE_ID)])
                .await
            {
                if info.current_uri.is_none() {
                    info.current_uri = extract_soap_value(&media, "CurrentURI");
                }
                if info.media_duration.is_none() {
                    info.media_duration = extract_soap_value(&media, "MediaDuration")
                        .or_else(|| extract_soap_value(&media, "CurrentTrackDuration"));
                }
            }
        }
        Ok(info)
    }

    /// Reads the master volume (`0..=100`).
    pub async fn get_volume(&self) -> Result<u8, CastError> {
        let body = self
            .invoke(
                "GetVolume",
                &[("InstanceID", INSTANCE_ID), ("Channel", "Master")],
            )
            .await?;
        let raw = extract_soap_value(&body, "CurrentVolume").ok_or_else(|| {
            CastError::Xml("missing CurrentVolume in GetVolume response".to_string())
        })?;
        raw.parse::<u8>()
            .map_err(|_| CastError::Xml(format!("invalid CurrentVolume value: {raw}")))
    }

    /// Sets the master volume (`0..=100`).
    pub async fn set_volume(&self, volume: u8) -> Result<(), CastError> {
        if volume > 100 {
            return Err(CastError::InvalidVolume(volume));
        }
        let value = volume.to_string();
        self.invoke(
            "SetVolume",
            &[
                ("InstanceID", INSTANCE_ID),
                ("Channel", "Master"),
                ("DesiredVolume", &value),
            ],
        )
        .await
        .map(|_| ())
    }

    /// Performs a SOAP action call and returns the raw success body.
    async fn invoke(&self, action: &str, args: &[(&str, &str)]) -> Result<String, CastError> {
        let envelope = build_soap_envelope(&self.service_type, action, args);
        let soap_action = format!("\"{}#{}\"", self.service_type, action);
        let response = self
            .client
            .post(&self.control_url)
            .header(reqwest::header::CONTENT_TYPE, SOAP_CONTENT_TYPE)
            .header("SOAPACTION", soap_action)
            .timeout(SOAP_TIMEOUT)
            .body(envelope)
            .send()
            .await
            .map_err(|e| CastError::Http(format!("{action} to {}: {e}", self.control_url)))?;
        let status = response.status();
        let body = response
            .text()
            .await
            .map_err(|e| CastError::Http(format!("{action} response body: {e}")))?;
        if let Some(error) = parse_upnp_error(&body) {
            return Err(error);
        }
        if !status.is_success() {
            return Err(CastError::SoapStatus {
                action: action.to_string(),
                status: status.as_u16(),
            });
        }
        Ok(body)
    }
}

fn select_av_transport(services: &[UpnpService]) -> Option<&UpnpService> {
    let controllable = |service: &&UpnpService| service.control_url.is_some();
    services
        .iter()
        .filter(controllable)
        .find(|service| {
            service
                .service_type
                .eq_ignore_ascii_case(AVTRANSPORT_SERVICE_TYPE)
        })
        .or_else(|| {
            services.iter().filter(controllable).find(|service| {
                service
                    .service_type
                    .contains(AVTRANSPORT_SERVICE_TYPE_PREFIX)
            })
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn selects_preferred_av_transport_service() {
        let services = vec![
            UpnpService {
                service_type: "urn:schemas-upnp-org:service:AVTransport:2".to_string(),
                service_id: None,
                control_url: Some("http://10.0.0.2/avt2".to_string()),
                event_sub_url: None,
                scpd_url: None,
            },
            UpnpService {
                service_type: "urn:schemas-upnp-org:service:AVTransport:1".to_string(),
                service_id: None,
                control_url: Some("http://10.0.0.2/avt1".to_string()),
                event_sub_url: None,
                scpd_url: None,
            },
        ];
        let chosen = select_av_transport(&services).expect("service selected");
        assert_eq!(chosen.control_url.as_deref(), Some("http://10.0.0.2/avt1"));
    }

    #[test]
    fn falls_back_to_any_av_transport_revision() {
        let services = vec![UpnpService {
            service_type: "urn:schemas-upnp-org:service:AVTransport:2".to_string(),
            service_id: None,
            control_url: Some("http://10.0.0.2/avt2".to_string()),
            event_sub_url: None,
            scpd_url: None,
        }];
        let chosen = select_av_transport(&services).expect("service selected");
        assert_eq!(
            chosen.service_type,
            "urn:schemas-upnp-org:service:AVTransport:2"
        );
    }

    #[test]
    fn ignores_av_transport_without_control_url() {
        let services = vec![UpnpService {
            service_type: "urn:schemas-upnp-org:service:AVTransport:1".to_string(),
            service_id: None,
            control_url: None,
            event_sub_url: None,
            scpd_url: None,
        }];
        assert!(select_av_transport(&services).is_none());
    }
}
