// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package winsvc

import "testing"

func TestMigratedLoginCommand(t *testing.T) {
	const old = `C:\Local Apps\OpenRemote.exe`
	const next = `C:\Program Files\OpenRemote\OpenRemote.exe`
	for _, value := range []string{`"c:\local apps\OpenRemote.exe"`, `"` + old + `" --launch-at-login`} {
		if got, ok := migratedLoginCommand(value, old, next); !ok || got != `"`+next+`" --launch-at-login` {
			t.Errorf("upgrade %q: got %q, %v", value, got, ok)
		}
	}
	for _, value := range []string{"", `"C:\Other\OpenRemote.exe"`, `"` + old + `" --custom`, `"` + old + `" --launch-at-login --extra`} {
		if _, ok := migratedLoginCommand(value, old, next); ok {
			t.Errorf("should leave %q alone", value)
		}
	}
}
