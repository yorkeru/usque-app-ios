import Darwin
import Foundation
import NetworkExtension

/// Bounded adapter for one already-created Rust runtime session.
///
/// The owner must submit a Rust Stop and await this bridge's `stop` completion
/// before destroying the runtime handle. Packets rejected by backpressure or a
/// stale session are dropped; they are never retried against another session.
final class RustPacketFlowBridge {
  private static let maximumPacketBytes = 65_535
  private let packetFlow: NEPacketTunnelFlow
  private let onFailure: (String) -> Void
  private let ioQueue = DispatchQueue(label: "io.github.georgexie2333.usque.packet-flow", qos: .userInitiated)
  private let ioQueueKey = DispatchSpecificKey<UInt8>()
  private let stateLock = NSLock()

  private var runtime: UnsafeMutableRawPointer?
  private var sessionJSON = Data()
  private var isActive = false
  private var forwardingEnabled = false
  private var generation: UInt64 = 0
  private var receiveTimer: DispatchSourceTimer?
  private var failureReported = false
  private var invalidPacketDrops = 0
  private var outboundBackpressureDrops = 0
  private var inboundWriteFailures = 0
  private var flowToRustQueuedPackets = 0
  private var flowToRustQueuedBytes = 0
  private var rustToFlowWrittenPackets = 0
  private var rustToFlowWrittenBytes = 0

  init(packetFlow: NEPacketTunnelFlow, onFailure: @escaping (String) -> Void) {
    self.packetFlow = packetFlow
    self.onFailure = onFailure
    ioQueue.setSpecific(key: ioQueueKey, value: 1)
  }

  /// Exercises the exported packet ABI's null-handle paths so the PacketTunnel
  /// link check covers packet send/receive symbols, not only a version symbol.
  static var packetIOABISymbolsAreLinked: Bool {
    usque_ios_packet_io_link_check() == 1
  }

  /// Start packet I/O for an immutable serialized Rust SessionKey.
  /// The session object must contain only session_id, config_revision and
  /// network_generation, as required by the versioned Rust ABI.
  @discardableResult
  func start(runtime: UnsafeMutableRawPointer, sessionJSON: Data) -> Bool {
    guard Self.packetIOABISymbolsAreLinked, Self.isValidSessionJSON(sessionJSON) else {
      return false
    }

    stateLock.lock()
    guard !isActive else {
      stateLock.unlock()
      return false
    }
    isActive = true
    forwardingEnabled = false
    failureReported = false
    generation &+= 1
    let token = generation
    self.runtime = runtime
    self.sessionJSON = sessionJSON

    let timer = DispatchSource.makeTimerSource(queue: ioQueue)
    receiveTimer = timer
    stateLock.unlock()

    timer.schedule(deadline: .now() + .milliseconds(10), repeating: .milliseconds(10))
    timer.setEventHandler { [weak self] in
      self?.drainRustPackets(generation: token)
    }
    timer.resume()

    ioQueue.async { [weak self] in
      self?.readNextPacket(generation: token)
    }
    return true
  }

  /// Stop issuing FFI calls. The completion is a serialization barrier: after
  /// it runs, the owner may destroy the Rust runtime without racing this bridge.
  func stop(completion: (() -> Void)? = nil) {
    stateLock.lock()
    isActive = false
    forwardingEnabled = false
    generation &+= 1
    let stoppedGeneration = generation
    let timer = receiveTimer
    receiveTimer = nil
    stateLock.unlock()

    timer?.setEventHandler {}
    timer?.cancel()
    ioQueue.async { [weak self] in
      if let self {
        self.stateLock.lock()
        if self.generation == stoppedGeneration {
          self.runtime = nil
          self.sessionJSON.removeAll(keepingCapacity: false)
        }
        self.stateLock.unlock()
      }
      completion?()
    }
  }

  /// Blocks or resumes user packet forwarding. The serialized queue barrier
  /// ensures an already-running FFI call completes before a block is acked.
  func setForwardingEnabled(_ enabled: Bool) {
    stateLock.lock()
    forwardingEnabled = isActive && enabled
    stateLock.unlock()
    if DispatchQueue.getSpecific(key: ioQueueKey) == nil {
      ioQueue.sync {}
    }
  }

  /// Immediately prevents new packet FFI calls without waiting on the I/O queue.
  /// Use from reentrant Rust callbacks or timeout paths that may be running on it.
  func blockForwardingImmediately() {
    stateLock.lock()
    forwardingEnabled = false
    stateLock.unlock()
  }

  private func readNextPacket(generation token: UInt64) {
    guard isCurrent(token) else { return }
    packetFlow.readPackets { [weak self] packets, _ in
      guard let self else { return }
      self.ioQueue.async {
        guard self.isCurrent(token) else { return }
        for packet in packets ?? [] {
          self.send(packet, generation: token)
        }
        self.readNextPacket(generation: token)
      }
    }
  }

  private func send(_ packet: Data, generation token: UInt64) {
    guard Self.packetProtocol(packet) != nil else {
      stateLock.lock()
      invalidPacketDrops += 1
      stateLock.unlock()
      return
    }
    guard let context = currentContext(generation: token) else { return }
    let status = packet.withUnsafeBytes { packetBytes -> Int32 in
      guard let packetBase = packetBytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
        return -1
      }
      return context.session.withUnsafeBytes { sessionBytes -> Int32 in
        guard let sessionBase = sessionBytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
          return -1
        }
        return usque_ios_runtime_send_session_packet(
          context.runtime,
          packetBase,
          packet.count,
          sessionBase,
          context.session.count
        )
      }
    }

    switch status {
    case 0:
      stateLock.lock()
      flowToRustQueuedPackets = Self.saturatingAdd(flowToRustQueuedPackets, 1)
      flowToRustQueuedBytes = Self.saturatingAdd(flowToRustQueuedBytes, packet.count)
      stateLock.unlock()
    case -2:
      // The Rust queue is bounded. Drop only this packet and make overload
      // visible; never retry it under a later session or grow an unbounded queue.
      stateLock.lock()
      outboundBackpressureDrops += 1
      stateLock.unlock()
    case -3:
      reportFailure("runtime_session_unavailable")
    default:
      reportFailure("runtime_packet_send_failed")
    }
  }

  private func drainRustPackets(generation token: UInt64) {
    guard let context = currentContext(generation: token) else { return }
    var packets: [Data] = []
    var protocols: [NSNumber] = []

    // Bound each poll so packetFlow callbacks and provider lifecycle work cannot
    // be starved by a continuously busy Rust receive queue.
    for _ in 0..<64 {
      var buffer = UsqueMacosBuffer(data: nil, len: 0)
      let status = usque_ios_runtime_receive_packet(context.runtime, &buffer)
      guard status == 1 else {
        if buffer.data != nil {
          usque_macos_buffer_free(buffer)
        }
        if status < 0 { reportFailure("runtime_packet_receive_failed") }
        break
      }
      guard let data = buffer.data, buffer.len > 0,
        buffer.len <= Self.maximumPacketBytes
      else {
        usque_macos_buffer_free(buffer)
        reportFailure("runtime_packet_receive_invalid")
        break
      }

      let packet = Data(bytes: data, count: buffer.len)
      usque_macos_buffer_free(buffer)
      guard let proto = Self.packetProtocol(packet) else {
        reportFailure("runtime_packet_invalid")
        break
      }
      protocols.append(proto)
      packets.append(packet)
    }

    guard isCurrent(token), !packets.isEmpty else { return }
    guard packetFlow.writePackets(packets, withProtocols: protocols) else {
      stateLock.lock()
      inboundWriteFailures += 1
      stateLock.unlock()
      reportFailure("packet_flow_write_failed")
      return
    }
    let byteCount = packets.reduce(0) { Self.saturatingAdd($0, $1.count) }
    stateLock.lock()
    rustToFlowWrittenPackets = Self.saturatingAdd(rustToFlowWrittenPackets, packets.count)
    rustToFlowWrittenBytes = Self.saturatingAdd(rustToFlowWrittenBytes, byteCount)
    stateLock.unlock()
  }

  func metricsSnapshot() -> [String: Int] {
    stateLock.lock()
    defer { stateLock.unlock() }
    return [
      "invalid_packet_drops": invalidPacketDrops,
      "outbound_backpressure_drops": outboundBackpressureDrops,
      "inbound_write_failures": inboundWriteFailures,
      "flow_to_rust_queued_packets": flowToRustQueuedPackets,
      "flow_to_rust_queued_bytes": flowToRustQueuedBytes,
      "rust_to_flow_written_packets": rustToFlowWrittenPackets,
      "rust_to_flow_written_bytes": rustToFlowWrittenBytes,
    ]
  }

  private static func saturatingAdd(_ value: Int, _ amount: Int) -> Int {
    value > Int.max - amount ? Int.max : value + amount
  }

  private func reportFailure(_ code: String) {
    stateLock.lock()
    guard isActive, !failureReported else {
      stateLock.unlock()
      return
    }
    failureReported = true
    forwardingEnabled = false
    let handler = onFailure
    stateLock.unlock()
    DispatchQueue.main.async { handler(code) }
  }

  private func currentContext(generation token: UInt64) -> (runtime: UnsafeMutableRawPointer, session: Data)? {
    stateLock.lock()
    defer { stateLock.unlock() }
    guard isActive, forwardingEnabled, generation == token, let runtime else { return nil }
    return (runtime, sessionJSON)
  }

  private func isCurrent(_ token: UInt64) -> Bool {
    stateLock.lock()
    defer { stateLock.unlock() }
    return isActive && generation == token && runtime != nil
  }

  private static func isValidSessionJSON(_ data: Data) -> Bool {
    guard data.count > 0, data.count <= 512,
      let object = try? JSONSerialization.jsonObject(with: data),
      let sessionObject = object as? [String: Any],
      Set(sessionObject.keys) == Set(["session_id", "config_revision", "network_generation"]),
      let session = try? JSONDecoder().decode(SessionFence.self, from: data),
      session.config_revision > 0,
      session.network_generation > 0
    else {
      return false
    }
    return true
  }

  /// Returns the NetworkExtension protocol number only for complete, bounded
  /// IPv4 or IPv6 datagrams. IPv6 jumbograms are outside the Rust ABI limit.
  private static func packetProtocol(_ packet: Data) -> NSNumber? {
    guard !packet.isEmpty, packet.count <= maximumPacketBytes else { return nil }
    let start = packet.startIndex
    let version = packet[start] >> 4

    switch version {
    case 4:
      guard packet.count >= 20 else { return nil }
      let headerBytes = Int(packet[start] & 0x0f) * 4
      let packetBytes = (Int(packet[start + 2]) << 8) | Int(packet[start + 3])
      guard headerBytes >= 20,
        packetBytes == packet.count,
        packetBytes >= headerBytes
      else {
        return nil
      }
      return NSNumber(value: Int32(AF_INET))
    case 6:
      guard packet.count >= 40 else { return nil }
      let payloadBytes = (Int(packet[start + 4]) << 8) | Int(packet[start + 5])
      guard 40 + payloadBytes == packet.count else { return nil }
      return NSNumber(value: Int32(AF_INET6))
    default:
      return nil
    }
  }
}

private struct SessionFence: Decodable {
  let session_id: UUID
  let config_revision: UInt64
  let network_generation: UInt64
}
