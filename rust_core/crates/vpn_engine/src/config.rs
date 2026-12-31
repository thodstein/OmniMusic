//! Split-routing settings and sing-box config generation/validation.
//!
//! Hard invariant: generated configs only ever contain a loopback `mixed`/`socks`/`http` inbound.
//! No TUN, redirect, tproxy or VpnService is ever configured.

use std::path::Path;

use network::{EndpointsConfig, SplitRoutingConfig};
use plugin_traits::VpnError;
use serde_json::{json, Value};

pub const LOOPBACK_HOST: &str = "127.0.0.1";
pub const EMBEDDED_ENDPOINTS: &str = include_str!("../../../../config/endpoints_override.json");

/// Settings used by the in-app proxy engine.
#[derive(Debug, Clone)]
pub struct VpnSettings {
    pub listen_host: String,
    pub default_port: u16,
    pub split: SplitRoutingConfig,
}

impl Default for VpnSettings {
    fn default() -> Self {
        Self::from_endpoints_json(EMBEDDED_ENDPOINTS)
            .expect("embedded endpoints_override.json must be valid")
    }
}

impl VpnSettings {
    pub fn from_endpoints_json(json_text: &str) -> Result<Self, VpnError> {
        let cfg = EndpointsConfig::from_json(json_text)
            .map_err(|e| VpnError::InvalidConfig(e.to_string()))?;
        Ok(Self {
            listen_host: cfg.vpn.listen_host,
            default_port: cfg.vpn.default_port,
            split: cfg.vpn.split_routing,
        })
    }

    pub fn from_endpoints_file(path: &Path) -> Result<Self, VpnError> {
        let raw = std::fs::read_to_string(path)
            .map_err(|e| VpnError::InvalidConfig(format!("{}: {e}", path.display())))?;
        Self::from_endpoints_json(&raw)
    }
}

/// Builds a sing-box JSON config for the local in-app proxy.
///
/// * `Auto`: RF suffixes -> `direct`, everything else -> `proxy` (or `direct` when no node is set).
/// * `VpnOnly`: all traffic -> `proxy`; requires a node.
/// * `DirectOnly` is rejected here because the engine never spawns a proxy in that mode.
pub fn generate_singbox_config(
    mode: core_models::VpnMode,
    socks_port: u16,
    node_outbound: Option<&Value>,
    split: &SplitRoutingConfig,
) -> Result<Value, VpnError> {
    generate_singbox_config_with_clash(mode, socks_port, node_outbound, split, None)
}

/// Generates a sing-box config with an optional read-only Clash API controller bound to
/// loopback (`127.0.0.1:<clash_port>`) and protected by a random `secret`.
pub fn generate_singbox_config_with_clash(
    mode: core_models::VpnMode,
    socks_port: u16,
    node_outbound: Option<&Value>,
    split: &SplitRoutingConfig,
    clash: Option<(u16, &str)>,
) -> Result<Value, VpnError> {
    use core_models::VpnMode;

    if socks_port == 0 {
        return Err(VpnError::InvalidConfig(
            "SOCKS port must be in 1..=65535".into(),
        ));
    }
    if mode == VpnMode::DirectOnly {
        return Err(VpnError::InvalidConfig(
            "DirectOnly mode does not run the proxy".into(),
        ));
    }
    let has_node = node_outbound.is_some();
    if mode == VpnMode::VpnOnly && !has_node {
        return Err(VpnError::InvalidConfig(
            "VpnOnly mode requires a configured node".into(),
        ));
    }

    let mut outbounds = vec![json!({"type": "direct", "tag": "direct"})];
    if let Some(node) = node_outbound {
        let mut outbound = node.clone();
        let object = outbound
            .as_object_mut()
            .ok_or_else(|| VpnError::InvalidConfig("node outbound must be a JSON object".into()))?;
        let kind = object
            .get("type")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_string();
        if !is_allowed_node_type(&kind) {
            return Err(VpnError::InvalidConfig(format!(
                "unsupported outbound type for a node: {kind}"
            )));
        }
        object.insert("tag".into(), Value::String("proxy".into()));
        outbounds.push(outbound);
    } else {
        // Fail-closed: without a configured node the proxy must not silently leak foreign
        // traffic direct. RF/local keep working; EU/unknown are rejected until a node is added.
        outbounds.push(json!({"type": "block", "tag": "block"}));
    }

    let final_tag = if has_node { "proxy" } else { "block" };
    // Local/LAN/loopback traffic never leaves the device, in every mode.
    let mut rules = vec![json!({
        "ip_is_private": true,
        "action": "route",
        "outbound": "direct"
    })];
    match mode {
        VpnMode::Auto => {
            let rf: Vec<String> = split
                .rf_direct_suffixes
                .iter()
                .map(|s| s.trim().trim_start_matches('.').to_ascii_lowercase())
                .filter(|s| !s.is_empty())
                .collect();
            if !rf.is_empty() {
                rules.push(json!({
                    "domain_suffix": rf,
                    "action": "route",
                    "outbound": "direct"
                }));
            }
            let eu: Vec<String> = split
                .eu_proxy_suffixes
                .iter()
                .map(|s| s.trim().trim_start_matches('.').to_ascii_lowercase())
                .filter(|s| !s.is_empty())
                .collect();
            if !eu.is_empty() {
                rules.push(json!({
                    "domain_suffix": eu,
                    "action": "route",
                    "outbound": if has_node { "proxy" } else { "block" }
                }));
            }
        }
        VpnMode::VpnOnly | VpnMode::DirectOnly => {}
    }

    let config = json!({
        "log": {"level": "warn"},
        "inbounds": [{
            "type": "mixed",
            "tag": "omni-in",
            "listen": LOOPBACK_HOST,
            "listen_port": socks_port
        }],
        "outbounds": outbounds,
        "route": {
            "rules": rules,
            "final": final_tag
        }
    });
    let mut config = config;
    if let Some((clash_port, secret)) = clash {
        if clash_port == 0 || clash_port == socks_port {
            return Err(VpnError::InvalidConfig(
                "Clash API port must be non-zero and differ from the proxy port".into(),
            ));
        }
        if secret.trim().len() < 16 {
            return Err(VpnError::InvalidConfig(
                "Clash API requires a random secret of at least 16 characters".into(),
            ));
        }
        if let Some(object) = config.as_object_mut() {
            object.insert(
                "experimental".into(),
                json!({
                    "clash_api": {
                        "external_controller": format!("{LOOPBACK_HOST}:{clash_port}"),
                        "secret": secret.trim()
                    }
                }),
            );
        }
    }
    validate_loopback_only_config(&config)?;
    Ok(config)
}

fn is_allowed_node_type(kind: &str) -> bool {
    matches!(
        kind,
        "vless" | "vmess" | "trojan" | "shadowsocks" | "hysteria2" | "wireguard" | "http" | "socks"
    )
}

/// Validates that a sing-box config is safe for the in-app-only mode:
/// every inbound is a loopback mixed/socks/http listener, never TUN/redirect/tproxy.
pub fn validate_loopback_only_config(config: &Value) -> Result<(), VpnError> {
    let inbounds = config
        .get("inbounds")
        .and_then(Value::as_array)
        .ok_or_else(|| VpnError::InvalidConfig("config has no inbounds array".into()))?;
    if inbounds.is_empty() {
        return Err(VpnError::InvalidConfig(
            "config must declare at least one loopback inbound".into(),
        ));
    }
    let outbound_tags: Vec<String> = config
        .get("outbounds")
        .and_then(Value::as_array)
        .map(|arr| {
            arr.iter()
                .filter_map(|o| o.get("tag").and_then(Value::as_str))
                .map(ToOwned::to_owned)
                .collect()
        })
        .unwrap_or_default();
    if !outbound_tags.iter().any(|t| t == "direct") {
        return Err(VpnError::InvalidConfig(
            "config must contain a direct outbound".into(),
        ));
    }
    if let Some(outbounds) = config.get("outbounds").and_then(Value::as_array) {
        for outbound in outbounds {
            let kind = outbound.get("type").and_then(Value::as_str).unwrap_or("");
            if kind == "tun" || kind == "redirect" || kind == "tproxy" {
                return Err(VpnError::InvalidConfig(format!(
                    "forbidden outbound type in in-app config: {kind}"
                )));
            }
        }
    }
    if let Some(clash_api) = config
        .get("experimental")
        .and_then(|experimental| experimental.get("clash_api"))
    {
        let controller = clash_api
            .get("external_controller")
            .and_then(Value::as_str)
            .unwrap_or_default();
        let host = controller
            .strip_prefix("127.0.0.1:")
            .or_else(|| controller.strip_prefix("[::1]:"))
            .and_then(|port| port.parse::<u16>().ok())
            .filter(|port| *port > 0);
        if host.is_none() {
            return Err(VpnError::InvalidConfig(format!(
                "Clash API external_controller must be a loopback host:port, got {controller:?}"
            )));
        }
        let secret = clash_api
            .get("secret")
            .and_then(Value::as_str)
            .unwrap_or_default();
        if secret.trim().len() < 16 {
            return Err(VpnError::InvalidConfig(
                "Clash API requires a non-trivial secret".into(),
            ));
        }
        if clash_api.get("external_ui").is_some()
            || clash_api.get("external_ui_download_url").is_some()
        {
            return Err(VpnError::InvalidConfig(
                "Clash API external UI is not allowed".into(),
            ));
        }
    }
    for inbound in inbounds {
        let kind = inbound
            .get("type")
            .and_then(Value::as_str)
            .ok_or_else(|| VpnError::InvalidConfig("inbound without type".into()))?;
        if !matches!(kind, "mixed" | "socks" | "http") {
            return Err(VpnError::InvalidConfig(format!(
                "only loopback mixed/socks/http inbounds are allowed, got {kind}"
            )));
        }
        let listen = inbound
            .get("listen")
            .and_then(Value::as_str)
            .unwrap_or_default();
        if listen != LOOPBACK_HOST && listen != "::1" {
            return Err(VpnError::InvalidConfig(format!(
                "inbound must listen on loopback, got {listen:?}"
            )));
        }
        let port = inbound
            .get("listen_port")
            .and_then(Value::as_u64)
            .unwrap_or(0);
        if port == 0 || port > u16::MAX as u64 {
            return Err(VpnError::InvalidConfig(format!(
                "invalid inbound listen_port: {port}"
            )));
        }
    }
    if let Some(route) = config.get("route") {
        if let Some(rules) = route.get("rules").and_then(Value::as_array) {
            for rule in rules {
                if let Some(outbound) = rule.get("outbound").and_then(Value::as_str) {
                    if !outbound_tags.iter().any(|t| t == outbound) {
                        return Err(VpnError::InvalidConfig(format!(
                            "route rule references unknown outbound {outbound}"
                        )));
                    }
                }
            }
        }
        if let Some(final_tag) = route.get("final").and_then(Value::as_str) {
            if !outbound_tags.iter().any(|t| t == final_tag) {
                return Err(VpnError::InvalidConfig(format!(
                    "route.final references unknown outbound {final_tag}"
                )));
            }
        }
    }
    // Defense in depth: TUN can only be introduced through inbound/outbound type; reject the
    // literal anywhere in the serialized structure as well (except in harmless log strings? none).
    let text = serde_json::to_string(config)
        .map_err(|e| VpnError::InvalidConfig(e.to_string()))?
        .to_ascii_lowercase();
    if text.contains("\"type\":\"tun\"") || text.contains("\"auto_route\":true") {
        return Err(VpnError::InvalidConfig(
            "TUN-style configuration is forbidden".into(),
        ));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use core_models::VpnMode;
    use serde_json::json;

    fn node() -> Value {
        json!({
            "type": "vless",
            "tag": "whatever",
            "server": "vpn.example.org",
            "server_port": 443,
            "uuid": "00000000-0000-0000-0000-000000000000",
            "tls": {"enabled": true, "server_name": "example.org"}
        })
    }

    #[test]
    fn auto_config_routes_rf_direct_and_everything_else_to_proxy() {
        let settings = VpnSettings::default();
        let cfg =
            generate_singbox_config(VpnMode::Auto, 10808, Some(&node()), &settings.split).unwrap();
        assert_eq!(cfg["inbounds"][0]["type"], "mixed");
        assert_eq!(cfg["inbounds"][0]["listen"], "127.0.0.1");
        assert_eq!(cfg["inbounds"][0]["listen_port"], 10808);
        assert_eq!(cfg["route"]["final"], "proxy");
        let rules = cfg["route"]["rules"].as_array().unwrap();
        assert_eq!(rules[0]["ip_is_private"], true);
        assert_eq!(rules[0]["outbound"], "direct");
        let rf_rule = rules
            .iter()
            .find(|r| {
                r["domain_suffix"]
                    .as_array()
                    .is_some_and(|s| s.iter().any(|v| v == "yandex.ru"))
            })
            .expect("RF rule");
        assert_eq!(rf_rule["outbound"], "direct");
        assert!(rules.iter().any(|r| r["outbound"] == "proxy"));
        assert!(validate_loopback_only_config(&cfg).is_ok());
        // Node tag is forced to "proxy"; the route never points at a foreign tag.
        assert_eq!(cfg["outbounds"][1]["tag"], "proxy");
    }

    #[test]
    fn auto_without_node_fails_closed_for_foreign_hosts_and_keeps_rf_direct() {
        let cfg = generate_singbox_config(VpnMode::Auto, 2080, None, &VpnSettings::default().split)
            .unwrap();
        assert_eq!(cfg["route"]["final"], "block");
        let outbounds = cfg["outbounds"].as_array().unwrap();
        assert_eq!(outbounds.len(), 2);
        assert_eq!(outbounds[1]["type"], "block");
        let rules = cfg["route"]["rules"].as_array().unwrap();
        assert_eq!(rules[0]["ip_is_private"], true);
        assert_eq!(rules[0]["outbound"], "direct");
        let eu_rule = rules
            .iter()
            .find(|r| {
                r["domain_suffix"]
                    .as_array()
                    .is_some_and(|s| s.iter().any(|v| v == "music.youtube.com"))
            })
            .expect("EU suffix rule");
        assert_eq!(eu_rule["outbound"], "block");
        let rf_rule = rules
            .iter()
            .find(|r| {
                r["domain_suffix"]
                    .as_array()
                    .is_some_and(|s| s.iter().any(|v| v == "yandex.ru"))
            })
            .expect("RF suffix rule");
        assert_eq!(rf_rule["outbound"], "direct");
        assert!(validate_loopback_only_config(&cfg).is_ok());
    }

    #[test]
    fn vpn_only_requires_node_and_never_emits_rf_direct_rule() {
        let split = &VpnSettings::default().split;
        assert!(generate_singbox_config(VpnMode::VpnOnly, 2080, None, split).is_err());
        let cfg = generate_singbox_config(VpnMode::VpnOnly, 2080, Some(&node()), split).unwrap();
        assert_eq!(cfg["route"]["final"], "proxy");
        let rules = cfg["route"]["rules"].as_array().unwrap();
        // Only the local/LAN direct rule is present; no RF domain exception in VpnOnly.
        assert_eq!(rules.len(), 1);
        assert_eq!(rules[0]["ip_is_private"], true);
        assert!(rules[0].get("domain_suffix").is_none());
    }

    #[test]
    fn direct_only_does_not_generate_proxy_config() {
        assert!(generate_singbox_config(
            VpnMode::DirectOnly,
            2080,
            None,
            &VpnSettings::default().split
        )
        .is_err());
    }

    #[test]
    fn tun_and_wildcard_binds_are_rejected() {
        let tun = json!({
            "inbounds": [{"type": "tun", "tag": "tun-in", "auto_route": true}],
            "outbounds": [{"type": "direct", "tag": "direct"}]
        });
        assert!(validate_loopback_only_config(&tun).is_err());
        let wildcard = json!({
            "inbounds": [{"type": "mixed", "listen": "0.0.0.0", "listen_port": 1080}],
            "outbounds": [{"type": "direct", "tag": "direct"}]
        });
        assert!(validate_loopback_only_config(&wildcard).is_err());
        let zero_port = json!({
            "inbounds": [{"type": "socks", "listen": "127.0.0.1", "listen_port": 0}],
            "outbounds": [{"type": "direct", "tag": "direct"}]
        });
        assert!(validate_loopback_only_config(&zero_port).is_err());
        let redirect = json!({
            "inbounds": [{"type": "redirect", "listen": "127.0.0.1", "listen_port": 7891}],
            "outbounds": [{"type": "direct", "tag": "direct"}]
        });
        assert!(validate_loopback_only_config(&redirect).is_err());
    }

    #[test]
    fn invalid_node_tag_or_type_is_rejected() {
        let bad_type = json!({"type": "tun", "tag": "x"});
        assert!(generate_singbox_config(
            VpnMode::Auto,
            1080,
            Some(&bad_type),
            &VpnSettings::default().split
        )
        .is_err());
        assert!(generate_singbox_config(
            VpnMode::Auto,
            0,
            Some(&node()),
            &VpnSettings::default().split
        )
        .is_err());
    }

    #[test]
    fn clash_api_is_loopback_only_and_requires_secret() {
        let split = VpnSettings::default().split;
        let config = generate_singbox_config_with_clash(
            VpnMode::Auto,
            1080,
            None,
            &split,
            Some((1081, "0123456789abcdef")),
        )
        .expect("valid config");
        let experimental = config.get("experimental").unwrap();
        assert_eq!(
            experimental["clash_api"]["external_controller"],
            "127.0.0.1:1081"
        );
        assert_eq!(experimental["clash_api"]["secret"], "0123456789abcdef");
        validate_loopback_only_config(&config).unwrap();

        assert!(generate_singbox_config_with_clash(
            VpnMode::Auto,
            1080,
            None,
            &split,
            Some((1080, "0123456789abcdef")),
        )
        .is_err());
        assert!(generate_singbox_config_with_clash(
            VpnMode::Auto,
            1080,
            None,
            &split,
            Some((1081, "short")),
        )
        .is_err());
    }

    #[test]
    fn validator_rejects_non_loopback_clash_controller_or_external_ui() {
        let split = VpnSettings::default().split;
        let mut config = generate_singbox_config(VpnMode::Auto, 1080, None, &split).unwrap();
        config["experimental"] = json!({
            "clash_api": {"external_controller": "0.0.0.0:1081", "secret": "0123456789abcdef"}
        });
        assert!(validate_loopback_only_config(&config).is_err());
        config["experimental"] = json!({
            "clash_api": {
                "external_controller": "127.0.0.1:1081",
                "secret": "0123456789abcdef",
                "external_ui": "/tmp/ui"
            }
        });
        assert!(validate_loopback_only_config(&config).is_err());
        config["experimental"] = json!({
            "clash_api": {"external_controller": "[::1]:1081", "secret": "0123456789abcdef"}
        });
        validate_loopback_only_config(&config).unwrap();
    }
}
