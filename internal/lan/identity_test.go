// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package lan

import (
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

func TestFileSeedIsStableAndOwnerOnly(t *testing.T) {
	home := t.TempDir()
	if runtime.GOOS == "darwin" || runtime.GOOS == "linux" {
		t.Setenv("HOME", home)
		t.Setenv("XDG_CONFIG_HOME", "")
	}
	id := strings.Repeat("a", 32)
	first, err := fileSeed(id)
	if err != nil {
		t.Fatal(err)
	}
	second, err := fileSeed(id)
	if err != nil {
		t.Fatal(err)
	}
	if first == "" || first != second || len(first) != 64 {
		t.Fatalf("seed = %q then %q", first, second)
	}
	dir, err := os.UserConfigDir()
	if err != nil {
		t.Fatal(err)
	}
	dir = filepath.Join(dir, "OpenRemote", "LAN")
	if st, err := os.Stat(dir); err != nil || st.Mode().Perm() != 0o700 {
		t.Fatalf("dir mode = %v, err = %v", st, err)
	}
	if st, err := os.Stat(filepath.Join(dir, id+".key")); err != nil || st.Mode().Perm() != 0o600 {
		t.Fatalf("file mode = %v, err = %v", st, err)
	}
}
