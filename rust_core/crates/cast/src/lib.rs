//! Cast/DLNA support for OmniMusic.
//!
//! This crate implements the three pieces needed to play local or remote audio on a
//! DLNA/UPnP renderer on the local network:
//!
//! 1. [`discover_devices`] finds MediaRenderer and DIAL devices over SSDP.
//! 2. [`fetch_device_description`] + [`DlnaRenderer`] control the renderer's
//!    AVTransport service over SOAP (`SetAVTransportURI`, `Play`, `Pause`, `Stop`,
//!    `Seek`, `GetTransportInfo`, `GetVolume`, `SetVolume`).
//! 3. [`LocalMediaServer`] exposes local files or proxied remote URLs on the LAN under a
//!    random bearer token path with full HTTP Range support.
//!
//! All public data types derive `serde::Serialize`/`serde::Deserialize` so they can be
//! wrapped by `core_api` (FRB) or `uniffi_bridge`.

mod description;
mod dial;
mod error;
mod renderer;
mod server;
mod soap;
mod ssdp;

pub use description::{
    fetch_device_description, parse_device_description, DeviceDescription, UpnpService,
    DESCRIPTION_TIMEOUT,
};
pub use dial::{
    dial_app_url, dial_apps_url, dial_launch, fetch_dial_apps, is_valid_dial_app_name,
    parse_dial_apps, DialApp, DIAL_APP_NAME_MAX_LEN, DIAL_TIMEOUT,
};
pub use error::CastError;
pub use renderer::{DlnaRenderer, TransportInfo, SOAP_TIMEOUT};
pub use server::{content_type_for_name, detect_lan_ip, encode_path_segment, LocalMediaServer};
pub use soap::{
    build_soap_envelope, didl_lite_title, extract_soap_value, format_rel_time, parse_upnp_error,
    xml_escape, AVTRANSPORT_SERVICE_TYPE,
};
pub use ssdp::{
    build_msearch_request, discover_devices, discover_devices_at, discover_dial_devices,
    discovery_target, is_dial_device, parse_ssdp_response, parse_ssdp_response_from, CastDevice,
    DISCOVERY_ADDR_ENV, M_SEARCH_DIAL, M_SEARCH_MEDIA_RENDERER, SSDP_MAX_SENDS,
    SSDP_MULTICAST_ADDR, SSDP_RETRANSMIT_INTERVAL,
};
