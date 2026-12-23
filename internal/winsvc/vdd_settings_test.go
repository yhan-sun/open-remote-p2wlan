// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package winsvc

import (
	"fmt"
	"strings"
	"testing"
)

func TestVDDSettingsXMLRefreshRatesAndLimit(t *testing.T) {
	for _, tc := range []struct {
		name   string
		width  int
		height int
		extra  [][2]int
	}{
		{name: "flagship", width: 1920, height: 1080},
		{name: "custom", width: 2560, height: 1600, extra: [][2]int{{1280, 720}}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			xml := vddSettingsXML(tc.width, tc.height, 1, tc.extra)
			if entries := strings.Count(xml, "<resolution>"); entries > MaxVDDSettingsEntries {
				t.Fatalf("resolution entries = %d, want <= %d", entries, MaxVDDSettingsEntries)
			}
			for _, rate := range []int{30, 60, 75, 90, 120, 144, 165, 188, 200, 240} {
				want := fmt.Sprintf("<width>%d</width>\n            <height>%d</height>\n            <refresh_rate>%d</refresh_rate>",
					tc.width, tc.height, rate)
				if !strings.Contains(xml, want) {
					t.Errorf("missing %dx%d@%d", tc.width, tc.height, rate)
				}
			}
			for _, preserve := range []string{"<width>1080</width>\n            <height>2340</height>", "<width>2360</width>\n            <height>1640</height>"} {
				if !strings.Contains(xml, preserve) {
					t.Errorf("preset percent ratio evicted: %s", preserve)
				}
			}
		})
	}
}
