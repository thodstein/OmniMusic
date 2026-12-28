//! Node parsing for VLESS Reality, VMess, Trojan, Shadowsocks, Hysteria2 and sing-box JSON outbounds.
//! Raw share links are secret material and are never persisted by this crate.

use std::collections::HashMap;

use base64::engine::general_purpose::{STANDARD, STANDARD_NO_PAD, URL_SAFE_NO_PAD};
use base64::Engine;
use core_models::VpnNodeSummary;
use percent_encoding::percent_decode_str;
use plugin_traits::VpnError;
use serde_json::{json, Map, Value};
use sha2::{Digest, Sha256};
use url::Url;

const ALLOWED_TYPES: &[&str] = &[
    "vless",
    "vmess",
    "trojan",
    "shadowsocks",
    "hysteria2",
    "wireguard",
    "http",
    "socks",
];

#[derive(Debug, Clone)]
pub struct VpnNode {
    pub id: String,
    pub label: String,
    pub protocol: String,
    pub host: String,
    pub port: u16,
    /// sing-box outbound object without a stable tag (engine sets `tag: "proxy"`).
    pub outbound: Value,
    pub latency_ms: Option<u32>,
}

impl VpnNode {
    pub fn summary(&self) -> VpnNodeSummary {
        VpnNodeSummary {
            id: self.id.clone(),
            label: self.label.clone(),
            protocol: self.protocol.clone(),
            host: self.host.clone(),
            port: self.port,
            latency_ms: self.latency_ms,
        }
    }
}

/// Parses a subscription payload: sing-box JSON, a JSON array of outbounds, or one share link per line.
pub fn parse_nodes(input: &str) -> Result<Vec<VpnNode>, VpnError> {
    let trimmed = input.trim().trim_start_matches('\u{feff}');
    if trimmed.is_empty() {
        return Err(VpnError::InvalidConfig("empty node list".into()));
    }

    if trimmed.starts_with('[') {
        let value: Value = serde_json::from_str(trimmed)
            .map_err(|e| VpnError::InvalidConfig(format!("invalid JSON node list: {e}")))?;
        return parse_outbound_array(&value);
    }
    if trimmed.starts_with('{') {
        let value: Value = serde_json::from_str(trimmed)
            .map_err(|e| VpnError::InvalidConfig(format!("invalid JSON node: {e}")))?;
        if let Some(outbounds) = value.get("outbounds").and_then(Value::as_array) {
            return parse_outbound_array(&Value::Array(outbounds.clone()));
        }
        return Ok(vec![node_from_outbound(&value)?]);
    }

    let mut nodes = Vec::new();
    let mut errors = Vec::new();
    for (idx, line) in trimmed.lines().enumerate() {
        let line = line.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let parsed = if line.starts_with('{') {
            serde_json::from_str::<Value>(line)
                .map_err(|e| VpnError::InvalidConfig(format!("invalid JSON: {e}")))
                .and_then(|v| node_from_outbound(&v))
        } else {
            parse_share_uri(line)
        };
        match parsed {
            Ok(node) => nodes.push(node),
            Err(err) => errors.push(format!("line {}: {err}", idx + 1)),
        }
    }
    if nodes.is_empty() {
        return Err(VpnError::InvalidConfig(format!(
            "no supported VPN nodes found ({})",
            errors.join("; ")
        )));
    }
    dedup_nodes(&mut nodes);
    Ok(nodes)
}

fn parse_outbound_array(value: &Value) -> Result<Vec<VpnNode>, VpnError> {
    let arr = value
        .as_array()
        .ok_or_else(|| VpnError::InvalidConfig("expected a JSON array of outbounds".into()))?;
    let mut nodes = Vec::new();
    for item in arr {
        let kind = item.get("type").and_then(Value::as_str).unwrap_or_default();
        if !ALLOWED_TYPES.contains(&kind) {
            continue;
        }
        nodes.push(node_from_outbound(item)?);
    }
    if nodes.is_empty() {
        return Err(VpnError::InvalidConfig(
            "no supported proxy outbounds in JSON".into(),
        ));
    }
    dedup_nodes(&mut nodes);
    Ok(nodes)
}

fn dedup_nodes(nodes: &mut Vec<VpnNode>) {
    let mut seen = std::collections::HashSet::new();
    nodes.retain(|n| seen.insert(n.id.clone()));
}

/// Validates and converts a sing-box outbound JSON object into a node.
pub fn node_from_outbound(value: &Value) -> Result<VpnNode, VpnError> {
    let obj = value
        .as_object()
        .ok_or_else(|| VpnError::InvalidConfig("outbound must be a JSON object".into()))?;
    let kind = obj
        .get("type")
        .and_then(Value::as_str)
        .ok_or_else(|| VpnError::InvalidConfig("outbound.type is required".into()))?;
    if !ALLOWED_TYPES.contains(&kind) {
        return Err(VpnError::InvalidConfig(format!(
            "unsupported outbound type: {kind}"
        )));
    }
    let host = obj
        .get("server")
        .and_then(Value::as_str)
        .filter(|s| !s.trim().is_empty())
        .ok_or_else(|| VpnError::InvalidConfig(format!("{kind} outbound needs server")))?
        .to_string();
    let port_u64 = obj
        .get("server_port")
        .and_then(Value::as_u64)
        .ok_or_else(|| VpnError::InvalidConfig(format!("{kind} outbound needs server_port")))?;
    let port = u16::try_from(port_u64)
        .ok()
        .filter(|p| *p > 0)
        .ok_or_else(|| VpnError::InvalidConfig(format!("invalid server_port {port_u64}")))?;

    // Required per-protocol credential fields (fail early with an actionable message).
    match kind {
        "vless" | "vmess" => {
            require_str(obj, "uuid", kind)?;
        }
        "trojan" | "shadowsocks" | "hysteria2" => {
            require_str(obj, "password", kind)?;
        }
        "http" | "socks" => {}
        "wireguard" if obj.get("peers").is_none() && obj.get("peer_public_key").is_none() => {
            return Err(VpnError::InvalidConfig(
                "wireguard outbound needs peers[] or peer_public_key".into(),
            ));
        }
        "wireguard" => {}
        _ => {}
    }
    let label = obj
        .get("tag")
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .map(ToOwned::to_owned)
        .unwrap_or_else(|| format!("{host}:{port}"));
    let mut outbound = value.clone();
    if let Some(map) = outbound.as_object_mut() {
        map.remove("tag");
    }
    let id = node_id(&outbound);
    Ok(VpnNode {
        id,
        label,
        protocol: kind.to_string(),
        host,
        port,
        outbound,
        latency_ms: None,
    })
}

fn require_str<'a>(
    obj: &'a Map<String, Value>,
    key: &str,
    kind: &str,
) -> Result<&'a str, VpnError> {
    obj.get(key)
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| VpnError::InvalidConfig(format!("{kind} outbound needs {key}")))
}

fn node_id(outbound: &Value) -> String {
    let text = serde_json::to_string(outbound).unwrap_or_default();
    let digest = Sha256::digest(text.as_bytes());
    hex::encode(digest)[..16].to_string()
}

fn parse_share_uri(line: &str) -> Result<VpnNode, VpnError> {
    let scheme = line
        .split("://")
        .next()
        .unwrap_or_default()
        .to_ascii_lowercase();
    match scheme.as_str() {
        "vless" => parse_vless(line),
        "vmess" => parse_vmess(line),
        "trojan" => parse_trojan(line),
        "ss" => parse_shadowsocks(line),
        "hysteria2" | "hy2" => parse_hysteria2(line),
        "wireguard" | "wg" => Err(VpnError::InvalidConfig(
            "WireGuard is accepted via sing-box JSON outbound/endpoint, not via URI".into(),
        )),
        other => Err(VpnError::InvalidConfig(format!(
            "unsupported URI scheme: {other}"
        ))),
    }
}

fn params_of(url: &Url) -> HashMap<String, String> {
    url.query_pairs().into_owned().collect()
}

fn decoded_fragment(url: &Url) -> Option<String> {
    url.fragment().and_then(|raw| {
        let decoded = percent_decode_str(raw).decode_utf8_lossy().to_string();
        (!decoded.trim().is_empty()).then(|| decoded.trim().to_string())
    })
}

fn decode_b64(input: &str) -> Result<Vec<u8>, VpnError> {
    let cleaned: String = input.chars().filter(|c| !c.is_whitespace()).collect();
    let trimmed = cleaned.trim_end_matches('=');
    URL_SAFE_NO_PAD
        .decode(trimmed)
        .or_else(|_| STANDARD_NO_PAD.decode(trimmed))
        .or_else(|_| STANDARD.decode(&cleaned))
        .map_err(|e| VpnError::InvalidConfig(format!("invalid base64 node payload: {e}")))
}

fn decode_component(input: &str) -> String {
    percent_decode_str(input).decode_utf8_lossy().to_string()
}

fn tls_object(sni: Option<&str>, fingerprint: Option<&str>) -> Value {
    let mut tls = json!({"enabled": true});
    if let Some(sni) = sni.filter(|s| !s.is_empty()) {
        tls["server_name"] = Value::String(sni.to_string());
    }
    if let Some(fp) = fingerprint.filter(|s| !s.is_empty()) {
        tls["utls"] = json!({"enabled": true, "fingerprint": fp});
    }
    tls
}

fn attach_transport(
    outbound: &mut Map<String, Value>,
    transport: &str,
    params: &HashMap<String, String>,
) -> Result<(), VpnError> {
    match transport {
        "" | "tcp" | "raw" => {}
        "ws" | "websocket" => {
            let mut ws = Map::new();
            ws.insert("type".into(), Value::String("ws".into()));
            let path = params
                .get("path")
                .cloned()
                .unwrap_or_else(|| "/".to_string());
            ws.insert("path".into(), Value::String(path));
            if let Some(host) = params.get("host").filter(|s| !s.is_empty()) {
                ws.insert("headers".into(), json!({"Host": host}));
            }
            outbound.insert("transport".into(), Value::Object(ws));
        }
        "grpc" => {
            let service = params
                .get("serviceName")
                .or_else(|| params.get("service_name"))
                .cloned()
                .unwrap_or_default();
            outbound.insert(
                "transport".into(),
                json!({"type": "grpc", "service_name": service}),
            );
        }
        "http" | "h2" => {
            let mut http = Map::new();
            http.insert("type".into(), Value::String("http".into()));
            if let Some(path) = params.get("path").filter(|s| !s.is_empty()) {
                http.insert("path".into(), Value::String(path.clone()));
            }
            if let Some(host) = params.get("host").filter(|s| !s.is_empty()) {
                http.insert("host".into(), json!([host]));
            }
            outbound.insert("transport".into(), Value::Object(http));
        }
        other => {
            return Err(VpnError::InvalidConfig(format!(
                "unsupported transport type: {other}"
            )));
        }
    }
    Ok(())
}

fn parse_vless(uri: &str) -> Result<VpnNode, VpnError> {
    let url = Url::parse(uri).map_err(|e| VpnError::InvalidConfig(format!("vless URI: {e}")))?;
    let uuid = decode_component(url.username());
    if uuid.is_empty() {
        return Err(VpnError::InvalidConfig("vless URI needs uuid".into()));
    }
    let host = url
        .host_str()
        .ok_or_else(|| VpnError::InvalidConfig("vless URI needs host".into()))?
        .trim_matches(['[', ']'])
        .to_string();
    let port = url.port().unwrap_or(443);
    let params = params_of(&url);
    let label = decoded_fragment(&url).unwrap_or_else(|| format!("{host}:{port}"));

    let mut out = Map::new();
    out.insert("type".into(), json!("vless"));
    out.insert("server".into(), json!(host));
    out.insert("server_port".into(), json!(port));
    out.insert("uuid".into(), json!(uuid));
    if let Some(flow) = params.get("flow").filter(|s| !s.is_empty()) {
        out.insert("flow".into(), json!(flow));
    }
    let security = params.get("security").map(String::as_str).unwrap_or("none");
    let sni = params.get("sni").or_else(|| params.get("peer")).cloned();
    let fp = params.get("fp").cloned();
    match security {
        "reality" => {
            let pbk = params
                .get("pbk")
                .filter(|s| !s.is_empty())
                .ok_or_else(|| VpnError::InvalidConfig("vless reality URI needs pbk".into()))?;
            let mut tls = tls_object(
                sni.as_deref().or(Some(host.as_str())),
                Some(fp.as_deref().unwrap_or("chrome")),
            );
            tls["reality"] = json!({
                "enabled": true,
                "public_key": pbk,
                "short_id": params.get("sid").cloned().unwrap_or_default()
            });
            out.insert("tls".into(), tls);
        }
        "tls" => {
            out.insert(
                "tls".into(),
                tls_object(sni.as_deref().or(Some(host.as_str())), fp.as_deref()),
            );
        }
        "none" | "" => {}
        other => {
            return Err(VpnError::InvalidConfig(format!(
                "unsupported vless security: {other}"
            )));
        }
    }
    let transport = params.get("type").map(String::as_str).unwrap_or("tcp");
    attach_transport(&mut out, transport, &params)?;

    let outbound = Value::Object(out);
    Ok(VpnNode {
        id: node_id(&outbound),
        label,
        protocol: "vless".into(),
        host: outbound["server"].as_str().unwrap_or_default().to_string(),
        port,
        outbound,
        latency_ms: None,
    })
}

fn parse_trojan(uri: &str) -> Result<VpnNode, VpnError> {
    let url = Url::parse(uri).map_err(|e| VpnError::InvalidConfig(format!("trojan URI: {e}")))?;
    let password = match url.password() {
        Some(p) if !p.is_empty() => decode_component(p),
        _ => decode_component(url.username()),
    };
    if password.is_empty() {
        return Err(VpnError::InvalidConfig("trojan URI needs password".into()));
    }
    let host = url
        .host_str()
        .ok_or_else(|| VpnError::InvalidConfig("trojan URI needs host".into()))?
        .trim_matches(['[', ']'])
        .to_string();
    let port = url.port().unwrap_or(443);
    let params = params_of(&url);
    let label = decoded_fragment(&url).unwrap_or_else(|| format!("{host}:{port}"));

    let mut out = Map::new();
    out.insert("type".into(), json!("trojan"));
    out.insert("server".into(), json!(host));
    out.insert("server_port".into(), json!(port));
    out.insert("password".into(), json!(password));
    let sni = params.get("sni").or_else(|| params.get("peer")).cloned();
    out.insert(
        "tls".into(),
        tls_object(
            sni.as_deref().or(Some(host.as_str())),
            params.get("fp").map(String::as_str),
        ),
    );
    attach_transport(
        &mut out,
        params.get("type").map(String::as_str).unwrap_or("tcp"),
        &params,
    )?;
    let outbound = Value::Object(out);
    Ok(VpnNode {
        id: node_id(&outbound),
        label,
        protocol: "trojan".into(),
        host,
        port,
        outbound,
        latency_ms: None,
    })
}

fn parse_hysteria2(uri: &str) -> Result<VpnNode, VpnError> {
    let url =
        Url::parse(uri).map_err(|e| VpnError::InvalidConfig(format!("hysteria2 URI: {e}")))?;
    let password = match url.password() {
        Some(p) if !p.is_empty() => decode_component(p),
        _ => decode_component(url.username()),
    };
    if password.is_empty() {
        return Err(VpnError::InvalidConfig(
            "hysteria2 URI needs password".into(),
        ));
    }
    let host = url
        .host_str()
        .ok_or_else(|| VpnError::InvalidConfig("hysteria2 URI needs host".into()))?
        .trim_matches(['[', ']'])
        .to_string();
    let port = url.port().unwrap_or(443);
    let params = params_of(&url);
    let label = decoded_fragment(&url).unwrap_or_else(|| format!("{host}:{port}"));

    let mut tls = tls_object(
        params
            .get("sni")
            .map(String::as_str)
            .or(Some(host.as_str())),
        None,
    );
    if matches!(
        params.get("insecure").map(String::as_str),
        Some("1") | Some("true")
    ) {
        tls["insecure"] = json!(true);
    }
    let mut out = Map::new();
    out.insert("type".into(), json!("hysteria2"));
    out.insert("server".into(), json!(host));
    out.insert("server_port".into(), json!(port));
    out.insert("password".into(), json!(password));
    out.insert("tls".into(), tls);
    if let Some(obfs) = params.get("obfs").filter(|s| !s.is_empty()) {
        out.insert(
            "obfs".into(),
            json!({"type": obfs, "password": params.get("obfs-password").cloned().unwrap_or_default()}),
        );
    }
    let outbound = Value::Object(out);
    Ok(VpnNode {
        id: node_id(&outbound),
        label,
        protocol: "hysteria2".into(),
        host,
        port,
        outbound,
        latency_ms: None,
    })
}

fn parse_shadowsocks(uri: &str) -> Result<VpnNode, VpnError> {
    let without_scheme = uri
        .strip_prefix("ss://")
        .or_else(|| uri.strip_prefix("SS://"))
        .ok_or_else(|| VpnError::InvalidConfig("not an ss:// URI".into()))?;
    let (before_fragment, label) = match without_scheme.split_once('#') {
        Some((left, frag)) => (left, Some(decode_component(frag))),
        None => (without_scheme, None),
    };

    let (method, password, host, port) =
        if let Some((userinfo, hostport)) = before_fragment.rsplit_once('@') {
            let decoded_userinfo = decode_component(userinfo);
            let creds = if decoded_userinfo.contains(':') {
                decoded_userinfo
            } else {
                String::from_utf8(decode_b64(userinfo)?)
                    .map_err(|_| VpnError::InvalidConfig("ss userinfo is not UTF-8".into()))?
            };
            let (method, password) = creds.split_once(':').ok_or_else(|| {
                VpnError::InvalidConfig("ss userinfo must be method:password".into())
            })?;
            let (host, port) = split_host_port(hostport)?;
            (method.to_string(), password.to_string(), host, port)
        } else {
            let decoded = String::from_utf8(decode_b64(before_fragment.trim_end_matches('/'))?)
                .map_err(|_| VpnError::InvalidConfig("legacy ss payload is not UTF-8".into()))?;
            let (creds, hostport) = decoded
                .rsplit_once('@')
                .ok_or_else(|| VpnError::InvalidConfig("legacy ss payload needs @".into()))?;
            let (method, password) = creds.split_once(':').ok_or_else(|| {
                VpnError::InvalidConfig("ss payload needs method:password".into())
            })?;
            let (host, port) = split_host_port(hostport)?;
            (method.to_string(), password.to_string(), host, port)
        };
    if method.is_empty() || password.is_empty() {
        return Err(VpnError::InvalidConfig(
            "shadowsocks method/password must not be empty".into(),
        ));
    }
    let outbound = json!({
        "type": "shadowsocks",
        "server": host,
        "server_port": port,
        "method": method,
        "password": password
    });
    let label = label.unwrap_or_else(|| format!("{host}:{port}"));
    Ok(VpnNode {
        id: node_id(&outbound),
        label,
        protocol: "shadowsocks".into(),
        host,
        port,
        outbound,
        latency_ms: None,
    })
}

fn parse_vmess(uri: &str) -> Result<VpnNode, VpnError> {
    let payload = uri
        .strip_prefix("vmess://")
        .or_else(|| uri.strip_prefix("VMESS://"))
        .ok_or_else(|| VpnError::InvalidConfig("not a vmess:// URI".into()))?;
    let decoded = String::from_utf8(decode_b64(payload.split('#').next().unwrap_or(payload))?)
        .map_err(|_| VpnError::InvalidConfig("vmess payload is not UTF-8".into()))?;
    let value: Value = serde_json::from_str(&decoded)
        .map_err(|e| VpnError::InvalidConfig(format!("vmess JSON: {e}")))?;
    let host = value
        .get("add")
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| VpnError::InvalidConfig("vmess.add is required".into()))?
        .to_string();
    let port = json_u16(value.get("port"))
        .ok_or_else(|| VpnError::InvalidConfig("vmess.port is invalid".into()))?;
    let uuid = value
        .get("id")
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| VpnError::InvalidConfig("vmess.id is required".into()))?
        .to_string();
    let mut out = Map::new();
    out.insert("type".into(), json!("vmess"));
    out.insert("server".into(), json!(host));
    out.insert("server_port".into(), json!(port));
    out.insert("uuid".into(), json!(uuid));
    out.insert(
        "security".into(),
        json!(value.get("scy").and_then(Value::as_str).unwrap_or("auto")),
    );
    out.insert(
        "alter_id".into(),
        json!(value.get("aid").and_then(Value::as_u64).unwrap_or(0)),
    );
    let sni = value
        .get("sni")
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty());
    if value.get("tls").and_then(Value::as_str) == Some("tls") {
        out.insert(
            "tls".into(),
            tls_object(sni.or(Some(host.as_str())), Some("chrome")),
        );
    }
    let mut params = HashMap::new();
    if let Some(v) = value.get("host").and_then(Value::as_str) {
        params.insert("host".into(), v.to_string());
    }
    if let Some(v) = value.get("path").and_then(Value::as_str) {
        params.insert("path".into(), v.to_string());
    }
    if let Some(v) = value.get("path").and_then(Value::as_str) {
        params.insert("serviceName".into(), v.to_string());
    }
    let net = value.get("net").and_then(Value::as_str).unwrap_or("tcp");
    attach_transport(&mut out, net, &params)?;

    let label = value
        .get("ps")
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .map(ToOwned::to_owned)
        .unwrap_or_else(|| format!("{host}:{port}"));
    let outbound = Value::Object(out);
    Ok(VpnNode {
        id: node_id(&outbound),
        label,
        protocol: "vmess".into(),
        host,
        port,
        outbound,
        latency_ms: None,
    })
}

fn json_u16(value: Option<&Value>) -> Option<u16> {
    match value? {
        Value::Number(n) => n.as_u64().and_then(|v| u16::try_from(v).ok()),
        Value::String(s) => s.trim().parse::<u16>().ok(),
        _ => None,
    }
}

fn split_host_port(input: &str) -> Result<(String, u16), VpnError> {
    let trimmed = input.trim().trim_end_matches('/');
    let (host, port_raw) = if let Some(rest) = trimmed.strip_prefix('[') {
        let (h, tail) = rest
            .split_once(']')
            .ok_or_else(|| VpnError::InvalidConfig("malformed IPv6 host".into()))?;
        let p = tail
            .strip_prefix(':')
            .ok_or_else(|| VpnError::InvalidConfig("missing port after IPv6 host".into()))?;
        (h.to_string(), p)
    } else {
        let (h, p) = trimmed
            .rsplit_once(':')
            .ok_or_else(|| VpnError::InvalidConfig("missing host:port".into()))?;
        (h.to_string(), p)
    };
    let port = port_raw
        .split('/')
        .next()
        .unwrap_or_default()
        .parse::<u16>()
        .ok()
        .filter(|p| *p > 0)
        .ok_or_else(|| VpnError::InvalidConfig("invalid port".into()))?;
    if host.is_empty() {
        return Err(VpnError::InvalidConfig("empty host".into()));
    }
    Ok((host, port))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_vless_reality_link() {
        let uri = "vless://11111111-2222-3333-4444-555555555555@vpn.example.org:443?encryption=none&security=reality&sni=www.example.org&fp=chrome&pbk=PUBLIC_KEY_BASE64URL&sid=abcd&flow=xtls-rprx-vision&type=tcp#%D0%A3%D0%B7%D0%B5%D0%BB%20%D0%9C%D0%BE%D1%81%D0%BA%D0%B2%D0%B0";
        let node = parse_nodes(uri).unwrap().remove(0);
        assert_eq!(node.protocol, "vless");
        assert_eq!(node.label, "Узел Москва");
        assert_eq!(node.port, 443);
        assert_eq!(node.outbound["flow"], "xtls-rprx-vision");
        assert_eq!(node.outbound["tls"]["reality"]["enabled"], true);
        assert_eq!(
            node.outbound["tls"]["reality"]["public_key"],
            "PUBLIC_KEY_BASE64URL"
        );
        assert_eq!(node.outbound["tls"]["utls"]["fingerprint"], "chrome");
        assert!(node.outbound.get("tag").is_none());
    }

    #[test]
    fn parses_trojan_with_websocket_transport() {
        let uri = "trojan://secret%21pass@trojan.example.org:8443?security=tls&sni=edge.example.org&type=ws&path=%2Fws&host=cdn.example.org#Trojan%20WS";
        let node = parse_nodes(uri).unwrap().remove(0);
        assert_eq!(node.protocol, "trojan");
        assert_eq!(node.outbound["password"], "secret!pass");
        assert_eq!(node.outbound["tls"]["server_name"], "edge.example.org");
        assert_eq!(node.outbound["transport"]["type"], "ws");
        assert_eq!(node.outbound["transport"]["path"], "/ws");
        assert_eq!(
            node.outbound["transport"]["headers"]["Host"],
            "cdn.example.org"
        );
    }

    #[test]
    fn parses_shadowsocks_sip002_and_legacy() {
        let userinfo = STANDARD_NO_PAD.encode("aes-256-gcm:pa:ss");
        let uri = format!("ss://{userinfo}@ss.example.org:8388#SS%20Node");
        let node = parse_nodes(&uri).unwrap().remove(0);
        assert_eq!(node.outbound["method"], "aes-256-gcm");
        assert_eq!(node.outbound["password"], "pa:ss");
        assert_eq!(node.port, 8388);

        let legacy = STANDARD.encode("chacha20-ietf-poly1305:pw@legacy.example.org:443");
        let node = parse_nodes(&format!("ss://{legacy}#legacy"))
            .unwrap()
            .remove(0);
        assert_eq!(node.outbound["server"], "legacy.example.org");
        assert_eq!(node.outbound["server_port"], 443);
    }

    #[test]
    fn parses_hysteria2_and_vmess() {
        let hy = "hy2://pass123@hy.example.org:443?sni=hy.example.org&insecure=1&obfs=salamander&obfs-password=xyz#HY2";
        let node = parse_nodes(hy).unwrap().remove(0);
        assert_eq!(node.outbound["type"], "hysteria2");
        assert_eq!(node.outbound["tls"]["insecure"], true);
        assert_eq!(node.outbound["obfs"]["type"], "salamander");

        let vmess_json = json!({
            "v": "2", "ps": "VMess Node", "add": "vm.example.org", "port": "443",
            "id": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee", "aid": "0", "scy": "auto",
            "net": "ws", "type": "none", "host": "cdn.example.org", "path": "/v", "tls": "tls"
        });
        let uri = format!("vmess://{}", STANDARD_NO_PAD.encode(vmess_json.to_string()));
        let node = parse_nodes(&uri).unwrap().remove(0);
        assert_eq!(node.protocol, "vmess");
        assert_eq!(node.label, "VMess Node");
        assert_eq!(node.outbound["tls"]["enabled"], true);
        assert_eq!(node.outbound["transport"]["path"], "/v");
    }

    #[test]
    fn parses_singbox_json_and_skips_direct_outbounds() {
        let payload = r#"{
            "outbounds": [
                {"type":"direct","tag":"direct"},
                {"type":"vless","tag":"node-a","server":"a.example.org","server_port":443,"uuid":"11111111-1111-1111-1111-111111111111"},
                {"type":"trojan","tag":"node-b","server":"b.example.org","server_port":443,"password":"pw"},
                {"type":"selector","tag":"select","outbounds":["node-a","node-b"]}
            ]
        }"#;
        let nodes = parse_nodes(payload).unwrap();
        assert_eq!(nodes.len(), 2);
        assert_eq!(nodes[0].label, "node-a");
        assert_eq!(nodes[1].protocol, "trojan");
    }

    #[test]
    fn rejects_garbage_and_missing_credentials() {
        assert!(parse_nodes("not a node").is_err());
        assert!(parse_nodes("").is_err());
        assert!(parse_nodes(r#"{"type":"vless","server":"x","server_port":443}"#).is_err());
        assert!(parse_nodes("vless://uuid@host:99999").is_err());
        assert!(parse_nodes("wg://key@host:51820").is_err());
        assert!(parse_nodes("vless://uuid@host:443?security=reality").is_err());
    }

    #[test]
    fn multiple_lines_are_deduplicated() {
        let uri = "trojan://pw@b.example.org:443#B";
        let nodes = parse_nodes(&format!("{uri}\n{uri}\n# comment\n")).unwrap();
        assert_eq!(nodes.len(), 1);
    }
}
