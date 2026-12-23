// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import Carbon
import CoreGraphics
import Foundation
import IOKit.hidsystem

/// macOS sends the physical Caps Lock press and release as a system-defined
/// auxiliary-key event (`NX_SYSDEFINED`). Its subtype and data1 live in CGEvent
/// fields not exposed by CoreGraphics; reading them directly avoids
/// `NSEvent(cgEvent:)`, which interprets Caps Lock as an input-source change.
enum CapsLockEvent {
  static let keyCode = CGKeyCode(kVK_CapsLock)
  static let type = UInt32(NX_SYSDEFINED)

  // CGEvent private fields used by system-defined events (subtype / data1 /
  // data2), matching what WindowServer emits for physical aux keys.
  private static let subtypeField = CGEventField(rawValue: 83)!
  private static let data1Field = CGEventField(rawValue: 149)!
  private static let data2Field = CGEventField(rawValue: 150)!

  static func transition(_ event: CGEvent) -> (down: Bool, repeating: Bool)? {
    guard event.type.rawValue == type else { return nil }
    guard event.getIntegerValueField(subtypeField) == Int64(NX_SUBTYPE_AUX_CONTROL_BUTTONS) else {
      return nil
    }
    let data1 = event.getIntegerValueField(data1Field)
    guard (data1 >> 16) & 0xffff == Int64(NX_KEYTYPE_CAPS_LOCK) else { return nil }
    switch (data1 >> 8) & 0xff {
    case Int64(NX_KEYDOWN): return (true, data1 & 1 != 0)
    case Int64(NX_KEYUP): return (false, false)
    default: return nil
    }
  }

  /// Native Caps Lock transition used only for the long-press path or by
  /// diagnostics; ordinary lock state and the input-source switch go through
  /// `CapsLockSupport`.
  static func make(down: Bool) -> CGEvent? {
    guard let event = CGEvent(source: nil) else { return nil }
    event.type = CGEventType(rawValue: type)!
    event.flags = CGEventFlags(rawValue: down ? 0xA00 : 0xB00)
    let transition = down ? NX_KEYDOWN : NX_KEYUP
    let data1 = Int64(NX_KEYTYPE_CAPS_LOCK) << 16 | Int64(transition) << 8
    event.setIntegerValueField(subtypeField, value: Int64(NX_SUBTYPE_AUX_CONTROL_BUTTONS))
    event.setIntegerValueField(data1Field, value: data1)
    event.setIntegerValueField(data2Field, value: -1)
    return event
  }
}
