//! Strict adapter from the app's flat iOS profile wire map to the Rust
//! Packet Tunnel `SessionConfiguration`. Unsupported features are rejected;
//! they are never silently represented as active runtime behavior.
use crate::protocol::SessionConfiguration;
use serde_json::{Map, Value, json};
use std::path::PathBuf;
use usque_core::Profile;

const MAX_PROFILE_BYTES: usize = 64 * 1024;
const ALLOWED_PROFILE_KEYS: &[&str] = &[
    "id",
    "name",
    "mode",
    "transport",
    "data_plane",
    "vpn_gate",
    "chain_exit",
    "congestion_control",
    "masque_connections",
    "tls_fingerprint",
    "ip_policy",
    "endpoint_selection",
    "endpoint_preset_region",
    "endpoint_v4",
    "endpoint_v6",
    "endpoint_port",
    "sni",
    "mtu",
    "dns_v4",
    "dns_v6",
    "dns_mode",
    "kill_switch",
    "allow_lan",
    "disable_quic",
    "auto_connect",
    "bypass_cidrs",
    "geo_direct_countries",
    "bypass_domains",
    "routing",
    "proxy",
    "frontends",
    "direct_dns",
    "warp_dns",
];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum IosProfileError {
    Invalid,
    Unsupported,
    Serialization,
}

/// Convert a flat Flutter profile to the exact nested Rust runtime schema.
/// Only Consumer WARP, custom numeric dual-stack endpoints, CONNECT-IP,
/// unchained VPN frontend, and plain WARP DNS are supported by this adapter.
pub fn session_configuration_from_flutter_json(
    profile_json: &[u8],
    geo_cache_dir: &str,
) -> Result<Vec<u8>, IosProfileError> {
    session_configuration_with_stage(profile_json, geo_cache_dir).map_err(|(error, _)| error)
}

/// Same conversion, also naming the validation stage that rejected the
/// profile. Stages are fixed identifiers (never profile values), so they are
/// safe to show in the app and in exported diagnostics.
pub fn session_configuration_with_stage(
    profile_json: &[u8],
    geo_cache_dir: &str,
) -> Result<Vec<u8>, (IosProfileError, &'static str)> {
    let mut stage = "input";
    convert_profile(profile_json, geo_cache_dir, &mut stage).map_err(|error| (error, stage))
}

fn convert_profile(
    profile_json: &[u8],
    geo_cache_dir: &str,
    stage: &mut &'static str,
) -> Result<Vec<u8>, IosProfileError> {
    if profile_json.is_empty() || profile_json.len() > MAX_PROFILE_BYTES {
        return Err(IosProfileError::Invalid);
    }
    let path = PathBuf::from(geo_cache_dir);
    if !path.is_absolute() || geo_cache_dir.as_bytes().contains(&0) {
        return Err(IosProfileError::Invalid);
    }
    let input: Value =
        serde_json::from_slice(profile_json).map_err(|_| IosProfileError::Invalid)?;
    let object = input.as_object().ok_or(IosProfileError::Invalid)?;
    *stage = "profile_keys";
    validate_top_level_keys(object)?;

    *stage = "frontends";
    let frontends = object_value(object, "frontends")?;
    exact_keys(frontends, &["tunnel", "socks5", "http"], &[])?;
    let frontends_object = frontends.as_object().ok_or(IosProfileError::Invalid)?;
    if !bool_value(frontends_object, "tunnel")?
        || bool_value(frontends_object, "socks5")?
        || bool_value(frontends_object, "http")?
        || string_value(object, "mode")? != "vpn"
    {
        return Err(IosProfileError::Unsupported);
    }
    *stage = "data_plane";
    if string_value(object, "data_plane")? != "connect_ip" {
        return Err(IosProfileError::Unsupported);
    }
    *stage = "vpn_gate";
    let vpn_gate = object_value(object, "vpn_gate")?;
    exact_keys(vpn_gate, &["enabled", "selection"], &[])?;
    let vpn_gate_object = vpn_gate.as_object().ok_or(IosProfileError::Invalid)?;
    if bool_value(vpn_gate_object, "enabled")? || !is_null(vpn_gate.get("selection")) {
        return Err(IosProfileError::Unsupported);
    }
    *stage = "chain_exit";
    if object.contains_key("chain_exit") && !is_null(object.get("chain_exit")) {
        return Err(IosProfileError::Unsupported);
    }
    *stage = "endpoint_selection";
    if string_value(object, "endpoint_selection")? != "custom"
        || !is_null(object.get("endpoint_preset_region"))
    {
        return Err(IosProfileError::Unsupported);
    }
    // `allow_lan` is deliberately forced off for iOS, but still validate the
    // input type instead of silently accepting a malformed profile value.
    *stage = "allow_lan";
    let _ = bool_value(object, "allow_lan")?;
    *stage = "disable_quic_or_auto_connect";
    if bool_value(object, "disable_quic")? || bool_value(object, "auto_connect")? {
        return Err(IosProfileError::Unsupported);
    }
    *stage = "bypass_cidrs";
    require_empty_array(object, "bypass_cidrs")?;
    *stage = "geo_direct_countries";
    require_empty_array(object, "geo_direct_countries")?;
    *stage = "bypass_domains";
    require_empty_array(object, "bypass_domains")?;
    *stage = "routing";
    validate_routing(object_value(object, "routing")?)?;
    *stage = "dns_mode_or_kill_switch";
    validate_dns_modes(object)?;
    *stage = "direct_dns";
    validate_direct_dns(object_value(object, "direct_dns")?)?;
    *stage = "warp_dns";
    validate_warp_dns(object_value(object, "warp_dns")?)?;
    *stage = "proxy";
    validate_proxy(object_value(object, "proxy")?)?;

    *stage = "transport";
    let transport = match string_value(object, "transport")? {
        "automatic" => "auto",
        "http3" => "http3",
        "http2" => "http2",
        _ => return Err(IosProfileError::Unsupported),
    };
    *stage = "ip_policy";
    let ip_policy = match string_value(object, "ip_policy")? {
        "automatic" => "auto",
        "preferIpv4" => "prefer_ipv4",
        "preferIpv6" => "prefer_ipv6",
        "ipv4Only" => "ipv4_only",
        "ipv6Only" => "ipv6_only",
        _ => return Err(IosProfileError::Unsupported),
    };
    *stage = "dns_mode";
    let dns_mode = match string_value(object, "dns_mode")? {
        "tunnel" => "tunnel",
        "localConfigured" => "local_configured",
        "system" => "system",
        _ => return Err(IosProfileError::Unsupported),
    };
    *stage = "congestion_control";
    let congestion_control = string_value(object, "congestion_control")?;
    if !["cubic", "reno", "bbr", "bbr3"].contains(&congestion_control) {
        return Err(IosProfileError::Unsupported);
    }
    *stage = "tls_fingerprint";
    let tls_fingerprint = string_value(object, "tls_fingerprint")?;
    if !["default", "chrome155"].contains(&tls_fingerprint) {
        return Err(IosProfileError::Unsupported);
    }

    *stage = "endpoint";
    let endpoint = json!({
        "ipv4": required_value(object, "endpoint_v4")?,
        "ipv6": required_value(object, "endpoint_v6")?,
        "port": required_value(object, "endpoint_port")?,
        "sni": required_value(object, "sni")?,
        "selection": "custom",
        "preset_region": null,
    });
    *stage = "dns_servers";
    let dns_servers = vec![
        required_value(object, "dns_v4")?.clone(),
        required_value(object, "dns_v6")?.clone(),
    ];
    *stage = "runtime_profile";
    let runtime_profile = json!({
        "id": required_value(object, "id")?,
        "name": required_value(object, "name")?,
        "mode": "vpn",
        "frontends": { "tunnel": true, "socks5": false, "http": false },
        "transport": transport,
        "tls_fingerprint": tls_fingerprint,
        "data_plane": "connect_ip",
        "congestion_control": congestion_control,
        "masque_connections": required_value(object, "masque_connections")?,
        "endpoint": endpoint,
        "ip_policy": ip_policy,
        "mtu": required_value(object, "mtu")?,
        "dns_mode": dns_mode,
        "dns_servers": dns_servers,
        "warp_dns": { "mode": "plain" },
        "allow_lan": false,
        "disable_quic": false,
        "split_exclusions": [],
        "kill_switch": true,
        "auto_connect": false,
        "proxy": {
            "socks5_listeners": [],
            "http_listeners": [],
            "system_proxy": false,
            "udp_idle_timeout_seconds": 60,
            "dns_mode": "remote",
            "dns_servers": dns_servers,
            "auth_username": null,
        },
        "geo_direct_countries": [],
        "bypass_domains": [],
        "routing": { "rules": [], "ads_enabled": false },
        "direct_dns": { "mode": "physical_system" },
        "vpn_gate": { "enabled": false, "selection": null },
        "chain_exit": null,
    });
    *stage = "profile_schema";
    let profile: Profile =
        serde_json::from_value(runtime_profile).map_err(|_| IosProfileError::Invalid)?;
    *stage = "profile_validation";
    profile.validate().map_err(|_| IosProfileError::Invalid)?;
    *stage = "session_configuration";
    let configuration =
        SessionConfiguration::snapshot(profile, path).map_err(|_| IosProfileError::Invalid)?;
    *stage = "serialization";
    serde_json::to_vec(&configuration).map_err(|_| IosProfileError::Serialization)
}

fn validate_top_level_keys(object: &Map<String, Value>) -> Result<(), IosProfileError> {
    for key in object.keys() {
        if !ALLOWED_PROFILE_KEYS.contains(&key.as_str()) {
            return Err(IosProfileError::Invalid);
        }
    }
    for key in ALLOWED_PROFILE_KEYS {
        if *key != "chain_exit" && !object.contains_key(*key) {
            return Err(IosProfileError::Invalid);
        }
    }
    Ok(())
}

fn exact_keys(value: &Value, required: &[&str], optional: &[&str]) -> Result<(), IosProfileError> {
    let object = value.as_object().ok_or(IosProfileError::Invalid)?;
    if required.iter().any(|key| !object.contains_key(*key))
        || object
            .keys()
            .any(|key| !required.contains(&key.as_str()) && !optional.contains(&key.as_str()))
    {
        return Err(IosProfileError::Invalid);
    }
    Ok(())
}

fn object_value<'a>(
    object: &'a Map<String, Value>,
    key: &str,
) -> Result<&'a Value, IosProfileError> {
    object.get(key).ok_or(IosProfileError::Invalid)
}

fn required_value<'a>(
    object: &'a Map<String, Value>,
    key: &str,
) -> Result<&'a Value, IosProfileError> {
    object_value(object, key)
}

fn string_value<'a>(object: &'a Map<String, Value>, key: &str) -> Result<&'a str, IosProfileError> {
    required_value(object, key)?
        .as_str()
        .ok_or(IosProfileError::Invalid)
}

fn bool_value(object: &Map<String, Value>, key: &str) -> Result<bool, IosProfileError> {
    required_value(object, key)?
        .as_bool()
        .ok_or(IosProfileError::Invalid)
}

fn is_null(value: Option<&Value>) -> bool {
    value.is_none_or(Value::is_null)
}

fn require_empty_array(object: &Map<String, Value>, key: &str) -> Result<(), IosProfileError> {
    match required_value(object, key)?.as_array() {
        Some(values) if values.is_empty() => Ok(()),
        Some(_) => Err(IosProfileError::Unsupported),
        None => Err(IosProfileError::Invalid),
    }
}

fn validate_routing(value: &Value) -> Result<(), IosProfileError> {
    exact_keys(value, &["rules", "ads_enabled"], &[])?;
    let object = value.as_object().ok_or(IosProfileError::Invalid)?;
    let rules = object
        .get("rules")
        .and_then(Value::as_array)
        .ok_or(IosProfileError::Invalid)?;
    if !rules.is_empty() || object.get("ads_enabled").and_then(Value::as_bool) != Some(false) {
        return Err(IosProfileError::Unsupported);
    }
    Ok(())
}

fn validate_dns_modes(object: &Map<String, Value>) -> Result<(), IosProfileError> {
    let dns_mode = string_value(object, "dns_mode")?;
    if !["tunnel", "localConfigured"].contains(&dns_mode) {
        return Err(IosProfileError::Unsupported);
    }
    if !bool_value(object, "kill_switch")? {
        return Err(IosProfileError::Unsupported);
    }
    Ok(())
}

fn validate_direct_dns(value: &Value) -> Result<(), IosProfileError> {
    exact_keys(
        value,
        &["mode", "server_name", "doh_path", "bootstrap_ips", "port"],
        &[],
    )?;
    let object = value.as_object().ok_or(IosProfileError::Invalid)?;
    if object.get("mode").and_then(Value::as_str) != Some("physicalSystem")
        || object.get("server_name").and_then(Value::as_str) != Some("")
        || object.get("doh_path").and_then(Value::as_str) != Some("")
        || object
            .get("bootstrap_ips")
            .and_then(Value::as_array)
            .is_none_or(|v| !v.is_empty())
        || object.get("port").and_then(Value::as_u64) != Some(0)
    {
        return Err(IosProfileError::Unsupported);
    }
    Ok(())
}

fn validate_warp_dns(value: &Value) -> Result<(), IosProfileError> {
    exact_keys(
        value,
        &["mode", "server_name", "doh_path", "bootstrap_ips", "port"],
        &[],
    )?;
    let object = value.as_object().ok_or(IosProfileError::Invalid)?;
    if object.get("mode").and_then(Value::as_str) != Some("plain")
        || object.get("server_name").and_then(Value::as_str) != Some("")
        || object.get("doh_path").and_then(Value::as_str) != Some("")
        || object
            .get("bootstrap_ips")
            .and_then(Value::as_array)
            .is_none_or(|v| !v.is_empty())
        || object.get("port").and_then(Value::as_u64) != Some(0)
    {
        return Err(IosProfileError::Unsupported);
    }
    Ok(())
}

fn validate_proxy(value: &Value) -> Result<(), IosProfileError> {
    let object = value.as_object().ok_or(IosProfileError::Invalid)?;
    const REQUIRED: &[&str] = &[
        "socks_ipv4",
        "socks_ipv6",
        "socks_port",
        "http_ipv4",
        "http_ipv6",
        "http_port",
        "dns_mode",
        "dns_v4",
        "dns_v6",
        "system_proxy",
        "socks5_listeners",
        "http_listeners",
    ];
    exact_keys(value, REQUIRED, &["auth_username"])?;
    if object.get("system_proxy").and_then(Value::as_bool) != Some(false)
        || object.get("dns_mode").and_then(Value::as_str) != Some("remote")
    {
        return Err(IosProfileError::Unsupported);
    }
    let socks_ipv4 = ipv4_value(object, "socks_ipv4")?;
    let socks_ipv6 = ipv6_value(object, "socks_ipv6")?;
    let http_ipv4 = ipv4_value(object, "http_ipv4")?;
    let http_ipv6 = ipv6_value(object, "http_ipv6")?;
    let _dns_ipv4 = ipv4_value(object, "dns_v4")?;
    let _dns_ipv6 = ipv6_value(object, "dns_v6")?;
    let socks_port = port_value(object, "socks_port")?;
    let http_port = port_value(object, "http_port")?;
    validate_default_listener_array(
        object.get("socks5_listeners"),
        &[
            format!("{socks_ipv4}:{socks_port}"),
            format!("[{socks_ipv6}]:{socks_port}"),
        ],
    )?;
    validate_default_listener_array(
        object.get("http_listeners"),
        &[
            format!("{http_ipv4}:{http_port}"),
            format!("[{http_ipv6}]:{http_port}"),
        ],
    )?;
    if let Some(username) = object.get("auth_username") {
        match username {
            Value::Null => {}
            Value::String(value) if value.is_empty() => {}
            Value::String(_) => return Err(IosProfileError::Unsupported),
            _ => return Err(IosProfileError::Invalid),
        }
    }
    Ok(())
}

fn ipv4_value<'a>(object: &'a Map<String, Value>, key: &str) -> Result<&'a str, IosProfileError> {
    let value = object
        .get(key)
        .and_then(Value::as_str)
        .ok_or(IosProfileError::Invalid)?;
    value
        .parse::<std::net::Ipv4Addr>()
        .map_err(|_| IosProfileError::Invalid)?;
    Ok(value)
}

fn ipv6_value<'a>(object: &'a Map<String, Value>, key: &str) -> Result<&'a str, IosProfileError> {
    let value = object
        .get(key)
        .and_then(Value::as_str)
        .ok_or(IosProfileError::Invalid)?;
    value
        .parse::<std::net::Ipv6Addr>()
        .map_err(|_| IosProfileError::Invalid)?;
    Ok(value)
}

fn port_value(object: &Map<String, Value>, key: &str) -> Result<u64, IosProfileError> {
    let port = object
        .get(key)
        .and_then(Value::as_u64)
        .ok_or(IosProfileError::Invalid)?;
    if port == 0 || port > u16::MAX as u64 {
        return Err(IosProfileError::Invalid);
    }
    Ok(port)
}

fn validate_default_listener_array(
    value: Option<&Value>,
    expected: &[String],
) -> Result<(), IosProfileError> {
    match value {
        Some(Value::Null) => Ok(()),
        Some(Value::Array(values)) if values == expected => Ok(()),
        Some(Value::Array(_)) => Err(IosProfileError::Unsupported),
        _ => Err(IosProfileError::Invalid),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use tempfile::tempdir;

    fn profile() -> Value {
        json!({
            "id": "8c30b771-9ebd-457a-b67b-bbc74a1ddba6",
            "name": "iOS test",
            "mode": "vpn",
            "transport": "automatic",
            "data_plane": "connect_ip",
            "vpn_gate": { "enabled": false, "selection": null },
            "congestion_control": "cubic",
            "masque_connections": 1,
            "tls_fingerprint": "chrome155",
            "ip_policy": "automatic",
            "endpoint_selection": "custom",
            "endpoint_preset_region": null,
            "endpoint_v4": "162.159.198.2",
            "endpoint_v6": "2606:4700:103::2",
            "endpoint_port": 443,
            "sni": "speed.cloudflare.com",
            "mtu": 1280,
            "dns_v4": "1.1.1.1",
            "dns_v6": "2606:4700:4700::1111",
            "dns_mode": "tunnel",
            "kill_switch": true,
            "allow_lan": true,
            "disable_quic": false,
            "auto_connect": false,
            "bypass_cidrs": [],
            "geo_direct_countries": [],
            "bypass_domains": [],
            "routing": { "rules": [], "ads_enabled": false },
            "proxy": {
                "socks_ipv4": "127.0.0.1", "socks_ipv6": "::1", "socks_port": 1080,
                "http_ipv4": "127.0.0.1", "http_ipv6": "::1", "http_port": 8080,
                "dns_mode": "remote", "dns_v4": "1.1.1.1",
                "dns_v6": "2606:4700:4700::1111", "system_proxy": false,
                "socks5_listeners": null, "http_listeners": null
            },
            "frontends": { "tunnel": true, "socks5": false, "http": false },
            "direct_dns": {
                "mode": "physicalSystem", "server_name": "", "doh_path": "",
                "bootstrap_ips": [], "port": 0
            },
            "warp_dns": {
                "mode": "plain", "server_name": "", "doh_path": "",
                "bootstrap_ips": [], "port": 0
            }
        })
    }

    fn convert(value: &Value) -> Result<SessionConfiguration, IosProfileError> {
        let directory = tempdir().unwrap();
        let encoded = serde_json::to_vec(value).unwrap();
        let output =
            session_configuration_from_flutter_json(&encoded, directory.path().to_str().unwrap())?;
        serde_json::from_slice(&output).map_err(|_| IosProfileError::Serialization)
    }

    #[test]
    fn converts_flat_profile_to_valid_nested_runtime_schema_and_digest() {
        let configuration = convert(&profile()).unwrap();
        assert_eq!(
            configuration.profile.endpoint.selection,
            usque_core::EndpointSelection::Custom
        );
        assert_eq!(
            configuration.profile.transport,
            usque_core::TransportPolicy::Auto
        );
        assert_eq!(configuration.profile.ip_policy, usque_core::IpPolicy::Auto);
        assert!(!configuration.profile.allow_lan);
        assert!(!configuration.profile.chain_enabled());
        assert!(
            configuration
                .policy_digest
                .as_ref()
                .is_some_and(|digest| digest.len() == 64)
        );
    }

    #[test]
    fn reports_the_rejecting_stage_without_profile_values() {
        let mut value = profile();
        value["dns_mode"] = json!("system");
        let encoded = serde_json::to_vec(&value).unwrap();
        let directory = tempfile::tempdir().unwrap();
        let (error, stage) =
            session_configuration_with_stage(&encoded, directory.path().to_str().unwrap())
                .unwrap_err();
        assert_eq!(error, IosProfileError::Unsupported);
        assert_eq!(stage, "dns_mode_or_kill_switch");

        let mut value = profile();
        value["endpoint_selection"] = json!("automatic");
        let encoded = serde_json::to_vec(&value).unwrap();
        let (_, stage) =
            session_configuration_with_stage(&encoded, directory.path().to_str().unwrap())
                .unwrap_err();
        assert_eq!(stage, "endpoint_selection");
    }

    #[test]
    fn rejects_automatic_endpoint_and_unsupported_features() {
        let mut value = profile();
        value["endpoint_selection"] = json!("automatic");
        assert_eq!(convert(&value).unwrap_err(), IosProfileError::Unsupported);
        let mut value = profile();
        value["bypass_cidrs"] = json!(["10.0.0.0/8"]);
        assert_eq!(convert(&value).unwrap_err(), IosProfileError::Unsupported);
        let mut value = profile();
        value["chain_exit"] = json!({ "enabled": true });
        assert_eq!(convert(&value).unwrap_err(), IosProfileError::Unsupported);
    }

    #[test]
    fn rejects_proxy_frontends_and_unknown_fields_without_downgrade() {
        let mut value = profile();
        value["frontends"]["http"] = json!(true);
        assert_eq!(convert(&value).unwrap_err(), IosProfileError::Unsupported);
        let mut value = profile();
        value["proxy"]["socks5_listeners"] = json!([{"address": "127.0.0.1"}]);
        assert_eq!(convert(&value).unwrap_err(), IosProfileError::Unsupported);
        let mut value = profile();
        value["unrecognized"] = json!(true);
        assert_eq!(convert(&value).unwrap_err(), IosProfileError::Invalid);
    }

    #[test]
    fn rejects_malformed_source_field_types() {
        let mut value = profile();
        value["endpoint_port"] = json!("443");
        assert_eq!(convert(&value).unwrap_err(), IosProfileError::Invalid);
        let mut value = profile();
        value["allow_lan"] = json!("true");
        assert_eq!(convert(&value).unwrap_err(), IosProfileError::Invalid);
        let mut value = profile();
        value["proxy"]["socks_port"] = json!(true);
        assert_eq!(convert(&value).unwrap_err(), IosProfileError::Invalid);
    }

    #[test]
    fn accepts_flutter_generated_default_proxy_listener_arrays() {
        let mut value = profile();
        value["proxy"]["socks5_listeners"] = json!(["127.0.0.1:1080", "[::1]:1080"]);
        value["proxy"]["http_listeners"] = json!(["127.0.0.1:8080", "[::1]:8080"]);
        assert!(convert(&value).is_ok());
    }

    #[test]
    fn rejects_invalid_endpoints_dns_and_relative_cache_paths() {
        let mut value = profile();
        value["endpoint_v4"] = json!("not-an-ip");
        assert_eq!(convert(&value).unwrap_err(), IosProfileError::Invalid);
        let encoded = serde_json::to_vec(&profile()).unwrap();
        assert_eq!(
            session_configuration_from_flutter_json(&encoded, "relative/cache").unwrap_err(),
            IosProfileError::Invalid
        );
    }
}
