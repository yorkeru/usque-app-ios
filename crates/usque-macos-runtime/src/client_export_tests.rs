use super::*;
use serde_json::json;
use usque_core::{EndpointPin, IdentityProvider, MasqueKeyPair, WarpIdentity};

fn identity_json() -> String {
    let key = MasqueKeyPair::generate();
    let endpoint = MasqueKeyPair::generate();
    let pin = EndpointPin::from_spki_der(&endpoint.public_spki_der().unwrap()).unwrap();
    let identity = WarpIdentity::from_secure_records(
        key,
        pin,
        "device-private-id".into(),
        "access-token-private".into(),
        None,
        IdentityProvider::Consumer,
        None,
        "172.16.0.2".parse().unwrap(),
        "2606:4700:110:8888::2".parse().unwrap(),
    )
    .unwrap();
    identity.to_portable_secret_json().unwrap().to_string()
}

fn private_key_of(identity: &str) -> String {
    let value: Value = serde_json::from_str(identity).unwrap();
    value["private_key"].as_str().unwrap().to_owned()
}

fn endpoint_key_of(identity: &str) -> String {
    let value: Value = serde_json::from_str(identity).unwrap();
    pem_body(value["endpoint_pub_key"].as_str().unwrap())
}

fn profile(overrides: Value) -> Vec<u8> {
    let mut base = json!({
        "id": "8c30b771-9ebd-457a-b67b-bbc74a1ddba6",
        "name": "Default",
        "transport": "automatic",
        "ip_policy": "automatic",
        "endpoint_v4": "162.159.198.2",
        "endpoint_v6": "2606:4700:103::2",
        "endpoint_port": 443,
        "sni": "speed.cloudflare.com",
        "mtu": 1280,
        "dns_v4": "1.1.1.1",
        "dns_v6": "2606:4700:4700::1111",
    });
    for (key, value) in overrides.as_object().unwrap() {
        base[key] = value.clone();
    }
    serde_json::to_vec(&base).unwrap()
}

fn settings(overrides: Value) -> ExportSettings {
    settings_from_flutter_profile(&profile(overrides)).unwrap()
}

const WIREGUARD: &str = "[Interface]\nPrivateKey = aGVsbG8taGVsbG8taGVsbG8taGVsbG8taGVsbG8tMTI=\nAddress = 172.16.0.2/32, 2606:4700:110:8a1d::2/128\nDNS = 1.1.1.1, 1.0.0.1\nMTU = 1280\n\n[Peer]\nPublicKey = bmmz5Y6mIvNWnSxI5GsLPhW8yUrlB0ofyXhTnCWeAtY=\nEndpoint = engage.cloudflareclient.com:2408\nAllowedIPs = 0.0.0.0/0, ::/0\nPersistentKeepalive = 25\n";

#[test]
fn settings_follow_the_flat_profile() {
    let parsed = settings(json!({
        "transport": "http2",
        "ip_policy": "preferIpv6",
        "endpoint_port": 8443,
        "sni": "Example.COM",
        "mtu": 1400,
    }));
    assert_eq!(parsed.transport, ExportTransport::Http2);
    assert_eq!(parsed.port, 8443);
    assert_eq!(parsed.sni.as_deref(), Some("example.com"));
    assert_eq!(parsed.mtu, 1400);
    assert_eq!(
        parsed.server().unwrap(),
        "2606:4700:103::2".parse::<IpAddr>().unwrap()
    );
}

#[test]
fn settings_reject_unsafe_or_missing_values() {
    for overrides in [
        json!({"sni": "evil.com\n  type: http"}),
        json!({"sni": "a.com&privateKey=x"}),
        json!({"endpoint_v4": "not-an-ip"}),
        json!({"endpoint_port": 0}),
        json!({"endpoint_port": 70000}),
        json!({"endpoint_v4": "", "endpoint_v6": ""}),
        json!({"ip_policy": "ipv6Only", "endpoint_v6": ""}),
    ] {
        assert_eq!(
            settings_from_flutter_profile(&profile(overrides.clone())),
            Err(ExportError::InvalidProfile),
            "{overrides}"
        );
    }
    assert_eq!(
        settings_from_flutter_profile(b"[]"),
        Err(ExportError::InvalidProfile)
    );
}

#[test]
fn stash_yaml_carries_identity_and_app_settings() {
    let identity = identity_json();
    let yaml = masque_client_config(
        identity.as_bytes(),
        &settings(json!({"transport": "http2", "endpoint_port": 4443, "mtu": 1300})),
        ClientExportKind::StashYaml,
    )
    .unwrap();
    assert!(yaml.contains("    type: masque\n"));
    assert!(yaml.contains("    server: '162.159.198.2'\n"));
    assert!(yaml.contains("    port: 4443\n"));
    assert!(yaml.contains(&format!(
        "    private-key: '{}'\n",
        private_key_of(&identity)
    )));
    assert!(yaml.contains(&format!(
        "    public-key: '{}'\n",
        endpoint_key_of(&identity)
    )));
    assert!(yaml.contains("    ip: '172.16.0.2/32'\n"));
    assert!(yaml.contains("    ipv6: '2606:4700:110:8888::2/128'\n"));
    assert!(yaml.contains("    dns: ['1.1.1.1', '2606:4700:4700::1111']\n"));
    assert!(yaml.contains("    network: h2\n"));
    assert!(yaml.contains("    sni: 'speed.cloudflare.com'\n"));
    assert!(yaml.contains("    mtu: 1300\n"));
    assert!(yaml.contains("  - MATCH,PROXY\n"));
    assert!(!yaml.contains("BEGIN PUBLIC KEY"));
    // Secrets that a client does not need never leave the vault.
    assert!(!yaml.contains("access-token-private"));
    assert!(!yaml.contains("device-private-id"));
}

#[test]
fn stash_ipv4_only_drops_ipv6_and_automatic_maps_to_h3() {
    let identity = identity_json();
    let yaml = masque_client_config(
        identity.as_bytes(),
        &settings(json!({"ip_policy": "ipv4Only", "mtu": 1600})),
        ClientExportKind::StashYaml,
    )
    .unwrap();
    assert!(!yaml.contains("ipv6:"));
    assert!(yaml.contains("    dns: ['1.1.1.1']\n"));
    assert!(yaml.contains("    network: h3\n"));
    // Outside Stash's 1280-1500 range the client default applies.
    assert!(!yaml.contains("    mtu:"));
}

#[test]
fn shadowrocket_link_matches_published_format() {
    let identity = identity_json();
    let link = masque_client_config(
        identity.as_bytes(),
        &settings(json!({"endpoint_port": 8443})),
        ClientExportKind::ShadowrocketLink,
    )
    .unwrap();
    let expected_prefix = format!(
        "masque://162.159.198.2:8443?publicKey={}&privateKey={}&ip=172.16.0.2&dns=1.1.1.1,2606%3A4700%3A4700%3A%3A1111&udp=1&flag=CDN&sni=speed.cloudflare.com#",
        encode_component(&endpoint_key_of(&identity), false),
        encode_component(&private_key_of(&identity), false),
    );
    assert!(link.starts_with(&expected_prefix), "{}", link.as_str());
    assert!(!link.contains("h2=1"));
    assert!(link.ends_with("#usque-ios%20WARP%20MASQUE"));
    let query = link.split_once('?').unwrap().1;
    assert!(!query.contains('+') && !query.contains('/') && !query.contains(' '));
}

#[test]
fn shadowrocket_http2_and_ipv6_server() {
    let identity = identity_json();
    let link = masque_client_config(
        identity.as_bytes(),
        &settings(json!({"transport": "http2", "ip_policy": "ipv6Only"})),
        ClientExportKind::ShadowrocketLink,
    )
    .unwrap();
    assert!(link.starts_with("masque://[2606:4700:103::2]:443?"));
    assert!(link.contains("&h2=1#"));
}

#[test]
fn hiddify_link_uses_the_mahsang_key_shape() {
    let identity = identity_json();
    let link = masque_client_config(
        identity.as_bytes(),
        &settings(json!({"transport": "http3", "mtu": 1350, "sni": ""})),
        ClientExportKind::HiddifyLink,
    )
    .unwrap();
    let expected = format!(
        "masque://{}@162.159.198.2:443?transport=h3&address=172.16.0.2%2F32,2606%3A4700%3A110%3A8888%3A%3A2%2F128&mtu=1350&insecure=0&scanner=0#usque-ios%20WARP%20MASQUE",
        encode_component(&private_key_of(&identity), false),
    );
    assert_eq!(link.as_str(), expected);
    let automatic = masque_client_config(
        identity.as_bytes(),
        &settings(json!({"ip_policy": "ipv4Only"})),
        ClientExportKind::HiddifyLink,
    )
    .unwrap();
    assert!(
        automatic
            .contains("?transport=auto&address=172.16.0.2%2F32&mtu=1280&sni=speed.cloudflare.com&")
    );
}

#[test]
fn invalid_identity_is_rejected_without_echoing_input() {
    let settings = settings(json!({}));
    for input in [
        b"".as_slice(),
        b"secret-not-json".as_slice(),
        br#"{"private_key":"c2VjcmV0","endpoint_pub_key":"x"}"#.as_slice(),
    ] {
        let error =
            masque_client_config(input, &settings, ClientExportKind::StashYaml).unwrap_err();
        assert_eq!(error, ExportError::InvalidIdentity);
        assert!(!format!("{error:?}").contains("secret"));
    }
}

#[test]
fn debug_output_of_settings_has_no_key_material() {
    let identity = identity_json();
    let parsed = settings(json!({}));
    let rendered = format!("{parsed:?}");
    assert!(!rendered.contains(&private_key_of(&identity)));
    assert!(!rendered.to_ascii_lowercase().contains("private"));
}

#[test]
fn wireguard_follows_mtu_dns_and_shared_port() {
    let adapted = adapt_wireguard_config(
        WIREGUARD,
        &settings(json!({"mtu": 1420, "endpoint_port": 4500, "dns_v4": "9.9.9.9"})),
    )
    .unwrap();
    assert!(adapted.contains("\nMTU = 1420\n"));
    assert!(adapted.contains("\nDNS = 9.9.9.9, 2606:4700:4700::1111\n"));
    assert!(adapted.contains("\nEndpoint = engage.cloudflareclient.com:4500\n"));
    assert!(adapted.contains("\nAddress = 172.16.0.2/32, 2606:4700:110:8a1d::2/128\n"));
    assert!(adapted.contains("\nAllowedIPs = 0.0.0.0/0, ::/0\n"));
    assert!(adapted.contains("PrivateKey = aGVsbG8taGVsbG8taGVsbG8taGVsbG8taGVsbG8tMTI=\n"));
    assert!(adapted.contains("SNI"));
}

#[test]
fn wireguard_keeps_enrolled_port_for_masque_only_ports() {
    for port in [443, 8443, 4443, 8095] {
        let adapted =
            adapt_wireguard_config(WIREGUARD, &settings(json!({ "endpoint_port": port }))).unwrap();
        assert!(
            adapted.contains("\nEndpoint = engage.cloudflareclient.com:2408\n"),
            "{port}"
        );
    }
}

#[test]
fn wireguard_ipv4_only_drops_ipv6_routes() {
    let adapted = adapt_wireguard_config(
        WIREGUARD,
        &settings(json!({"ip_policy": "ipv4Only", "mtu": 9000, "endpoint_port": 500})),
    )
    .unwrap();
    assert!(adapted.contains("\nAddress = 172.16.0.2/32\n"));
    assert!(adapted.contains("\nAllowedIPs = 0.0.0.0/0\n"));
    assert!(adapted.contains("\nDNS = 1.1.1.1\n"));
    assert!(adapted.contains("\nMTU = 1500\n"));
    let v6_endpoint = WIREGUARD.replace(
        "engage.cloudflareclient.com:2408",
        "[2606:4700:d0::a29f:c001]:2408",
    );
    let adapted =
        adapt_wireguard_config(&v6_endpoint, &settings(json!({"endpoint_port": 1701}))).unwrap();
    assert!(adapted.contains("\nEndpoint = [2606:4700:d0::a29f:c001]:1701\n"));
}

#[test]
fn wireguard_rejects_malformed_input() {
    let settings = settings(json!({}));
    assert_eq!(
        adapt_wireguard_config("", &settings).unwrap_err(),
        ExportError::InvalidWireguard
    );
    assert_eq!(
        adapt_wireguard_config("[Peer]\nPublicKey = x\n", &settings).unwrap_err(),
        ExportError::InvalidWireguard
    );
}

#[test]
fn export_kinds_have_stable_codes() {
    assert_eq!(
        ClientExportKind::from_code(1),
        Some(ClientExportKind::StashYaml)
    );
    assert_eq!(
        ClientExportKind::from_code(2),
        Some(ClientExportKind::ShadowrocketLink)
    );
    assert_eq!(
        ClientExportKind::from_code(3),
        Some(ClientExportKind::HiddifyLink)
    );
    assert_eq!(ClientExportKind::from_code(0), None);
    assert_eq!(ClientExportKind::from_code(4), None);
}
