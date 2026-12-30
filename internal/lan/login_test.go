// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package lan

import (
	"context"
	"crypto/ed25519"
	"encoding/hex"
	"strings"
	"testing"
)

func TestLoginRequestBoundaries(t *testing.T) {
	cmds := []hello{{Kind: "probe"}, {Kind: "pair"}, {Kind: "session", Mode: "control"}, {Kind: "session", Mode: "view"}, {Kind: "session", Mode: "files"}, {Kind: "session", Mode: "terminal"}, {Kind: "service", Mode: "restart"}, {Kind: "session", Mode: "display"}, {Kind: "session", Mode: ""}, {Kind: "unknown"}}
	for i, h := range cmds {
		for _, known := range []bool{false, true} {
			if loginRequest(h, known, true) != (i < 2) {
				t.Errorf("unexpected enrollment permission for %v", h)
			}
			if loginRequest(h, known, false) != (known && (i == 0 || i == 2 || i == 3)) {
				t.Errorf("unexpected login permission for %v", h)
			}
		}
	}
}

func TestInvalidLoginGrantDoesNotListen(t *testing.T) {
	seed := randBytes()
	k := ed25519.NewKeyFromSeed(seed)
	pin := hex.EncodeToString(k.Public().(ed25519.PublicKey))
	g := LoginGrant{Host: Device{ID: strings.Repeat("a", 32), Pin: pin, Name: "Login", Platform: "windows"}, Peer: Device{ID: strings.Repeat("b", 32), Pin: strings.Repeat("c", 64), Name: "controller", Platform: "macos"}, Seed: seed}
	if !g.Valid() {
		t.Fatal("valid enrollment rejected")
	}
	for _, bad := range []func(*LoginGrant){
		func(g *LoginGrant) { g.Peer.ID = g.Host.ID }, func(g *LoginGrant) { g.Host.Platform = "ios" },
		func(g *LoginGrant) { g.Peer.Pin = g.Host.Pin }, func(g *LoginGrant) { g.Seed = randBytes() },
		func(g *LoginGrant) { g.Seed = nil }, func(g *LoginGrant) { g.Peer.Pin = "" }, func(g *LoginGrant) { g.Host.Pin = "" }} {
		invalid := g
		bad(&invalid)
		if err := ServeLogin(t.Context(), invalid, func(context.Context, string, string) error { t.Fatal("invalid grant reached worker"); return nil }); err == nil {
			t.Fatal("accepted invalid grant")
		}
	}
}
