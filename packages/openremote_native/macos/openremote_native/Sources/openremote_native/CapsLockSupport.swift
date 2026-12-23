// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import Carbon
import CoreGraphics
import Darwin
import Foundation
import IOKit

/// macOS Caps Lock has two different behaviours and neither can be reached by
/// posting a plain key event:
/// * ordinary Caps Lock changes the HID lock state (and LED); letters read
///   AlphaShift from that state;
/// * “Use the Caps Lock key to switch ... input source” switches inputs.
///
/// The event tap on the viewing Mac may swallow Caps Lock after HID has already
/// changed the local lock/input source, and the injection side needs either the
/// HID lock state or a real input-source switch. Keep both here.
enum CapsLockSupport {
  private static let kCapsLockSelector: Int32 = 1
  private static let kIOHIDParamConnectType: UInt32 = 1

  private typealias GetLockFn = @convention(c) (io_connect_t, Int32, UnsafeMutablePointer<Bool>) -> kern_return_t
  private typealias SetLockFn = @convention(c) (io_connect_t, Int32, Bool) -> kern_return_t
  private typealias BoolFn = @convention(c) () -> UInt8

  private static let defaultSymbols = UnsafeMutableRawPointer(bitPattern: -2)
  private static var connection: io_connect_t?

  private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
    guard let pointer = dlsym(defaultSymbols, name) else { return nil }
    return unsafeBitCast(pointer, to: T.self)
  }

  private static func openHID() -> io_connect_t? {
    if let connection, connection != 0 { return connection }
    guard let matching = IOServiceMatching("IOHIDSystem") else { return nil }
    let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
    guard service != 0 else { return nil }
    var opened: io_connect_t = 0
    let result = IOServiceOpen(service, mach_task_self_, kIOHIDParamConnectType, &opened)
    IOObjectRelease(service)
    guard result == kIOReturnSuccess, opened != 0 else { return nil }
    connection = opened
    return opened
  }

  /// HID Caps Lock state, including the state letters use for AlphaShift.
  static func hidLockState() -> Bool? {
    guard let connection = openHID(),
      let getLock = symbol("IOHIDGetModifierLockState", as: GetLockFn.self)
    else { return nil }
    var state: Bool = false
    return getLock(connection, kCapsLockSelector, &state) == KERN_SUCCESS ? state : nil
  }

  @discardableResult
  static func setHIDLockState(_ on: Bool) -> Bool {
    guard let connection = openHID(),
      let setLock = symbol("IOHIDSetModifierLockState", as: SetLockFn.self)
    else { return false }
    return setLock(connection, kCapsLockSelector, on) == KERN_SUCCESS
  }

  // MARK: Text input sources

  private static func property(_ source: TISInputSource, _ key: CFString) -> Any? {
    guard let pointer = TISGetInputSourceProperty(source, key) else { return nil }
    return Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue()
  }

  private static func string(_ source: TISInputSource, _ key: CFString) -> String? {
    property(source, key) as? String
  }

  private static func flag(_ source: TISInputSource, _ key: CFString) -> Bool {
    property(source, key) as? Bool ?? false
  }

  static func currentInputSourceID() -> String? {
    guard Thread.isMainThread else { return nil }
    let source = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
    return string(source, kTISPropertyInputSourceID as CFString)
  }

  private static func isRoman(_ source: TISInputSource) -> Bool {
    let type = string(source, kTISPropertyInputSourceType as CFString)
    return flag(source, kTISPropertyInputSourceIsASCIICapable as CFString)
      && type == (kTISTypeKeyboardLayout as String)
  }

  private static func enabledKeyboardSources() -> [TISInputSource] {
    guard Thread.isMainThread,
      let raw = TISCreateInputSourceList(nil, false)?.takeRetainedValue() as? [TISInputSource]
    else { return [] }
    let keyboardCategory = kTISCategoryKeyboardInputSource as String
    return raw.filter { source in
      string(source, kTISPropertyInputSourceCategory as CFString) == keyboardCategory
        && flag(source, kTISPropertyInputSourceIsSelectCapable as CFString)
        && flag(source, kTISPropertyInputSourceIsEnabled as CFString)
    }
  }

  private static func selectInputSource(id: String) -> Bool {
    guard Thread.isMainThread else { return false }
    for source in enabledKeyboardSources() {
      guard string(source, kTISPropertyInputSourceID as CFString) == id else { continue }
      return TISSelectInputSource(source) == noErr
    }
    return false
  }

  /// The input-source switching preference exposed by HIToolbox. Returns
  /// false if the private query or a non-Latin input source is unavailable,
  /// so plain Caps Lock remains the fallback.
  static func switchInputSourceEnabled() -> Bool {
    guard Thread.isMainThread else { return false }
    let current = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
    let keyboardSources = enabledKeyboardSources()
    let hasNonRoman = !isRoman(current) || keyboardSources.contains { !isRoman($0) }
    guard hasNonRoman else { return false }
    if let allowed = symbol("TISIsRomanSwitchAllowed", as: BoolFn.self), allowed() == 0 {
      return false
    }
    if let enabled = symbol("TISIsRomanSwitchEnabled", as: BoolFn.self) {
      return enabled() != 0
    }
    let value = CFPreferencesCopyValue(
      "TISRomanSwitchState" as CFString,
      kCFPreferencesAnyApplication,
      kCFPreferencesCurrentUser,
      kCFPreferencesAnyHost
    )
    if let number = value as? NSNumber { return number.boolValue }
    if let boolean = value as? Bool { return boolean }
    return false
  }

  private static var lastRomanSource: String?
  private static var lastNonRomanSource: String?

  private static func rememberCurrent(_ id: String?, _ roman: Bool) {
    guard let id else { return }
    if roman { lastRomanSource = id } else { lastNonRomanSource = id }
  }

  /// Switch between the Latin layout and the non-Latin input source, matching
  /// the configured Caps Lock input-source behaviour.
  @discardableResult
  static func toggleInputSource() -> Bool {
    guard Thread.isMainThread else { return false }
    let current = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
    let currentID = string(current, kTISPropertyInputSourceID as CFString)
    let currentIsRoman = isRoman(current)
    rememberCurrent(currentID, currentIsRoman)

    let sources = enabledKeyboardSources()
    let targets = sources.filter { isRoman($0) != currentIsRoman }
    guard !targets.isEmpty else { return false }

    let preferredID = currentIsRoman ? lastNonRomanSource : lastRomanSource
    let chosen = targets.first { string($0, kTISPropertyInputSourceID as CFString) == preferredID }
      ?? targets.first
    guard let chosen else { return false }
    let chosenID = string(chosen, kTISPropertyInputSourceID as CFString)
    let selected = TISSelectInputSource(chosen) == noErr
    if selected {
      rememberCurrent(chosenID, !currentIsRoman)
    }
    return selected
  }

  /// Put the local input source back after this Mac swallowed a Caps Lock
  /// press that belonged to the remote. Only called while the guard window is
  /// active, so deliberate local input-source changes are left alone.
  @discardableResult
  static func restoreInputSource(id: String) -> Bool {
    guard Thread.isMainThread else { return false }
    guard currentInputSourceID() != id else { return true }
    let restored = selectInputSource(id: id)
    if restored {
      let current = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
      rememberCurrent(id, isRoman(current))
    }
    return restored
  }
}
