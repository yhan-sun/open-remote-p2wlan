// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package rtc

import (
	"context"
	"errors"
	"fmt"
	"net"
	"runtime"
	"sync/atomic"
	"testing"
	"time"

	sigproto "github.com/pepedd864/open-remote/internal/signal/proto"
	"github.com/pion/transport/v5"
	"github.com/pion/webrtc/v4"
)

func resetPlatformNetState(t *testing.T) {
	t.Helper()
	origIfaces := anetInterfacesFunc
	origAddrs := anetInterfaceAddrsByInterfaceFunc
	SetPlatformInterfaceProvider(nil)
	SetPlatformInterfaces(nil)
	t.Cleanup(func() {
		SetPlatformInterfaceProvider(nil)
		SetPlatformInterfaces(nil)
		anetInterfacesFunc = origIfaces
		anetInterfaceAddrsByInterfaceFunc = origAddrs
	})
}

func TestParsePlatformInterfaces(t *testing.T) {
	raw := `[
		{
			"name": "wlan0",
			"index": 12,
			"mtu": 0,
			"up": true,
			"broadcast": true,
			"multicast": true,
			"hardwareAddr": "02:11:22:33:44:55",
			"addrs": ["192.168.1.23/24", "192.168.1.23/24", "fe80::1234%wlan0/64", "2001:db8::42/64", "invalid"]
		},
		{
			"name": "wlan0",
			"index": 0,
			"mtu": 1480,
			"up": true,
			"addrs": ["192.168.1.23/24", "10.0.0.8"]
		},
		{
			"name": "rmnet_data0",
			"index": 0,
			"mtu": 1400,
			"up": true,
			"pointToPoint": true,
			"addrs": ["100.64.2.9/32"]
		},
		{
			"name": "lo",
			"index": 1,
			"mtu": 65536,
			"up": true,
			"loopback": true,
			"addrs": ["127.0.0.1/8", "::1"]
		},
		{"name": "   ", "addrs": ["10.1.1.1/24"]}
	]`
	ifaces, err := ParsePlatformInterfaces([]byte(raw))
	if err != nil {
		t.Fatalf("ParsePlatformInterfaces failed: %v", err)
	}
	if len(ifaces) != 3 {
		t.Fatalf("got %d interfaces, want 3", len(ifaces))
	}

	wlan := ifaces[0]
	if wlan.Name != "wlan0" || wlan.Index != 12 || wlan.MTU != 1480 {
		t.Fatalf("unexpected wlan0 metadata: %+v", wlan.Interface)
	}
	if wlan.Flags&(net.FlagUp|net.FlagBroadcast|net.FlagMulticast) != net.FlagUp|net.FlagBroadcast|net.FlagMulticast {
		t.Fatalf("unexpected wlan0 flags: %v", wlan.Flags)
	}
	if wlan.HardwareAddr.String() != "02:11:22:33:44:55" {
		t.Fatalf("unexpected MAC: %q", wlan.HardwareAddr.String())
	}
	addrs, err := wlan.Addrs()
	if err != nil {
		t.Fatalf("wlan0.Addrs failed: %v", err)
	}
	if len(addrs) != 4 {
		t.Fatalf("got %d wlan0 addrs (%v), want 4", len(addrs), addrs)
	}
	// Host IP must be preserved (not masked to 192.168.1.0/24).
	ipNet, ok := addrs[0].(*net.IPNet)
	if !ok {
		t.Fatalf("addr[0] is %T, want *net.IPNet", addrs[0])
	}
	if ipNet.String() != "192.168.1.23/24" {
		t.Fatalf("addr[0] = %q, want 192.168.1.23/24", ipNet.String())
	}
	if ip, _, err := net.ParseCIDR(addrs[0].String()); err != nil || !ip.Equal(net.ParseIP("192.168.1.23")) {
		t.Fatalf("ParseCIDR(%q) = %v, %v", addrs[0].String(), ip, err)
	}
	if !ipNet.Contains(net.ParseIP("192.168.1.99")) {
		t.Fatalf("subnet %s should contain 192.168.1.99", ipNet)
	}
	// Bare IPv4 should become /32.
	if addrs[3].String() != "10.0.0.8/32" {
		t.Fatalf("addr[3] = %q, want 10.0.0.8/32", addrs[3].String())
	}

	rmnet := ifaces[1]
	// Index 1 is taken by lo, so synthetic index must not collide with 1 or 12.
	if rmnet.Index <= 0 || rmnet.Index == 1 || rmnet.Index == 12 {
		t.Fatalf("rmnet got colliding synthetic index %d", rmnet.Index)
	}
	if rmnet.Flags&net.FlagPointToPoint == 0 {
		t.Fatalf("rmnet missing FlagPointToPoint: %v", rmnet.Flags)
	}

	lo := ifaces[2]
	if lo.Name != "lo" || lo.Index != 1 || lo.Flags&net.FlagLoopback == 0 {
		t.Fatalf("unexpected lo interface: %+v", lo.Interface)
	}

	empty, err := ParsePlatformInterfaces([]byte("[]"))
	if err != nil || len(empty) != 0 {
		t.Fatalf("empty JSON = (%v, %v), want empty nil err", empty, err)
	}
	if _, err := ParsePlatformInterfaces([]byte("{bad")); err == nil {
		t.Fatal("expected error for malformed JSON")
	}
}

func TestSystemInterfacesPriorityAndFallback(t *testing.T) {
	resetPlatformNetState(t)

	netlinkErr := errors.New("route ip+net: netlinkrib: permission denied")
	var anetCalls atomic.Int32
	anetInterfacesFunc = func() ([]net.Interface, error) {
		anetCalls.Add(1)
		return nil, netlinkErr
	}
	anetInterfaceAddrsByInterfaceFunc = func(*net.Interface) ([]net.Addr, error) {
		return nil, netlinkErr
	}

	// 1. Neither provider nor anet available -> returns error.
	if _, err := SystemInterfaces(); !errors.Is(err, netlinkErr) {
		t.Fatalf("expected netlinkErr without provider, got %v", err)
	}

	// 2. Provider returns interfaces -> preferred without touching anet.
	anetCalls.Store(0)
	providerData := `[{"name":"wlan0","index":5,"mtu":1500,"up":true,"multicast":true,"addrs":["192.168.10.20/24"]}]`
	var failProvider atomic.Bool
	SetPlatformInterfaceProvider(func() ([]*transport.Interface, error) {
		if failProvider.Load() {
			return nil, errors.New("bridge temporarily unavailable")
		}
		return ParsePlatformInterfaces([]byte(providerData))
	})

	ifaces, err := SystemInterfaces()
	if err != nil {
		t.Fatalf("SystemInterfaces failed: %v", err)
	}
	if anetCalls.Load() != 0 {
		t.Fatalf("expected 0 anet calls when provider succeeds, got %d", anetCalls.Load())
	}
	if len(ifaces) != 1 || ifaces[0].Name != "wlan0" {
		t.Fatalf("unexpected interfaces: %+v", ifaces)
	}
	addrs, err := SystemInterfaceAddrs()
	if err != nil || len(addrs) != 1 || addrs[0].String() != "192.168.10.20/24" {
		t.Fatalf("SystemInterfaceAddrs = (%v, %v)", addrs, err)
	}

	// 3. Provider temporarily fails while anet still fails -> falls back to cached snapshot.
	failProvider.Store(true)
	ifaces, err = SystemInterfaces()
	if err != nil {
		t.Fatalf("expected cached snapshot fallback, got error: %v", err)
	}
	if len(ifaces) != 1 || ifaces[0].Name != "wlan0" {
		t.Fatalf("unexpected snapshot interfaces: %+v", ifaces)
	}

	// 4. Provider returns empty list while anet succeeds -> falls back to anet.
	SetPlatformInterfaces(nil)
	SetPlatformInterfaceProvider(func() ([]*transport.Interface, error) {
		return nil, nil
	})
	anetInterfacesFunc = func() ([]net.Interface, error) {
		return []net.Interface{{Index: 2, MTU: 1500, Name: "eth0", Flags: net.FlagUp}}, nil
	}
	anetInterfaceAddrsByInterfaceFunc = func(*net.Interface) ([]net.Addr, error) {
		return []net.Addr{&net.IPNet{IP: net.ParseIP("10.1.2.3"), Mask: net.CIDRMask(24, 32)}}, nil
	}
	ifaces, err = SystemInterfaces()
	if err != nil || len(ifaces) != 1 || ifaces[0].Name != "eth0" {
		t.Fatalf("expected anet fallback on empty provider, got (%+v, %v)", ifaces, err)
	}

	// 5. Provider succeeds with empty list while anet fails and no snapshot -> empty slice, no error.
	anetInterfacesFunc = func() ([]net.Interface, error) {
		return nil, netlinkErr
	}
	ifaces, err = SystemInterfaces()
	if err != nil || len(ifaces) != 0 {
		t.Fatalf("expected empty slice without error when provider succeeded empty, got (%+v, %v)", ifaces, err)
	}
}

func TestPlatformNetPeerConnectionWhenNetlinkDenied(t *testing.T) {
	resetPlatformNetState(t)

	netlinkErr := errors.New("route ip+net: netlinkrib: permission denied")
	anetInterfacesFunc = func() ([]net.Interface, error) {
		return nil, netlinkErr
	}
	anetInterfaceAddrsByInterfaceFunc = func(*net.Interface) ([]net.Addr, error) {
		return nil, netlinkErr
	}

	loName := "lo"
	if runtime.GOOS == "darwin" {
		loName = "lo0"
	}
	loOnlyJSON := fmt.Sprintf(`[{"name":%q,"index":1,"mtu":65536,"up":true,"loopback":true,"addrs":["127.0.0.1/8"]}]`, loName)
	withWlanJSON := fmt.Sprintf(`[{"name":%q,"index":1,"mtu":65536,"up":true,"loopback":true,"addrs":["127.0.0.1/8"]},{"name":"wlan0","index":7,"mtu":1500,"up":true,"addrs":["192.168.50.10/24"]}]`, loName)

	currentJSON := atomic.Value{}
	currentJSON.Store(loOnlyJSON)
	SetPlatformInterfaceProvider(func() ([]*transport.Interface, error) {
		return ParsePlatformInterfaces([]byte(currentJSON.Load().(string)))
	})

	// Verify platformNet picks up dynamic interface updates and supports lookup helpers.
	pn := newPlatformNet()
	if byName, err := pn.InterfaceByName(loName); err != nil || byName.Name != loName {
		t.Fatalf("InterfaceByName(%s) = (%v, %v)", loName, byName, err)
	}
	if byIdx, err := pn.InterfaceByIndex(1); err != nil || byIdx.Name != loName {
		t.Fatalf("InterfaceByIndex(1) = (%v, %v)", byIdx, err)
	}
	currentJSON.Store(withWlanJSON)
	if byName, err := pn.InterfaceByName("wlan0"); err != nil || byName.Index != 7 {
		t.Fatalf("updated InterfaceByName(wlan0) = (%v, %v)", byName, err)
	}

	// Switch back to loopback only for an isolated local PeerConnection exchange.
	currentJSON.Store(loOnlyJSON)

	// Path A: ConfigureSettings alone (covers LAN, file transfer, and terminal paths).
	makePC := func(withInitialNet bool) *webrtc.PeerConnection {
		se := webrtc.SettingEngine{}
		ConfigureSettings(&se, true, false, 65536)
		if withInitialNet {
			ConfigureNomination(&se, sigproto.Message{
				Trickle:    true,
				ICERestart: true,
			}, true)
		}
		se.SetNetworkTypes([]webrtc.NetworkType{webrtc.NetworkTypeUDP4})
		se.SetIPFilter(func(ip net.IP) bool { return ip.To4() != nil && ip.IsLoopback() })
		pc, err := webrtc.NewAPI(webrtc.WithSettingEngine(se)).NewPeerConnection(webrtc.Configuration{})
		if err != nil {
			t.Fatalf("NewPeerConnection(withInitialNet=%v) failed: %v", withInitialNet, err)
		}
		t.Cleanup(func() { _ = pc.Close() })
		return pc
	}

	offerer := makePC(false)
	answerer := makePC(true)

	gotMsg := make(chan string, 1)
	answerer.OnDataChannel(func(dc *webrtc.DataChannel) {
		dc.OnMessage(func(msg webrtc.DataChannelMessage) {
			gotMsg <- string(msg.Data)
		})
	})

	dc, err := offerer.CreateDataChannel("ping", nil)
	if err != nil {
		t.Fatalf("CreateDataChannel failed: %v", err)
	}
	dc.OnOpen(func() {
		_ = dc.SendText("netlink-free-ok")
	})

	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()

	offer, err := offerer.CreateOffer(nil)
	if err != nil {
		t.Fatalf("CreateOffer failed: %v", err)
	}
	if err := Gather(ctx, offerer, offer, 5*time.Second); err != nil {
		t.Fatalf("offerer Gather failed: %v", err)
	}
	if err := answerer.SetRemoteDescription(*offerer.LocalDescription()); err != nil {
		t.Fatalf("answerer SetRemoteDescription failed: %v", err)
	}
	answer, err := answerer.CreateAnswer(nil)
	if err != nil {
		t.Fatalf("CreateAnswer failed: %v", err)
	}
	if err := Gather(ctx, answerer, answer, 5*time.Second); err != nil {
		t.Fatalf("answerer Gather failed: %v", err)
	}
	if err := offerer.SetRemoteDescription(*answerer.LocalDescription()); err != nil {
		t.Fatalf("offerer SetRemoteDescription failed: %v", err)
	}

	select {
	case msg := <-gotMsg:
		if msg != "netlink-free-ok" {
			t.Fatalf("got %q, want netlink-free-ok", msg)
		}
	case <-ctx.Done():
		t.Fatal("timed out waiting for PeerConnection DataChannel message without netlink")
	}
}
