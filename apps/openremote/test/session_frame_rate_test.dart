// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:flutter_test/flutter_test.dart';
import 'package:openremote_app/pages/session/remote_models.dart';

void main() {
  test('default frame rate follows the display, at least 60', () {
    expect(defaultSessionFrameRate(0), 60);
    expect(defaultSessionFrameRate(60.000004), 60);
    expect(defaultSessionFrameRate(90), 90);
    expect(defaultSessionFrameRate(119.99), 120);
    expect(defaultSessionFrameRate(120.00001), 120);
    expect(defaultSessionFrameRate(144), 144);
    expect(defaultSessionFrameRate(150), 144);
    expect(defaultSessionFrameRate(75), 75);
    expect(defaultSessionFrameRate(165), 165);
    expect(defaultSessionFrameRate(188), 188);
    expect(defaultSessionFrameRate(200), 200);
    expect(defaultSessionFrameRate(240), 240);
    expect(defaultSessionFrameRate(48), 60);
    expect(streamDisplayFrameRate(240, 188000), 188);
    expect(streamDisplayFrameRate(240, 75000), 75);
    expect(streamDisplayFrameRate(240, 200000), 200);
  });
}
