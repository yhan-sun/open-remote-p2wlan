// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package lan

import (
	"net"
	"testing"
)

func linkNet(t *testing.T, address, mask string) *net.IPNet {
	t.Helper()
	ip := net.ParseIP(address).To4()
	m := net.ParseIP(mask).To4()
	if ip == nil || m == nil {
		t.Fatalf("invalid address %q or mask %q", address, mask)
	}
	return &net.IPNet{IP: ip, Mask: net.IPMask(m)}
}

func p2wlanTrust(t *testing.T) trustedLink {
	t.Helper()
	nw := parseNetwork(p2wlanDefaultNetwork)
	if nw == nil {
		t.Fatal("default P2WLAN network did not parse")
	}
	return trustedLink{names: []string{"p2wlan"}, nets: []*net.IPNet{nw}}
}

func TestPointToPointLinksFollowTrust(t *testing.T) {
	trust := p2wlanTrust(t)
	p2wlan := linkInterface{
		name:  "utun4",
		flags: net.FlagUp | net.FlagPointToPoint,
		nets:  []*net.IPNet{linkNet(t, "10.20.0.5", "255.255.0.0")},
	}
	if !linkAllowed(net.ParseIP("10.20.0.6"), []linkInterface{p2wlan}, trust) {
		t.Fatal("P2WLAN peer denied")
	}
	if linkAllowed(net.ParseIP("10.20.0.5"), []linkInterface{p2wlan}, trust) {
		t.Fatal("P2WLAN self address accepted")
	}
	if linkAllowed(net.ParseIP("10.21.0.6"), []linkInterface{p2wlan}, trust) {
		t.Fatal("peer outside P2WLAN subnet accepted")
	}
	hostRoute := linkInterface{
		name:  "utun6",
		flags: net.FlagUp | net.FlagPointToPoint,
		nets:  []*net.IPNet{linkNet(t, "10.20.0.5", "255.255.255.255")},
	}
	if !linkAllowed(net.ParseIP("10.20.0.6"), []linkInterface{hostRoute}, trust) {
		t.Fatal("host-route P2WLAN interface denied its peer")
	}
	other := linkInterface{
		name:  "utun5",
		flags: net.FlagUp | net.FlagPointToPoint,
		nets:  []*net.IPNet{linkNet(t, "192.168.99.5", "255.255.255.0")},
	}
	if linkAllowed(net.ParseIP("192.168.99.6"), []linkInterface{other}, trust) {
		t.Fatal("untrusted tunnel accepted")
	}
	named := linkInterface{
		name:  "p2wlan0",
		flags: net.FlagUp | net.FlagPointToPoint,
		nets:  []*net.IPNet{linkNet(t, "10.77.0.5", "255.255.0.0")},
	}
	if !linkAllowed(net.ParseIP("10.77.0.6"), []linkInterface{named}, trust) {
		t.Fatal("named P2WLAN interface denied its peer")
	}
}

func TestOrdinaryLANIsUnchanged(t *testing.T) {
	trust := p2wlanTrust(t)
	ethernet := linkInterface{
		name:  "en0",
		flags: net.FlagUp,
		nets:  []*net.IPNet{linkNet(t, "192.168.1.5", "255.255.255.0")},
	}
	if !linkAllowed(net.ParseIP("192.168.1.6"), []linkInterface{ethernet}, trust) {
		t.Fatal("ordinary LAN peer denied")
	}
	if linkAllowed(net.ParseIP("192.168.2.6"), []linkInterface{ethernet}, trust) {
		t.Fatal("off-subnet peer accepted")
	}
	if linkAllowed(net.ParseIP("8.8.8.8"), []linkInterface{ethernet}, trust) {
		t.Fatal("public address accepted")
	}
	if linkAllowed(net.ParseIP("100.100.1.2"), []linkInterface{ethernet}, trust) {
		t.Fatal("carrier-grade NAT address accepted")
	}
	loopback := linkInterface{
		name:  "lo0",
		flags: net.FlagUp | net.FlagLoopback,
		nets:  []*net.IPNet{linkNet(t, "127.0.0.1", "255.0.0.0")},
	}
	if linkAllowed(net.ParseIP("127.0.0.2"), []linkInterface{loopback}, trust) {
		t.Fatal("loopback accepted")
	}
}

func TestTrustedLinkConfiguration(t *testing.T) {
	t.Setenv("OPENREMOTE_LAN_TRUSTED", "utun7, 10.50.0.0/16, p2wlan")
	trust := trustedLinks()
	if !trust.contains(net.ParseIP("10.50.1.2")) {
		t.Fatal("configured subnet missing")
	}
	if !trust.contains(net.ParseIP("10.20.1.2")) {
		t.Fatal("default P2WLAN subnet missing")
	}
	want := map[string]bool{"utun7": false, "p2wlan": false}
	for _, name := range trust.names {
		if _, ok := want[name]; ok {
			want[name] = true
		}
	}
	for name, found := range want {
		if !found {
			t.Fatalf("interface name %q missing", name)
		}
	}
}
