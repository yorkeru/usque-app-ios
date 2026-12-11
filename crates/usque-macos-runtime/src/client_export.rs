//! Configuration exports for third-party clients (Stash, Shadowrocket,
//! Hiddify, WireGuard). Builds signed without the Network Extension
//! entitlement cannot run the built-in tunnel, so these exports carry the
//! app's current endpoint, SNI, MTU, DNS and address-family choices to
//! another client instead.
//!
//! Every value returned here contains private key material. It is built in
//! zeroizing buffers, is never logged, and errors never echo their input.
use serde::Deserialize;
use serde_json::{Map, Value};
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};
use zeroize::Zeroizing;

/// Default display name for exported nodes.
pub const EXPORT_NODE_NAME: &str = "Usque-ios WARP MASQUE";
const MAX_PROFILE_BYTES: usize = 64 * 1024;
const MAX_IDENTITY_BYTES: usize = 32 * 1024;
/// WARP WireGuard UDP ports that are also MASQUE ports. Only these carry
/// over from the app's MASQUE port; any other port (443 in particular) is
/// not a WARP WireGuard port, so the enrolled default is kept.
pub const SHARED_WIREGUARD_PORTS: &[u16] = &[500, 1701, 2408, 4500];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ClientExportKind {
    /// Stash YAML with one `type: masque` proxy (stash.wiki proxy-types#masque).
    StashYaml,
    /// `masque://host:port?publicKey=…&privateKey=…` for Shadowrocket 2.2.90+.
    ShadowrocketLink,
    /// MahsaNG-shaped `masque://<key>@host:port?…` link read by Hiddify v5.
    HiddifyLink,
}

impl ClientExportKind {
    pub fn from_code(code: u32) -> Option<Self> {
        match code {
            1 => Some(Self::StashYaml),
            2 => Some(Self::ShadowrocketLink),
            3 => Some(Self::HiddifyLink),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ExportError {
    InvalidProfile,
    InvalidIdentity,
    InvalidWireguard,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ExportTransport {
    Automatic,
    Http3,
    Http2,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ExportIpPolicy {
    Automatic,
    PreferIpv4,
    PreferIpv6,
    Ipv4Only,
    Ipv6Only,
}

/// The subset of the app's flat iOS profile that third-party clients can use.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ExportSettings {
    pub endpoint_v4: Option<Ipv4Addr>,
    pub endpoint_v6: Option<Ipv6Addr>,
    pub port: u16,
    pub sni: Option<String>,
    pub mtu: u16,
    pub dns_v4: Option<Ipv4Addr>,
    pub dns_v6: Option<Ipv6Addr>,
    pub transport: ExportTransport,
    pub ip_policy: ExportIpPolicy,
}

impl ExportSettings {
    /// IPv6 tunnel addresses, IPv6 DNS and `::/0` are dropped only for
    /// IPv4-only; every other policy keeps a dual-stack tunnel.
    pub fn tunnel_ipv6(&self) -> bool {
        self.ip_policy != ExportIpPolicy::Ipv4Only
    }

    /// The MASQUE server the app's IP policy would try first.
    pub fn server(&self) -> Result<IpAddr, ExportError> {
        let prefer_v6 = matches!(
            self.ip_policy,
            ExportIpPolicy::PreferIpv6 | ExportIpPolicy::Ipv6Only
        );
        let v4 = self.endpoint_v4.map(IpAddr::V4);
        let v6 = self.endpoint_v6.map(IpAddr::V6);
        let chosen = match self.ip_policy {
            ExportIpPolicy::Ipv4Only => v4,
            ExportIpPolicy::Ipv6Only => v6,
            _ if prefer_v6 => v6.or(v4),
            _ => v4.or(v6),
        };
        chosen.ok_or(ExportError::InvalidProfile)
    }

    pub fn dns_servers(&self) -> Vec<IpAddr> {
        let mut servers = Vec::with_capacity(2);
        if let Some(v4) = self.dns_v4 {
            servers.push(IpAddr::V4(v4));
        }
        if self.tunnel_ipv6()
            && let Some(v6) = self.dns_v6
        {
            servers.push(IpAddr::V6(v6));
        }
        if servers.is_empty() {
            servers.push(IpAddr::V4(Ipv4Addr::new(1, 1, 1, 1)));
        }
        servers
    }
}

fn optional_ip<T: std::str::FromStr>(
    object: &Map<String, Value>,
    key: &str,
) -> Result<Option<T>, ExportError> {
    match object.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::String(text)) if text.trim().is_empty() => Ok(None),
        Some(Value::String(text)) => text
            .trim()
            .parse::<T>()
            .map(Some)
            .map_err(|_| ExportError::InvalidProfile),
        Some(_) => Err(ExportError::InvalidProfile),
    }
}

/// A server name safe to place in YAML scalars and URL query values.
fn valid_server_name(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= 253
        && !name.starts_with(['.', '-'])
        && !name.ends_with(['.', '-'])
        && name
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'.' || byte == b'-')
}

/// Parse the flat Flutter profile map (the same one the Packet Tunnel uses).
pub fn settings_from_flutter_profile(profile_json: &[u8]) -> Result<ExportSettings, ExportError> {
    if profile_json.is_empty() || profile_json.len() > MAX_PROFILE_BYTES {
        return Err(ExportError::InvalidProfile);
    }
    let value: Value =
        serde_json::from_slice(profile_json).map_err(|_| ExportError::InvalidProfile)?;
    let object = value.as_object().ok_or(ExportError::InvalidProfile)?;
    let endpoint_v4 = optional_ip::<Ipv4Addr>(object, "endpoint_v4")?;
    let endpoint_v6 = optional_ip::<Ipv6Addr>(object, "endpoint_v6")?;
    if endpoint_v4.is_none() && endpoint_v6.is_none() {
        return Err(ExportError::InvalidProfile);
    }
    let port = object
        .get("endpoint_port")
        .and_then(Value::as_u64)
        .and_then(|port| u16::try_from(port).ok())
        .filter(|port| *port != 0)
        .ok_or(ExportError::InvalidProfile)?;
    let sni = match object.get("sni") {
        None | Some(Value::Null) => None,
        Some(Value::String(text)) if text.trim().is_empty() => None,
        Some(Value::String(text)) => {
            let name = text.trim().to_ascii_lowercase();
            if !valid_server_name(&name) {
                return Err(ExportError::InvalidProfile);
            }
            Some(name)
        }
        Some(_) => return Err(ExportError::InvalidProfile),
    };
    let mtu = object
        .get("mtu")
        .and_then(Value::as_u64)
        .and_then(|mtu| u16::try_from(mtu).ok())
        .filter(|mtu| (1280..=9000).contains(mtu))
        .unwrap_or(1280);
    let transport = match object.get("transport").and_then(Value::as_str) {
        Some("http3") => ExportTransport::Http3,
        Some("http2") => ExportTransport::Http2,
        _ => ExportTransport::Automatic,
    };
    let ip_policy = match object.get("ip_policy").and_then(Value::as_str) {
        Some("preferIpv4") => ExportIpPolicy::PreferIpv4,
        Some("preferIpv6") => ExportIpPolicy::PreferIpv6,
        Some("ipv4Only") => ExportIpPolicy::Ipv4Only,
        Some("ipv6Only") => ExportIpPolicy::Ipv6Only,
        _ => ExportIpPolicy::Automatic,
    };
    let settings = ExportSettings {
        endpoint_v4,
        endpoint_v6,
        port,
        sni,
        mtu,
        dns_v4: optional_ip::<Ipv4Addr>(object, "dns_v4")?,
        dns_v6: optional_ip::<Ipv6Addr>(object, "dns_v6")?,
        transport,
        ip_policy,
    };
    settings.server()?;
    Ok(settings)
}

#[derive(Deserialize)]
struct PortableIdentity {
    private_key: Zeroizing<String>,
    endpoint_pub_key: Zeroizing<String>,
    ipv4: String,
    ipv6: String,
}

struct ExportIdentity {
    /// Base64 SEC1 DER of the device's P-256 key.
    private_key: Zeroizing<String>,
    /// Base64 SPKI DER of the endpoint's P-256 key.
    endpoint_public_key: String,
    ipv4: Ipv4Addr,
    ipv6: Option<Ipv6Addr>,
}

fn is_base64(text: &str) -> bool {
    !text.is_empty()
        && text.len().is_multiple_of(4)
        && text
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'+' | b'/' | b'='))
}

fn pem_body(pem: &str) -> String {
    pem.lines()
        .map(str::trim)
        .filter(|line| !line.is_empty() && !line.starts_with("-----"))
        .collect()
}

fn export_identity(identity_json: &[u8]) -> Result<ExportIdentity, ExportError> {
    if identity_json.is_empty() || identity_json.len() > MAX_IDENTITY_BYTES {
        return Err(ExportError::InvalidIdentity);
    }
    let text = std::str::from_utf8(identity_json).map_err(|_| ExportError::InvalidIdentity)?;
    // Full validation (key parses, pin parses, Consumer metadata) first.
    let parsed =
        usque_core::parse_manual_warp_secret(text).map_err(|_| ExportError::InvalidIdentity)?;
    if !matches!(parsed.provider(), usque_core::IdentityProvider::Consumer) {
        return Err(ExportError::InvalidIdentity);
    }
    drop(parsed);
    let portable: PortableIdentity =
        serde_json::from_str(text.trim()).map_err(|_| ExportError::InvalidIdentity)?;
    let private_key = Zeroizing::new(portable.private_key.trim().to_owned());
    let endpoint_public_key = pem_body(&portable.endpoint_pub_key);
    if !is_base64(&private_key) || !is_base64(&endpoint_public_key) {
        return Err(ExportError::InvalidIdentity);
    }
    let ipv4 = portable
        .ipv4
        .trim()
        .parse()
        .map_err(|_| ExportError::InvalidIdentity)?;
    let ipv6 = match portable.ipv6.trim() {
        "" => None,
        value => Some(value.parse().map_err(|_| ExportError::InvalidIdentity)?),
    };
    Ok(ExportIdentity {
        private_key,
        endpoint_public_key,
        ipv4,
        ipv6,
    })
}

/// Percent-encode like JavaScript `encodeURIComponent`.
fn encode_component(value: &str, keep_commas: bool) -> String {
    let mut out = String::with_capacity(value.len() * 3);
    for byte in value.bytes() {
        if byte.is_ascii_alphanumeric()
            || matches!(
                byte,
                b'-' | b'_' | b'.' | b'~' | b'!' | b'*' | b'\'' | b'(' | b')'
            )
            || (keep_commas && byte == b',')
        {
            out.push(char::from(byte));
        } else {
            out.push_str(&format!("%{byte:02X}"));
        }
    }
    out
}

fn host_for_url(address: IpAddr) -> String {
    match address {
        IpAddr::V4(v4) => v4.to_string(),
        IpAddr::V6(v6) => format!("[{v6}]"),
    }
}

/// Build one third-party client configuration from the stored identity and
/// the app's current profile settings.
pub fn masque_client_config(
    identity_json: &[u8],
    settings: &ExportSettings,
    kind: ClientExportKind,
) -> Result<Zeroizing<String>, ExportError> {
    let identity = export_identity(identity_json)?;
    let server = settings.server()?;
    match kind {
        ClientExportKind::StashYaml => Ok(stash_yaml(&identity, settings, server)),
        ClientExportKind::ShadowrocketLink => Ok(shadowrocket_link(&identity, settings, server)),
        ClientExportKind::HiddifyLink => Ok(hiddify_link(&identity, settings, server)),
    }
}

fn stash_yaml(
    identity: &ExportIdentity,
    settings: &ExportSettings,
    server: IpAddr,
) -> Zeroizing<String> {
    let network = match settings.transport {
        ExportTransport::Http2 => "h2",
        // Stash supports h3 or h2 only; Automatic maps to Stash's default h3.
        ExportTransport::Http3 | ExportTransport::Automatic => "h3",
    };
    let dns = settings
        .dns_servers()
        .iter()
        .map(|server| format!("'{server}'"))
        .collect::<Vec<_>>()
        .join(", ");
    let mut yaml = Zeroizing::new(String::with_capacity(2048));
    yaml.push_str("# Usque-ios export for Stash (iOS/tvOS 3.6+, macOS 4.3+).\n");
    yaml.push_str("# Follows the app's endpoint, port, SNI, MTU, DNS, transport and IP policy.\n");
    yaml.push_str("# Contains a private key. Do not share this file.\n");
    yaml.push_str("# To merge into an existing profile, copy the item under `proxies`.\n");
    yaml.push_str("proxies:\n");
    yaml.push_str(&format!("  - name: '{EXPORT_NODE_NAME}'\n"));
    yaml.push_str("    type: masque\n");
    yaml.push_str(&format!("    server: '{server}'\n"));
    yaml.push_str(&format!("    port: {}\n", settings.port));
    yaml.push_str("    private-key: '");
    yaml.push_str(&identity.private_key);
    yaml.push_str("'\n");
    yaml.push_str(&format!(
        "    public-key: '{}'\n",
        identity.endpoint_public_key
    ));
    yaml.push_str(&format!("    ip: '{}/32'\n", identity.ipv4));
    if settings.tunnel_ipv6()
        && let Some(v6) = identity.ipv6
    {
        yaml.push_str(&format!("    ipv6: '{v6}/128'\n"));
    }
    yaml.push_str(&format!("    dns: [{dns}]\n"));
    yaml.push_str(&format!("    network: {network}\n"));
    if let Some(sni) = &settings.sni {
        yaml.push_str(&format!("    sni: '{sni}'\n"));
    }
    // Stash accepts 1280-1500 and defaults to 1280.
    if (1280..=1500).contains(&settings.mtu) {
        yaml.push_str(&format!("    mtu: {}\n", settings.mtu));
    }
    yaml.push_str("proxy-groups:\n");
    yaml.push_str("  - name: 'PROXY'\n");
    yaml.push_str("    type: select\n");
    yaml.push_str(&format!("    proxies: ['{EXPORT_NODE_NAME}', DIRECT]\n"));
    yaml.push_str("rules:\n");
    yaml.push_str("  - MATCH,PROXY\n");
    yaml
}

/// Field names follow the Shadowrocket links produced by
/// byJoey/warp-masque-actions, masque-converter.pages.dev and
/// DarknessShade/Masque-Generator. `h2=1` selects HTTP/2; without it the link
/// uses HTTP/3.
fn shadowrocket_link(
    identity: &ExportIdentity,
    settings: &ExportSettings,
    server: IpAddr,
) -> Zeroizing<String> {
    let dns = settings
        .dns_servers()
        .iter()
        .map(ToString::to_string)
        .collect::<Vec<_>>()
        .join(",");
    let mut link = Zeroizing::new(String::with_capacity(1024));
    link.push_str("masque://");
    link.push_str(&host_for_url(server));
    link.push_str(&format!(":{}?publicKey=", settings.port));
    link.push_str(&encode_component(&identity.endpoint_public_key, false));
    link.push_str("&privateKey=");
    let private_key = Zeroizing::new(encode_component(&identity.private_key, false));
    link.push_str(&private_key);
    link.push_str(&format!("&ip={}", identity.ipv4));
    link.push_str("&dns=");
    link.push_str(&encode_component(&dns, true));
    link.push_str("&udp=1&flag=CDN");
    if let Some(sni) = &settings.sni {
        link.push_str("&sni=");
        link.push_str(&encode_component(sni, false));
    }
    if settings.transport == ExportTransport::Http2 {
        link.push_str("&h2=1");
    }
    link.push('#');
    link.push_str(&encode_component(EXPORT_NODE_NAME, false));
    link
}

/// The MahsaNG link shape Hiddify's ray2sing reads: the device key before
/// `@`, then `transport`, `address`, `mtu`, `sni`, `insecure`, `scanner`.
/// `insecure=0` keeps certificate pinning on (ray2sing defaults key links to
/// insecure); `scanner=0` keeps the app's endpoint instead of scanning.
fn hiddify_link(
    identity: &ExportIdentity,
    settings: &ExportSettings,
    server: IpAddr,
) -> Zeroizing<String> {
    let transport = match settings.transport {
        ExportTransport::Automatic => "auto",
        ExportTransport::Http3 => "h3",
        ExportTransport::Http2 => "h2",
    };
    let mut address = format!("{}/32", identity.ipv4);
    if settings.tunnel_ipv6()
        && let Some(v6) = identity.ipv6
    {
        address.push_str(&format!(",{v6}/128"));
    }
    let mut link = Zeroizing::new(String::with_capacity(1024));
    link.push_str("masque://");
    let private_key = Zeroizing::new(encode_component(&identity.private_key, false));
    link.push_str(&private_key);
    link.push('@');
    link.push_str(&host_for_url(server));
    link.push_str(&format!(":{}?transport={transport}", settings.port));
    link.push_str("&address=");
    link.push_str(&encode_component(&address, true));
    link.push_str(&format!("&mtu={}", settings.mtu));
    if let Some(sni) = &settings.sni {
        link.push_str("&sni=");
        link.push_str(&encode_component(sni, false));
    }
    link.push_str("&insecure=0&scanner=0#");
    link.push_str(&encode_component(EXPORT_NODE_NAME, false));
    link
}

fn replace_endpoint_port(endpoint: &str, port: u16) -> Option<String> {
    let endpoint = endpoint.trim();
    let (host, current) = endpoint.rsplit_once(':')?;
    current.parse::<u16>().ok()?;
    if host.is_empty() || (host.contains(':') && !(host.starts_with('[') && host.ends_with(']'))) {
        return None;
    }
    Some(format!("{host}:{port}"))
}

/// Apply the app's settings that WireGuard can honor to a wg-quick
/// configuration from WARP WireGuard enrollment: MTU (1280-1500), DNS, the
/// IPv4-only policy, and the endpoint port when it is one of
/// [`SHARED_WIREGUARD_PORTS`]. The endpoint host stays the enrolled WARP
/// WireGuard endpoint: the app's MASQUE endpoints do not speak WireGuard.
pub fn adapt_wireguard_config(
    configuration: &str,
    settings: &ExportSettings,
) -> Result<Zeroizing<String>, ExportError> {
    if configuration.is_empty() || configuration.len() > 16 * 1024 {
        return Err(ExportError::InvalidWireguard);
    }
    let ipv6 = settings.tunnel_ipv6();
    let dns = settings
        .dns_servers()
        .iter()
        .map(ToString::to_string)
        .collect::<Vec<_>>()
        .join(", ");
    let mtu = settings.mtu.clamp(1280, 1500);
    let port = SHARED_WIREGUARD_PORTS
        .contains(&settings.port)
        .then_some(settings.port);
    let mut output = Zeroizing::new(String::with_capacity(configuration.len() + 256));
    output.push_str("# Usque-ios WireGuard export (separate WARP WireGuard device).\n");
    output.push_str(
        "# Applied from the app: MTU, DNS, IPv4-only policy, endpoint port 500/1701/2408/4500.\n",
    );
    output.push_str(
        "# Not applicable to WireGuard: SNI, HTTP/3 or HTTP/2, MASQUE endpoints and options.\n",
    );
    let mut saw_interface = false;
    let mut saw_endpoint = false;
    for line in configuration.lines() {
        let Some((key, value)) = line.split_once('=') else {
            output.push_str(line);
            output.push('\n');
            if line.trim() == "[Interface]" {
                saw_interface = true;
            }
            continue;
        };
        let key = key.trim();
        let value = value.trim();
        match key {
            "MTU" => output.push_str(&format!("MTU = {mtu}")),
            "DNS" => output.push_str(&format!("DNS = {dns}")),
            "Address" | "AllowedIPs" if !ipv6 => {
                let kept = value
                    .split(',')
                    .map(str::trim)
                    .filter(|entry| !entry.is_empty() && !entry.contains(':'))
                    .collect::<Vec<_>>();
                if kept.is_empty() {
                    return Err(ExportError::InvalidWireguard);
                }
                output.push_str(&format!("{key} = {}", kept.join(", ")));
            }
            "Endpoint" => {
                saw_endpoint = true;
                match port {
                    Some(port) => {
                        let updated = replace_endpoint_port(value, port)
                            .ok_or(ExportError::InvalidWireguard)?;
                        output.push_str(&format!("Endpoint = {updated}"));
                    }
                    None => output.push_str(line),
                }
            }
            _ => output.push_str(line),
        }
        output.push('\n');
    }
    if !saw_interface || !saw_endpoint {
        return Err(ExportError::InvalidWireguard);
    }
    Ok(output)
}

#[cfg(test)]
#[path = "client_export_tests.rs"]
mod tests;
