// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package lan

import (
	"context"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
)

func hasScanCandidate(candidates []net.IP, want string) bool {
	for _, ip := range candidates {
		if ip.String() == want {
			return true
		}
	}
	return false
}

func TestScanCandidatesBoundsAndExclusions(t *testing.T) {
	trust := p2wlanTrust(t)
	links := []linkInterface{
		{name: "utun4", flags: net.FlagUp | net.FlagPointToPoint, nets: []*net.IPNet{linkNet(t, "10.20.5.7", "255.255.0.0")}},
		{name: "utun9", flags: net.FlagUp | net.FlagPointToPoint, nets: []*net.IPNet{linkNet(t, "192.168.9.2", "255.255.255.0")}},
		{name: "en0", flags: net.FlagUp, nets: []*net.IPNet{linkNet(t, "192.168.1.2", "255.255.255.0")}},
	}
	candidates := scanCandidates(links, trust, nil)
	for _, want := range []string{"10.20.0.1", "10.20.1.255", "10.20.5.1", "10.20.5.6", "10.20.5.254"} {
		if !hasScanCandidate(candidates, want) {
			t.Fatalf("candidate %s missing", want)
		}
	}
	for _, excluded := range []string{"10.20.5.7", "10.20.2.1", "192.168.9.2", "192.168.1.2"} {
		if hasScanCandidate(candidates, excluded) {
			t.Fatalf("unexpected candidate %s", excluded)
		}
	}
}

func TestScanCandidatesConfiguredCIDR(t *testing.T) {
	trust := p2wlanTrust(t)
	links := []linkInterface{
		{name: "utun4", flags: net.FlagUp | net.FlagPointToPoint, nets: []*net.IPNet{linkNet(t, "10.20.5.7", "255.255.0.0")}},
	}
	configured := []*net.IPNet{parseNetwork("10.20.5.0/29")}
	candidates := scanCandidates(links, trust, configured)
	if len(candidates) != 6 {
		t.Fatalf("got %d candidates, want 6: %v", len(candidates), candidates)
	}
	if !hasScanCandidate(candidates, "10.20.5.1") || hasScanCandidate(candidates, "10.20.5.0") {
		t.Fatalf("unexpected configured candidates: %v", candidates)
	}
}

func TestConfiguredScanOptions(t *testing.T) {
	t.Setenv("OPENREMOTE_LAN_SCAN", "off")
	if _, disabled := configuredScanNets(); !disabled {
		t.Fatal("off did not disable the scan")
	}
	t.Setenv("OPENREMOTE_LAN_SCAN", "10.20.0.0/16, not-a-cidr")
	nets, disabled := configuredScanNets()
	if disabled || len(nets) != 1 {
		t.Fatalf("unexpected configured nets: %v disabled=%v", nets, disabled)
	}
}

func TestP2WLANStatusTargets(t *testing.T) {
	var gotAuth string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotAuth = r.Header.Get("Authorization")
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"peers":[{"virtual_ip":"10.20.0.5","online":true},{"virtual_ip":"10.20.0.9","online":false},{"virtual_ip":"bad","online":true},{"virtual_ip":"10.20.0.5","online":true},{"virtual_ip":"10.20.0.8","online":true}]}`))
	}))
	defer server.Close()
	tokenFile := filepath.Join(t.TempDir(), "p2wlan-daemon.diag-auth")
	if err := os.WriteFile(tokenFile, []byte("secret-token\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("OPENREMOTE_P2WLAN_STATUS", server.URL+"/status")
	t.Setenv("OPENREMOTE_P2WLAN_TOKEN_FILE", tokenFile)
	targets := p2wlanStatusTargets(context.Background())
	if gotAuth != "Bearer secret-token" {
		t.Fatalf("authorization header = %q", gotAuth)
	}
	if len(targets) != 2 || targets[0].String() != "10.20.0.5" || targets[1].String() != "10.20.0.8" {
		t.Fatalf("unexpected targets: %v", targets)
	}
}

func TestP2WLANStatusRejectsNonLoopback(t *testing.T) {
	t.Setenv("OPENREMOTE_P2WLAN_STATUS", "http://192.0.2.1:39277/status")
	t.Setenv("OPENREMOTE_P2WLAN_TOKEN_FILE", filepath.Join(t.TempDir(), "missing"))
	if targets := p2wlanStatusTargets(context.Background()); len(targets) != 0 {
		t.Fatalf("non-loopback endpoint accepted: %v", targets)
	}
}

func TestConfiguredLANPort(t *testing.T) {
	t.Setenv("OPENREMOTE_LAN_PORT", "")
	if port, err := configuredLANPort(); err != nil || port != defaultLANPort {
		t.Fatalf("default port = %d, err=%v", port, err)
	}
	t.Setenv("OPENREMOTE_LAN_PORT", "0")
	if port, err := configuredLANPort(); err != nil || port != 0 {
		t.Fatalf("ephemeral port = %d, err=%v", port, err)
	}
	t.Setenv("OPENREMOTE_LAN_PORT", "52101")
	if port, err := configuredLANPort(); err != nil || port != 52101 {
		t.Fatalf("configured port = %d, err=%v", port, err)
	}
	t.Setenv("OPENREMOTE_LAN_PORT", "70000")
	if _, err := configuredLANPort(); err == nil {
		t.Fatal("out-of-range port accepted")
	}
}
