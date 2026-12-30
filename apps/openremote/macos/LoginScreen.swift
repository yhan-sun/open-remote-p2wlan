// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.


import ApplicationServices
import AppKit
import CoreMedia
import CoreVideo
import ScreenCaptureKit
import SystemConfiguration

// This executable is launched in the LoginWindow session only. No Flutter
// engine, clipboard, system audio, synthetic login UI, or password storage.
@available(macOS 13, *)
private func atLoginWindow() -> Bool {
  guard getuid() == 0, geteuid() == 0,
    let session = CGSessionCopyCurrentDictionary() as? [String: Any],
    session[kCGSessionOnConsoleKey as String] as? Bool == true,
    session[kCGSessionLoginDoneKey as String] as? Bool != true,
    let uid = (session[kCGSessionUserIDKey as String] as? NSNumber)?.uint32Value,
    uid == 0 else { return false }
  let user = SCDynamicStoreCopyConsoleUser(nil, nil, nil) as String?
  return user == nil || user == "loginwindow"
}

@available(macOS 13, *)
private final class LoginCapture: NSObject, SCStreamDelegate, SCStreamOutput {
  let canvas = CGMainDisplayID()
  private let queue = DispatchQueue(label: "org.openremote.login.video")
  private let writer = RemoteFrameWriter(.standardOutput)
  private var stream: SCStream?
  private var encoder: VideoEncoder?
  private var lastImage: CVPixelBuffer?

  @MainActor func start(_ options: [String: Any]) async throws {
    guard CGPreflightScreenCaptureAccess(), atLoginWindow() else { throw RemoteMediaError.noDisplay }
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    guard let display = content.displays.first(where: { $0.displayID == canvas }),
      display.width > 0, display.height > 0, atLoginWindow() else { throw RemoteMediaError.noDisplay }
    let fit = min(1, Double(options["limitWidth"] as? Int ?? 1280) / Double(display.width),
      Double(options["limitHeight"] as? Int ?? 720) / Double(display.height))
    let config = SCStreamConfiguration()
    config.width = max(2, Int(Double(display.width) * fit) & ~1)
    config.height = max(2, Int(Double(display.height) * fit) & ~1)
    let fps = min(30, max(1, options["fps"] as? Int ?? 30))
    let rate = min(6_000_000, max(100_000, options["bitrate"] as? Int ?? 2_000_000))
    config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
    config.capturesAudio = false
    config.showsCursor = true
    config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    config.queueDepth = 3
    let encoder = try VideoEncoder(codec: "h264", width: config.width, height: config.height, fps: fps,
      bitrate: rate) { [writer] data in
      guard atLoginWindow() else { return false }
      return writer.send(RemoteFrame.video, data)
    }
    queue.sync { self.encoder = encoder }
    let filter = SCContentFilter(display: display, excludingWindows: [])
    let sc = SCStream(filter: filter, configuration: config, delegate: self)
    try sc.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
    stream = sc
    try await sc.startCapture()
  }

  func stream(_ stream: SCStream, didStopWithError error: Error) { exit(5) }
  func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
    guard type == .screen, sample.isValid,
      let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
      attachments.first?[.status] as? Int == SCFrameStatus.complete.rawValue,
      let image = sample.imageBuffer else { return }
    lastImage = image
    encoder?.encode(image)
  }
  func keyframe() {
    queue.async {
      self.encoder?.requestKeyframe()
      if let image = self.lastImage { self.encoder?.encode(image) }
    }
  }
  func bitrate(_ value: Int) {
    queue.async { self.encoder?.setBitrate(max(100_000, min(6_000_000, value))) }
  }
}

@main
struct LoginMedia {
  static func main() {
    signal(SIGPIPE, SIG_IGN)
    guard #available(macOS 13, *), atLoginWindow(), CommandLine.arguments.count == 2,
          ["control", "view"].contains(CommandLine.arguments[1]) else { exit(2) }
    let control = CommandLine.arguments[1] == "control"
    guard CGPreflightScreenCaptureAccess(), !control || AXIsProcessTrusted() else { exit(3) }
    let capture = LoginCapture()
    let input = InputInjector(display: capture.canvas)
    var started = false
    DispatchQueue.global(qos: .userInteractive).async {
      RemoteFrame.read(from: .standardInput) { kind, data in
        guard kind == RemoteFrame.command, data.count <= 8192,
              let cmd = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { exit(4) }
        DispatchQueue.main.sync {
          guard atLoginWindow() else { exit(0) }
          switch cmd["kind"] as? String {
          case "start":
            guard !started else { exit(4) }
            started = true
            Task { @MainActor in
              do { try await capture.start(cmd) } catch { exit(5) }
            }
          case "input":
            if control, started, let op = cmd["input"] as? [String: Any],
               AXIsProcessTrusted() { input.handle(op) }
          case "keyframe": capture.keyframe()
          case "bitrate":
            if let rate = cmd["bitrate"] as? Int { capture.bitrate(rate) }
          default: break
          }
        }
      }
      DispatchQueue.main.sync {
        if control, atLoginWindow() { input.releaseAll() }
      }
      exit(0)
    }
    RunLoop.main.run()
  }
}
