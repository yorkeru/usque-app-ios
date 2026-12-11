//! Narrow C boundary used by native providers. Native callers authenticate XPC
//! peers before submitting secrets. All native memory is copied immediately.
use crate::{
    Controller,
    backend::{
        DataPlaneBackend, MAX_PACKET_BYTES, PacketEndpoint, PlatformAdapter, PlatformRequest,
        SessionPacket,
    },
    credential_rpc::{
        CredentialRequest, CredentialResponse, CredentialTransport, RpcCredentialBroker,
    },
    credentials::{CredentialBroker, UnavailableCredentialBroker},
    ios_profile::{IosProfileError, session_configuration_with_stage},
    policy::PolicyEvaluator,
    protocol::*,
};
use bytes::Bytes;
use serde::{Deserialize, Serialize};
use std::{
    ffi::c_void,
    ptr,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
};
use usque_core::{ConsumerRegistrationClient, RegistrationOptions};
use usque_transport::GeoRoute;
use zeroize::{Zeroize, Zeroizing};

#[repr(C)]
pub struct Buffer {
    pub data: *mut u8,
    pub len: usize,
}
impl Default for Buffer {
    fn default() -> Self {
        Self {
            data: ptr::null_mut(),
            len: 0,
        }
    }
}
pub type PlatformCallback = unsafe extern "C" fn(*mut c_void, *const u8, usize) -> i32;
pub type CredentialCallback =
    unsafe extern "C" fn(*mut c_void, *const u8, usize, *mut u8, usize, *mut usize) -> i32;
struct CallbackLifetime {
    active: AtomicBool,
    guard: Mutex<()>,
}
struct CallbackCredentialTransport {
    callback: CredentialCallback,
    context: usize,
    lifetime: Arc<CallbackLifetime>,
}
impl CredentialTransport for CallbackCredentialTransport {
    fn exchange(&self, request: &CredentialRequest) -> Result<CredentialResponse, String> {
        let _guard = self
            .lifetime
            .guard
            .lock()
            .map_err(|_| "credential_callback_unavailable")?;
        if !self.lifetime.active.load(Ordering::Acquire) {
            return Err("credential_callback_closed".into());
        }
        let encoded = zeroize::Zeroizing::new(
            serde_json::to_vec(request).map_err(|_| "invalid_credential_request")?,
        );
        let mut response = zeroize::Zeroizing::new(vec![0u8; MAX_CONTROL_BYTES]);
        let mut response_len = 0usize;
        // SAFETY: Context/callback remain valid until destroy, which serializes
        // with this guard to prevent a late detached lease-release callback.
        let status = unsafe {
            (self.callback)(
                self.context as *mut c_void,
                encoded.as_ptr(),
                encoded.len(),
                response.as_mut_ptr(),
                response.len(),
                &mut response_len,
            )
        };
        if status != 0 || response_len == 0 || response_len > response.len() {
            return Err("credential_callback_failed".into());
        }
        serde_json::from_slice(&response[..response_len])
            .map_err(|_| "invalid_credential_response".into())
    }
}
struct CallbackAdapter {
    callback: PlatformCallback,
    context: usize,
}
// SAFETY: The C ABI requires a context whose lifetime spans the handle and a
// callback that is safe on concurrent provider workers. The integer is never
// dereferenced by Rust; the caller retains ownership of the opaque context.
unsafe impl Send for CallbackAdapter {}
// SAFETY: Same callback contract as Send. Rust only passes the opaque context.
unsafe impl Sync for CallbackAdapter {}
impl PlatformAdapter for CallbackAdapter {
    fn request(&self, request: &PlatformRequest) -> Result<(), String> {
        let bytes = serde_json::to_vec(request).map_err(|_| "platform_request_invalid")?;
        // SAFETY: Callback and context are valid per runtime_create contract;
        // the borrowed request allocation outlives the synchronous invocation.
        let result =
            unsafe { (self.callback)(self.context as *mut c_void, bytes.as_ptr(), bytes.len()) };
        if result == 0 {
            Ok(())
        } else {
            Err("native_platform_action_rejected".into())
        }
    }
}
pub struct RuntimeHandle {
    controller: Controller,
    packets: Mutex<PacketEndpoint>,
    _runtime: tokio::runtime::Runtime,
    callback_lifetime: Arc<CallbackLifetime>,
}
impl Drop for RuntimeHandle {
    fn drop(&mut self) {
        let _guard = self
            .callback_lifetime
            .guard
            .lock()
            .unwrap_or_else(|error| error.into_inner());
        self.callback_lifetime
            .active
            .store(false, Ordering::Release);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn usque_macos_protocol_version() -> u32 {
    PROTOCOL_VERSION
}

/// Register a Consumer WARP identity for iOS. The returned buffer contains a
/// portable secret and must be written to the shared Keychain by the caller.
/// Zero Trust and all non-Consumer identity paths are intentionally excluded.
///
/// # Safety
/// `request` must point to `request_len` readable bytes and `out` to a writable
/// buffer descriptor. The caller must zero the input and free the output.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn usque_macos_register_ios_consumer_identity(
    request: *const u8,
    request_len: usize,
    out: *mut Buffer,
) -> i32 {
    const MAX_REGISTRATION_REQUEST_BYTES: usize = 8 * 1024;
    const MAX_IDENTITY_BYTES: usize = 32 * 1024;
    // SAFETY: the caller guarantees `request` points to `request_len` readable
    // bytes for this call; `bytes` rejects null pointers and oversized lengths.
    let Some(request_bytes) =
        (unsafe { bytes(request, request_len, MAX_REGISTRATION_REQUEST_BYTES) })
    else {
        return -1;
    };
    let Ok(mut request) = serde_json::from_slice::<IosRegistrationRequest>(request_bytes) else {
        return -1;
    };
    if !request.terms_accepted {
        return -2;
    }
    if request.locale.trim().is_empty() || request.locale.chars().count() > 32 {
        return -1;
    }
    let license = request.license_key.take().map(Zeroizing::new);
    let method = request.method.as_str();
    if method != "register" && method != "registerWithLicense" {
        return -3;
    }
    if (method == "registerWithLicense") != license.is_some() {
        return -1;
    }
    let Ok(runtime) = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
    else {
        return -4;
    };
    let Ok(client) = ConsumerRegistrationClient::new() else {
        return -4;
    };
    let options = RegistrationOptions {
        terms_accepted: true,
        model: "iOS".to_owned(),
        device_name: None,
        locale: request.locale,
    };
    let identity = match license.as_deref() {
        Some(key) => runtime.block_on(client.register_with_license(&options, key.as_str())),
        None => runtime.block_on(client.register(&options)),
    };
    let Ok(identity) = identity else {
        return -5;
    };
    let Ok(secret) = identity.to_portable_secret_json() else {
        return -5;
    };
    if secret.len() > MAX_IDENTITY_BYTES {
        return -5;
    }
    // SAFETY: `out` is supplied by the native caller under this function's ABI.
    unsafe { output(out, secret.as_bytes().to_vec()) }
}

/// Enroll a fresh WARP WireGuard device over the host network and return a
/// wg-quick configuration for import into another WireGuard client. This is
/// independent of the stored identity and the Network Extension.
///
/// # Safety
/// `out` must point to a writable buffer descriptor. The caller must zero and
/// free the output with `usque_macos_buffer_free`.
#[cfg(feature = "wireguard")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn usque_macos_generate_warp_wireguard_config(out: *mut Buffer) -> i32 {
    if out.is_null() {
        return -1;
    }
    let Ok(runtime) = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
    else {
        return -4;
    };
    let cancel = tokio_util::sync::CancellationToken::new();
    let secrets = runtime.block_on(usque_transport::warp_wireguard::generate_standalone_config(
        &cancel,
    ));
    let Ok(secrets) = secrets else {
        return -5;
    };
    let configuration = Zeroizing::new(secrets.configuration.clone());
    if configuration.is_empty() || configuration.len() > 16 * 1024 {
        return -5;
    }
    // SAFETY: `out` is non-null and supplied by the native caller under this
    // function's ABI.
    unsafe { output(out, configuration.as_bytes().to_vec()) }
}

/// Enroll a fresh WARP WireGuard device and return its wg-quick configuration
/// adjusted to the app's profile where WireGuard can follow it (MTU, DNS,
/// IPv4-only policy, endpoint port 500/1701/2408/4500). SNI, HTTP version and
/// MASQUE endpoints do not apply to WireGuard and are left out.
///
/// # Safety
/// `profile` must point to `profile_len` readable bytes and `out` to a
/// writable buffer descriptor. The caller zeroes and frees the output.
#[cfg(feature = "wireguard")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn usque_macos_generate_warp_wireguard_config_for_profile(
    profile: *const u8,
    profile_len: usize,
    out: *mut Buffer,
) -> i32 {
    if out.is_null() {
        return -1;
    }
    // SAFETY: the caller guarantees `profile` points to `profile_len` readable
    // bytes for this call; `bytes` rejects null pointers and oversized lengths.
    let Some(profile) = (unsafe { bytes(profile, profile_len, 64 * 1024) }) else {
        return -1;
    };
    let Ok(settings) = crate::client_export::settings_from_flutter_profile(profile) else {
        return -2;
    };
    let Ok(runtime) = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
    else {
        return -4;
    };
    let cancel = tokio_util::sync::CancellationToken::new();
    let Ok(secrets) = runtime.block_on(
        usque_transport::warp_wireguard::generate_standalone_config(&cancel),
    ) else {
        return -5;
    };
    let base = Zeroizing::new(secrets.configuration.clone());
    let Ok(configuration) = crate::client_export::adapt_wireguard_config(&base, &settings) else {
        return -5;
    };
    if configuration.is_empty() || configuration.len() > 16 * 1024 {
        return -5;
    }
    // SAFETY: `out` is non-null and supplied by the native caller under this
    // function's ABI.
    unsafe { output(out, configuration.as_bytes().to_vec()) }
}

/// Build a third-party MASQUE client configuration (1 = Stash YAML,
/// 2 = Shadowrocket masque:// link, 3 = Hiddify masque:// link) from a stored
/// portable identity and the flat profile. Never logs or echoes input.
///
/// # Safety
/// `identity` and `profile` must point to their readable byte ranges for this
/// call only; `out` must be a writable buffer descriptor. The caller zeroes
/// the identity input and zeroes and frees the output.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn usque_macos_export_masque_client_config(
    identity: *const u8,
    identity_len: usize,
    profile: *const u8,
    profile_len: usize,
    kind: u32,
    out: *mut Buffer,
) -> i32 {
    if out.is_null() {
        return -1;
    }
    let Some(kind) = crate::client_export::ClientExportKind::from_code(kind) else {
        return -1;
    };
    // SAFETY: the caller guarantees readable bounded input for this call.
    let Some(identity) = (unsafe { bytes(identity, identity_len, 32 * 1024) }) else {
        return -3;
    };
    // SAFETY: the caller guarantees readable bounded input for this call.
    let Some(profile) = (unsafe { bytes(profile, profile_len, 64 * 1024) }) else {
        return -2;
    };
    let Ok(settings) = crate::client_export::settings_from_flutter_profile(profile) else {
        return -2;
    };
    let configuration = match crate::client_export::masque_client_config(identity, &settings, kind)
    {
        Ok(configuration) => configuration,
        Err(crate::client_export::ExportError::InvalidProfile) => return -2,
        Err(_) => return -3,
    };
    // SAFETY: `out` is non-null and supplied by the native caller.
    unsafe { output(out, configuration.as_bytes().to_vec()) }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct IosRegistrationRequest {
    method: String,
    locale: String,
    terms_accepted: bool,
    license_key: Option<String>,
}

/// Validate a portable WARP identity without returning or logging its contents.
///
/// # Safety
/// `identity` must point to `identity_len` readable bytes for this call only.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn usque_macos_validate_warp_identity(
    identity: *const u8,
    identity_len: usize,
) -> i32 {
    // SAFETY: the caller guarantees `identity` points to `identity_len` readable
    // bytes for this call; `bytes` rejects null pointers and oversized lengths.
    let Some(bytes) = (unsafe { bytes(identity, identity_len, 32 * 1024) }) else {
        return -1;
    };
    let Ok(value) = std::str::from_utf8(bytes) else {
        return -1;
    };
    if usque_core::parse_manual_warp_secret(value).is_ok() {
        0
    } else {
        -2
    }
}

/// Convert a flat Flutter profile to a validated nested Packet Tunnel
/// SessionConfiguration JSON document. Unsupported platform features fail
/// closed instead of being dropped during conversion.
///
/// # Safety
/// `profile` and `geo_cache_dir` must point to their respective readable byte
/// ranges; `out` must point to a writable buffer descriptor. The caller owns
/// and must release the returned buffer with `usque_macos_buffer_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn usque_macos_ios_session_configuration_json(
    profile: *const u8,
    profile_len: usize,
    geo_cache_dir: *const u8,
    geo_cache_dir_len: usize,
    out: *mut Buffer,
) -> i32 {
    // SAFETY: the caller guarantees `profile` points to `profile_len` readable
    // bytes for this call; `bytes` rejects null pointers and oversized lengths.
    let Some(profile) = (unsafe { bytes(profile, profile_len, 64 * 1024) }) else {
        return -1;
    };
    // SAFETY: the caller guarantees `geo_cache_dir` points to
    // `geo_cache_dir_len` readable bytes; `bytes` rejects null and oversized input.
    let Some(cache_path) = (unsafe { bytes(geo_cache_dir, geo_cache_dir_len, 4096) }) else {
        return -1;
    };
    let Ok(cache_path) = std::str::from_utf8(cache_path) else {
        return -1;
    };
    let configuration = match session_configuration_with_stage(profile, cache_path) {
        Ok(configuration) => configuration,
        Err((error, stage)) => {
            // On rejection `out` carries only the fixed name of the failing
            // validation stage, never profile values; the caller frees it.
            // SAFETY: `out` is supplied by the native caller under this ABI.
            unsafe { json_output(out, &serde_json::json!({ "rejected_stage": stage })) };
            return match error {
                IosProfileError::Invalid => -1,
                IosProfileError::Unsupported => -2,
                IosProfileError::Serialization => -3,
            };
        }
    };
    if configuration.len() > 256 * 1024 {
        return -3;
    }
    // SAFETY: `out` is supplied by the native caller under this function's ABI.
    unsafe { output(out, configuration) }
}

/// Create a provider-owned runtime. A missing callback returns null.
///
/// # Safety
/// `context` must remain valid until destroy returns. Callback must accept calls
/// on Rust worker threads, complete OS operations before returning, and return
/// nonzero for unavailable/unverified protection. It must not call destroy or
/// await another operation on this same handle from inside a callback.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn usque_macos_runtime_create(
    callback: Option<PlatformCallback>,
    context: *mut c_void,
) -> *mut RuntimeHandle {
    create_runtime(callback, None, context)
}
/// Create a runtime with an authenticated, bounded credential RPC callback.
///
/// # Safety
/// Same context lifetime contract as runtime_create. Credential callback writes
/// at most response_capacity bytes and sets response_len, enforces a deadline,
/// and never retains input or output pointers after returning.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn usque_macos_runtime_create_with_broker(
    callback: Option<PlatformCallback>,
    credential: Option<CredentialCallback>,
    context: *mut c_void,
) -> *mut RuntimeHandle {
    if credential.is_none() {
        return ptr::null_mut();
    }
    create_runtime(callback, credential, context)
}
fn create_runtime(
    callback: Option<PlatformCallback>,
    credential: Option<CredentialCallback>,
    context: *mut c_void,
) -> *mut RuntimeHandle {
    let Some(callback) = callback else {
        return ptr::null_mut();
    };
    let Ok(runtime) = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
    else {
        return ptr::null_mut();
    };
    let adapter: Arc<dyn PlatformAdapter> = Arc::new(CallbackAdapter {
        callback,
        context: context as usize,
    });
    let callback_lifetime = Arc::new(CallbackLifetime {
        active: AtomicBool::new(true),
        guard: Mutex::new(()),
    });
    let broker: Arc<dyn CredentialBroker> = match credential {
        Some(callback) => Arc::new(RpcCredentialBroker::new(Arc::new(
            CallbackCredentialTransport {
                callback,
                context: context as usize,
                lifetime: callback_lifetime.clone(),
            },
        ))),
        None => Arc::new(UnavailableCredentialBroker),
    };
    let (backend, packets) = DataPlaneBackend::new(adapter, broker);
    let controller = {
        let _guard = runtime.enter();
        Controller::spawn(Box::new(backend), 8)
    };
    Box::into_raw(Box::new(RuntimeHandle {
        controller,
        packets: Mutex::new(packets),
        _runtime: runtime,
        callback_lifetime,
    }))
}

unsafe fn bytes<'a>(data: *const u8, len: usize, maximum: usize) -> Option<&'a [u8]> {
    if data.is_null() || len == 0 || len > maximum {
        return None;
    }
    // SAFETY: Caller guarantees one readable allocation of at least len bytes.
    Some(unsafe { std::slice::from_raw_parts(data, len) })
}
unsafe fn output(out: *mut Buffer, bytes: Vec<u8>) -> i32 {
    if out.is_null() {
        return -1;
    }
    let mut allocation = bytes.into_boxed_slice();
    let value = Buffer {
        data: allocation.as_mut_ptr(),
        len: allocation.len(),
    };
    std::mem::forget(allocation);
    // SAFETY: Caller provides a valid writable Buffer and releases prior data.
    unsafe { ptr::write(out, value) };
    0
}
unsafe fn json_output(out: *mut Buffer, value: &impl Serialize) -> i32 {
    match serde_json::to_vec(value) {
        // SAFETY: Forward the caller's writable output contract.
        Ok(bytes) => unsafe { output(out, bytes) },
        Err(_) => -1,
    }
}

/// Copy and admit one JSON request; return immediately with acceptance/status.
///
/// # Safety
/// `handle` is a live pointer from create. `data` spans len readable bytes;
/// `out` is writable and does not alias the input or handle. No concurrent
/// destroy is permitted. Release every returned Buffer with buffer_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn usque_macos_runtime_command(
    handle: *mut RuntimeHandle,
    data: *const u8,
    len: usize,
    out: *mut Buffer,
) -> i32 {
    // SAFETY: Pointer validity is the caller's ABI contract; null is rejected.
    let Some(handle) = (unsafe { handle.as_ref() }) else {
        return -1;
    };
    // SAFETY: Borrow the caller's input only for this synchronous invocation.
    let Some(input) = (unsafe { bytes(data, len, MAX_CONTROL_BYTES) }) else {
        return -1;
    };
    let result = handle.controller.submit_json(input);
    match result {
        // SAFETY: Forward the writable output contract.
        Ok(reply) => unsafe { json_output(out, &reply) },
        Err(error) => {
            // SAFETY: Forward the writable output contract; never echo secrets.
            let status =
                unsafe { json_output(out, &serde_json::json!({"error_code":error.to_string()})) };
            if status == 0 { -2 } else { status }
        }
    }
}
/// Read the current state without creating a replay-journal entry.
///
/// # Safety
/// Same live handle and writable Buffer contract as runtime_command.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn usque_macos_runtime_snapshot(
    handle: *mut RuntimeHandle,
    out: *mut Buffer,
) -> i32 {
    // SAFETY: Validate null; caller guarantees pointer lifetime.
    let Some(handle) = (unsafe { handle.as_ref() }) else {
        return -1;
    };
    // SAFETY: Forward the writable output contract.
    unsafe { json_output(out, &handle.controller.snapshot()) }
}
/// Queue one complete IPv4/IPv6 packet. -2 means bounded backpressure;
/// -3 means no admitted healthy session. Never retry a packet across sessions.
///
/// # Safety
/// Handle/input lifetime rules match runtime_command.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn usque_macos_runtime_send_packet(
    handle: *mut RuntimeHandle,
    data: *const u8,
    len: usize,
) -> i32 {
    // SAFETY: Caller guarantees live allocation; null rejected.
    let Some(handle) = (unsafe { handle.as_ref() }) else {
        return -1;
    };
    // SAFETY: Caller guarantees len readable bytes; max enforces bounded memory.
    let Some(packet) = (unsafe { bytes(data, len, MAX_PACKET_BYTES) }) else {
        return -1;
    };
    if !matches!(packet[0] >> 4, 4 | 6) {
        return -1;
    }
    queue_packet(handle, packet, None)
}
/// Queue a packet captured under an exact session/revision/network generation.
/// Native backpressure must never relabel an old packet as a new session.
///
/// # Safety
/// Handle/input lifetime rules match runtime_command. Session is bounded JSON.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn usque_macos_runtime_send_session_packet(
    handle: *mut RuntimeHandle,
    data: *const u8,
    len: usize,
    session: *const u8,
    session_len: usize,
) -> i32 {
    // SAFETY: Caller guarantees live allocations; null/lengths are checked.
    let Some(handle) = (unsafe { handle.as_ref() }) else {
        return -1;
    };
    // SAFETY: Read only the bounded input allocations guaranteed by the caller.
    let Some(packet) = (unsafe { bytes(data, len, MAX_PACKET_BYTES) }) else {
        return -1;
    };
    // SAFETY: Same bounded allocation contract for the session JSON.
    let Some(session) = (unsafe { bytes(session, session_len, 512) }) else {
        return -1;
    };
    let Some(expected) = parse_packet_session(session) else {
        return -1;
    };
    if !matches!(packet[0] >> 4, 4 | 6) {
        return -1;
    }
    queue_packet(handle, packet, Some(&expected))
}
fn parse_packet_session(bytes: &[u8]) -> Option<SessionKey> {
    let key = serde_json::from_slice::<SessionKey>(bytes).ok()?;
    key.is_valid().then_some(key)
}
fn queue_packet(handle: &RuntimeHandle, packet: &[u8], expected: Option<&SessionKey>) -> i32 {
    enqueue_packet(
        handle.controller.snapshot(),
        &handle.packets,
        packet,
        expected,
    )
}
fn enqueue_packet(
    snapshot: Snapshot,
    endpoint: &Mutex<PacketEndpoint>,
    packet: &[u8],
    expected: Option<&SessionKey>,
) -> i32 {
    if !valid_ip_packet(packet) {
        return -1;
    }
    if snapshot.phase != Phase::Connected {
        return -3;
    }
    let Some(session) = snapshot.session else {
        return -3;
    };
    if expected.is_some_and(|expected| expected != &session) {
        return -3;
    }
    let Ok(packets) = endpoint.lock() else {
        return -1;
    };
    match packets.outgoing.try_send(SessionPacket {
        session,
        bytes: Bytes::copy_from_slice(packet),
    }) {
        Ok(()) => 0,
        Err(tokio::sync::mpsc::error::TrySendError::Full(_)) => -2,
        Err(tokio::sync::mpsc::error::TrySendError::Closed(_)) => -3,
    }
}
fn valid_ip_packet(packet: &[u8]) -> bool {
    if packet.len() > MAX_PACKET_BYTES {
        return false;
    }
    let Some(first) = packet.first() else {
        return false;
    };
    match first >> 4 {
        4 => {
            if packet.len() < 20 {
                return false;
            }
            let header_len = usize::from(first & 0x0f) * 4;
            let packet_len = usize::from(u16::from_be_bytes([packet[2], packet[3]]));
            header_len >= 20 && header_len <= packet.len() && packet_len == packet.len()
        }
        6 => {
            if packet.len() < 40 {
                return false;
            }
            let payload_len = usize::from(u16::from_be_bytes([packet[4], packet[5]]));
            40_usize.saturating_add(payload_len) == packet.len()
        }
        _ => false,
    }
}
/// Receive a packet: 1=packet, 0=empty/not connected, negative=error.
///
/// # Safety
/// Same live handle and writable Buffer contract as runtime_command.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn usque_macos_runtime_receive_packet(
    handle: *mut RuntimeHandle,
    out: *mut Buffer,
) -> i32 {
    // SAFETY: Caller guarantees live handle; null rejected.
    let Some(handle) = (unsafe { handle.as_ref() }) else {
        return -1;
    };
    let snapshot = handle.controller.snapshot();
    if snapshot.phase != Phase::Connected {
        return 0;
    }
    let Ok(mut packets) = handle.packets.lock() else {
        return -1;
    };
    while let Ok(packet) = packets.incoming.try_recv() {
        if Some(&packet.session) != snapshot.session.as_ref() {
            continue;
        }
        // SAFETY: Forward writable output contract.
        return if unsafe { output(out, packet.bytes.to_vec()) } == 0 {
            1
        } else {
            -1
        };
    }
    0
}
/// Release exactly one returned Buffer, clearing its contents first.
///
/// # Safety
/// Pass an unmodified Buffer from this library exactly once. Empty/null is OK.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn usque_macos_buffer_free(buffer: Buffer) {
    if buffer.data.is_null() {
        return;
    }
    // SAFETY: Buffer points to the Box<[u8]> allocation returned by output.
    let mut bytes =
        unsafe { Box::from_raw(ptr::slice_from_raw_parts_mut(buffer.data, buffer.len)) };
    bytes.zeroize();
}
/// Destroy the provider runtime. This is provider teardown, not XPC disconnect.
/// Explicit Stop must finish before intentional teardown to restore networking;
/// otherwise independent native filtering must remain active.
///
/// # Safety
/// Live handle from create, passed once; no concurrent operations/callbacks.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn usque_macos_runtime_destroy(handle: *mut RuntimeHandle) {
    if !handle.is_null() {
        // SAFETY: Ownership of create's Box is returned exactly once.
        drop(unsafe { Box::from_raw(handle) });
    }
}
/// Build the shared policy from SessionConfiguration JSON. Null means fail shut.
///
/// # Safety
/// Input spans len readable bytes and remains valid through this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn usque_macos_policy_new_json(
    data: *const u8,
    len: usize,
) -> *mut PolicyEvaluator {
    // SAFETY: Borrow caller's bounded input only for this invocation.
    let Some(input) = (unsafe { bytes(data, len, MAX_CONTROL_BYTES) }) else {
        return ptr::null_mut();
    };
    let Ok(configuration) = serde_json::from_slice(input) else {
        return ptr::null_mut();
    };
    match PolicyEvaluator::load(&configuration) {
        Ok(policy) => Box::into_raw(Box::new(policy)),
        Err(_) => ptr::null_mut(),
    }
}
fn route_code(route: GeoRoute) -> i32 {
    match route {
        GeoRoute::Tunnel => 0,
        GeoRoute::Direct => 1,
        GeoRoute::Reject => 2,
    }
}
/// Evaluate a domain with the shared rule precedence. -1 must be rejected.
///
/// # Safety
/// Live policy pointer; host spans len readable UTF-8 bytes. No concurrent free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn usque_macos_policy_route_host(
    policy: *const PolicyEvaluator,
    host: *const u8,
    len: usize,
) -> i32 {
    // SAFETY: Caller guarantees a live policy; null rejected.
    let Some(policy) = (unsafe { policy.as_ref() }) else {
        return -1;
    };
    // SAFETY: Caller guarantees readable bounded host bytes.
    let Some(input) = (unsafe { bytes(host, len, 253) }) else {
        return -1;
    };
    let Ok(host) = std::str::from_utf8(input) else {
        return -1;
    };
    if host.chars().any(char::is_control) {
        return -1;
    }
    route_code(policy.route_host(host))
}
/// Evaluate an IPv4/IPv6 textual address. -1 must be rejected.
///
/// # Safety
/// Same pointer/input lifetime rules as policy_route_host.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn usque_macos_policy_route_ip(
    policy: *const PolicyEvaluator,
    address: *const u8,
    len: usize,
) -> i32 {
    // SAFETY: Caller guarantees live policy; null rejected.
    let Some(policy) = (unsafe { policy.as_ref() }) else {
        return -1;
    };
    // SAFETY: Caller guarantees readable address bytes.
    let Some(input) = (unsafe { bytes(address, len, 45) }) else {
        return -1;
    };
    let Ok(address) = std::str::from_utf8(input) else {
        return -1;
    };
    let Ok(address) = address.parse() else {
        return -1;
    };
    route_code(policy.route_ip(address))
}
/// Evaluate one hostname/IP pair with the existing shared rule precedence.
///
/// # Safety
/// Live policy, nullable host/IP with zero length or bounded readable UTF-8.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn usque_macos_policy_route_flow(
    policy: *const PolicyEvaluator,
    host: *const u8,
    host_len: usize,
    ip: *const u8,
    ip_len: usize,
) -> i32 {
    // SAFETY: The caller guarantees the policy's lifetime; null is rejected.
    let Some(policy) = (unsafe { policy.as_ref() }) else {
        return -1;
    };
    let host = if host_len == 0 {
        None
    } else {
        // SAFETY: Read only the bounded allocation guaranteed by the caller.
        let Some(data) = (unsafe { bytes(host, host_len, 253) }) else {
            return -1;
        };
        let Ok(value) = std::str::from_utf8(data) else {
            return -1;
        };
        if value.chars().any(char::is_control) {
            return -1;
        }
        Some(value)
    };
    let ip = if ip_len == 0 {
        None
    } else {
        // SAFETY: Read only the bounded allocation guaranteed by the caller.
        let Some(data) = (unsafe { bytes(ip, ip_len, 45) }) else {
            return -1;
        };
        let Ok(text) = std::str::from_utf8(data) else {
            return -1;
        };
        let Ok(value) = text.parse() else {
            return -1;
        };
        Some(value)
    };
    route_code(policy.route_flow(host, ip))
}
/// Release one policy handle after all concurrent readers finish.
///
/// # Safety
/// Pointer was returned by policy_new_json and is passed at most once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn usque_macos_policy_free(policy: *mut PolicyEvaluator) {
    if !policy.is_null() {
        // SAFETY: Return ownership of policy_new_json's Box exactly once.
        drop(unsafe { Box::from_raw(policy) });
    }
}

#[cfg(test)]
mod packet_tests {
    use super::*;
    use tokio::sync::mpsc;
    use uuid::Uuid;

    fn ipv4_packet() -> [u8; 20] {
        let mut packet = [0; 20];
        packet[0] = 0x45;
        packet[2..4].copy_from_slice(&20_u16.to_be_bytes());
        packet
    }

    fn ipv6_packet() -> [u8; 40] {
        let mut packet = [0; 40];
        packet[0] = 0x60;
        packet
    }

    #[test]
    fn packet_ffi_rejects_malformed_ipv4_and_ipv6_lengths() {
        let current = SessionKey {
            session_id: Uuid::new_v4(),
            config_revision: 1,
            network_generation: 1,
        };
        let (outgoing, mut receiver) = mpsc::channel(2);
        let (_, incoming) = mpsc::channel(1);
        let endpoint = Mutex::new(PacketEndpoint { outgoing, incoming });
        let connected = Snapshot {
            phase: Phase::Connected,
            session: Some(current.clone()),
            ..Snapshot::default()
        };

        let malformed_ipv4 = [0x45, 0, 0, 20];
        let mut bad_ipv4_total_length = ipv4_packet();
        bad_ipv4_total_length[3] = 19;
        let mut bad_ipv4_header_length = ipv4_packet();
        bad_ipv4_header_length[0] = 0x4f;
        let mut bad_ipv6_length = ipv6_packet();
        bad_ipv6_length[5] = 1;
        for packet in [
            malformed_ipv4.as_slice(),
            &bad_ipv4_total_length,
            &bad_ipv4_header_length,
            &bad_ipv6_length,
        ] {
            assert_eq!(
                enqueue_packet(connected.clone(), &endpoint, packet, Some(&current)),
                -1
            );
            assert!(receiver.try_recv().is_err());
        }

        assert_eq!(
            enqueue_packet(connected.clone(), &endpoint, &ipv4_packet(), Some(&current)),
            0
        );
        assert_eq!(
            enqueue_packet(connected, &endpoint, &ipv6_packet(), Some(&current)),
            0
        );
        assert_eq!(receiver.try_recv().unwrap().bytes.as_ref(), ipv4_packet());
        assert_eq!(receiver.try_recv().unwrap().bytes.as_ref(), ipv6_packet());
    }

    #[test]
    fn packet_ffi_rejects_zero_network_generation() {
        let invalid = SessionKey {
            session_id: Uuid::new_v4(),
            config_revision: 1,
            network_generation: 0,
        };
        let encoded = serde_json::to_vec(&invalid).unwrap();
        assert!(parse_packet_session(&encoded).is_none());
    }

    #[test]
    fn delayed_native_packets_cannot_enter_a_replacement_session() {
        let old = SessionKey {
            session_id: Uuid::new_v4(),
            config_revision: 1,
            network_generation: 7,
        };
        let current = SessionKey {
            config_revision: 2,
            ..old.clone()
        };
        let (outgoing, mut receiver) = mpsc::channel(1);
        let (_, incoming) = mpsc::channel(1);
        let endpoint = Mutex::new(PacketEndpoint { outgoing, incoming });
        let connected = Snapshot {
            phase: Phase::Connected,
            session: Some(current.clone()),
            ..Snapshot::default()
        };
        let packet = ipv4_packet();
        for stale in [
            old,
            SessionKey {
                network_generation: 8,
                ..current.clone()
            },
            SessionKey {
                session_id: Uuid::new_v4(),
                ..current.clone()
            },
        ] {
            assert_eq!(
                enqueue_packet(connected.clone(), &endpoint, &packet, Some(&stale)),
                -3
            );
            assert!(receiver.try_recv().is_err());
        }
        assert_eq!(
            enqueue_packet(connected.clone(), &endpoint, &packet, Some(&current)),
            0
        );
        assert_eq!(
            enqueue_packet(connected.clone(), &endpoint, &packet, Some(&current)),
            -2
        );
        let queued = receiver.try_recv().unwrap();
        assert_eq!(queued.session, current);
        assert_eq!(queued.bytes.as_ref(), packet);
        let protected = Snapshot {
            phase: Phase::Protected,
            ..connected
        };
        assert_eq!(
            enqueue_packet(protected, &endpoint, &packet, Some(&current)),
            -3
        );
        assert!(receiver.try_recv().is_err());
    }

    #[test]
    fn ios_identity_ffi_rejects_invalid_and_oversized_values() {
        assert_eq!(
            // SAFETY: a null pointer with zero length is the documented empty input.
            unsafe { usque_macos_validate_warp_identity(ptr::null(), 0) },
            -1
        );
        let invalid = b"not-a-warp-identity";
        assert_eq!(
            // SAFETY: the pointer and length describe a live byte-string literal.
            unsafe { usque_macos_validate_warp_identity(invalid.as_ptr(), invalid.len()) },
            -2
        );
        let oversized = vec![b'x'; 32 * 1024 + 1];
        assert_eq!(
            // SAFETY: the pointer and length describe a live vector owned by this test.
            unsafe { usque_macos_validate_warp_identity(oversized.as_ptr(), oversized.len()) },
            -1
        );
    }

    #[test]
    fn client_export_ffi_rejects_bad_kind_profile_and_identity() {
        let profile = br#"{"endpoint_v4":"162.159.198.2","endpoint_v6":"","endpoint_port":443,"sni":"speed.cloudflare.com","mtu":1280,"dns_v4":"1.1.1.1","dns_v6":""}"#;
        let identity = b"not-a-warp-identity";
        let mut output = Buffer::default();
        assert_eq!(
            // SAFETY: both slices are live for the call and output is exclusively borrowed.
            unsafe {
                usque_macos_export_masque_client_config(
                    identity.as_ptr(),
                    identity.len(),
                    profile.as_ptr(),
                    profile.len(),
                    9,
                    &mut output,
                )
            },
            -1
        );
        let bad_profile = br#"{"endpoint_v4":"","endpoint_v6":"","endpoint_port":443}"#;
        assert_eq!(
            // SAFETY: both slices are live for the call and output is exclusively borrowed.
            unsafe {
                usque_macos_export_masque_client_config(
                    identity.as_ptr(),
                    identity.len(),
                    bad_profile.as_ptr(),
                    bad_profile.len(),
                    1,
                    &mut output,
                )
            },
            -2
        );
        assert_eq!(
            // SAFETY: both slices are live for the call and output is exclusively borrowed.
            unsafe {
                usque_macos_export_masque_client_config(
                    identity.as_ptr(),
                    identity.len(),
                    profile.as_ptr(),
                    profile.len(),
                    2,
                    &mut output,
                )
            },
            -3
        );
        assert!(output.data.is_null());
    }

    #[test]
    fn ios_registration_ffi_fails_closed_before_network_for_unsupported_requests() {
        let not_accepted =
            br#"{"method":"register","locale":"en","terms_accepted":false,"license_key":null}"#;
        let unsupported =
            br#"{"method":"zeroTrust","locale":"en","terms_accepted":true,"license_key":null}"#;
        let mut output = Buffer::default();
        assert_eq!(
            // SAFETY: the request slice is live and output is an exclusively borrowed buffer.
            unsafe {
                usque_macos_register_ios_consumer_identity(
                    not_accepted.as_ptr(),
                    not_accepted.len(),
                    &mut output,
                )
            },
            -2
        );
        assert_eq!(
            // SAFETY: the request slice is live and output is an exclusively borrowed buffer.
            unsafe {
                usque_macos_register_ios_consumer_identity(
                    unsupported.as_ptr(),
                    unsupported.len(),
                    &mut output,
                )
            },
            -3
        );
        assert!(output.data.is_null());
    }
}
