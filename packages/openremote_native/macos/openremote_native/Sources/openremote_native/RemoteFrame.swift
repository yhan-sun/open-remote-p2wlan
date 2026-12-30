// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import Foundation

// Media for remote sessions. The `open-remote` helper (Go) does the WebRTC
// transport; this side encodes the screen (host) or decodes it (viewer).
// Video crosses the pipe as H.264 or H.265 Annex B access units, audio as Opus packets.

/// Framed pipe messages shared with `open-remote agent` and `open-remote viewer`:
/// one kind byte, a big-endian UInt32 length, then the payload.
enum RemoteFrame {
  static let video: UInt8 = 1
  static let audio: UInt8 = 2
  static let command: UInt8 = 3
  static let clipboard: UInt8 = 4
  static let av1: UInt8 = 5
  static let clipboardRich: UInt8 = 6
  static let videoTimed: UInt8 = 8
  static let av1Timed: UInt8 = 9
  static let multiscreen: UInt8 = 10
  static let windowVideo: UInt8 = 11
  static let windowControl: UInt8 = 12

  static func limit(_ kind: UInt8) -> Int {
    #if OPENREMOTE_LOGIN_SCREEN
    guard kind == command || kind == video else { return 1 }
    #else
    if kind == clipboardRich { return RemoteClipboard.frameLimit }
    #endif
    if kind == windowControl { return 64 * 1024 }
    return maxSize
  }

  static let maxSize = 4 * 1024 * 1024

  static func header(kind: UInt8, count: Int) -> Data {
    var header = Data([kind])
    var length = UInt32(count).bigEndian
    withUnsafeBytes(of: &length) { header.append(contentsOf: $0) }
    return header
  }

  static func readExactly(_ count: Int, from handle: FileHandle) -> Data? {
    var result = Data()
    while result.count < count {
      guard let part = try? handle.read(upToCount: count - result.count), !part.isEmpty else { return nil }
      result.append(part)
    }
    return result
  }

  /// Reads frames until the pipe closes.
  static func read(from handle: FileHandle, _ onFrame: (UInt8, Data) -> Void) {
    while true {
      // The viewer reads for the whole session in one dispatch block.
      // Drain temporary pipe buffers and parsed JSON after each callback.
      let received = autoreleasepool { () -> Bool in
        guard let prefix = readExactly(5, from: handle) else { return false }
        let kind = prefix[prefix.startIndex]
        let size = prefix.dropFirst().reduce(0) { ($0 << 8) | Int($1) }
        guard (1...limit(kind)).contains(size), let body = readExactly(size, from: handle) else { return false }
        onFrame(kind, body)
        return true
      }
      if !received { return }
    }
  }
}

/// Writes framed messages to a child's stdin off the main thread. At most
/// two video frames wait at a time; later ones are dropped (the encoder
/// then sends a keyframe).
final class RemoteFrameWriter {
  private let handle: FileHandle
  private let queue: DispatchQueue
  private let videoSlots = DispatchSemaphore(value: 2)
  private let auxiliarySlots = DispatchSemaphore(value: 3)
  private let audioSlots = DispatchSemaphore(value: 4)
  private var closed = false  // queue only

  init(_ handle: FileHandle, queue: DispatchQueue = DispatchQueue(label: "org.openremote.app.writer", qos: .userInteractive)) {
    self.handle = handle
    self.queue = queue
  }

  // Fence asynchronous capture callbacks without closing the shared pipe.
  // New writes (including host-clean) are ordered after the old queue.
  func successor() -> RemoteFrameWriter {
    queue.async { self.closed = true }
    return RemoteFrameWriter(handle, queue: queue)
  }

  @discardableResult func send(_ kind: UInt8, _ data: Data) -> Bool {
    let limit = RemoteFrame.limit(kind)
    guard !data.isEmpty, data.count <= limit else { return false }
    let slot: DispatchSemaphore?
    switch kind {
    case RemoteFrame.video: slot = videoSlots
    case RemoteFrame.multiscreen, RemoteFrame.windowVideo: slot = auxiliarySlots
    case RemoteFrame.audio: slot = audioSlots
    default: slot = nil
    }
    if let slot, slot.wait(timeout: .now()) != .success {
      if kind == RemoteFrame.video { RemoteTrace.shared.add("writer-drop", 1) }
      return false
    }
    let queued = mach_absolute_time()
    queue.async {
      defer { slot?.signal() }
      guard !self.closed else { return }
      do {
        try self.handle.write(contentsOf: RemoteFrame.header(kind: kind, count: data.count))
        try self.handle.write(contentsOf: data)
        if kind == RemoteFrame.video { RemoteTrace.shared.add("pipe", RemoteTrace.since(machTime: queued)) }
      } catch {
        self.closed = true
      }
    }
    return true
  }

  func sendJSON(_ value: [String: Any]) {
    if let data = try? JSONSerialization.data(withJSONObject: value) { send(RemoteFrame.command, data) }
  }

  func sendWindowControlJSON(_ value: [String: Any]) {
    if let data = try? JSONSerialization.data(withJSONObject: value) { send(RemoteFrame.windowControl, data) }
  }

  func close() {
    queue.async {
      self.closed = true
      try? self.handle.close()
    }
  }
}

enum RemoteMediaError: LocalizedError {
  case encoder(OSStatus), audio, noDisplay, colorUnavailable

  var errorDescription: String? {
    switch self {
    case .encoder(let code): return "VideoToolbox 编码失败（\(code)）"
    case .audio: return "无法初始化系统声音编码"
    case .colorUnavailable: return "此显示器无法提供所选色彩格式"
    case .noDisplay: return "未找到可采集的显示器"
    }
  }
}
