// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package winsvc

import "strings"

// Both versions of the per-user installer may be upgraded to a machine
// install. Only migrate the exact launch commands written by the app.
func migratedLoginCommand(value, oldApp, newApp string) (string, bool) {
	const login = " --launch-at-login"
	quoted := `"` + oldApp + `"`
	if !strings.EqualFold(value, quoted) && !strings.EqualFold(value, quoted+login) {
		return "", false
	}
	return `"` + newApp + `"` + login, true
}
