// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

// The login window is a separate, optional paired endpoint. It never imports
// desktop keys, can have only one controller, and has no account/relay path.
package lan

import (
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"net"
	"net/http"
	"time"
)

type LoginGrant struct {
	Host Device
	Peer Device
	Seed []byte
}

func loginRequest(h hello, trusted, enrolling bool) bool {
	if enrolling {
		return h.Kind == "probe" || h.Kind == "pair"
	}
	return trusted && (h.Kind == "probe" || h.Kind == "session" && roleFor(h.Mode) == "host")
}

func (g LoginGrant) Valid() bool {
	if !g.Host.valid() || (g.Host.Platform != "windows" && g.Host.Platform != "macos") ||
		!g.Peer.valid() || !validKey.MatchString(g.Peer.Pin) || g.Host.ID == g.Peer.ID ||
		g.Peer.Pin == g.Host.Pin || len(g.Seed) != ed25519.SeedSize {
		return false
	}
	k := ed25519.NewKeyFromSeed(g.Seed)
	defer clear(k)
	return hex.EncodeToString(k.Public().(ed25519.PublicKey)) == g.Host.Pin
}

func lanPort(b []byte) int {
	return 40000 + int(binary.BigEndian.Uint16(b))%9000
}

// Keep the paired address stable across boots. Never fall back to an
// ephemeral port if another process is using the enrollment address.
func (n *node) loginListen() (net.Listener, error) {
	n.loginOnly = true
	n.routable = func(net.IP) bool { return false }
	n.internet = func(net.IP) bool { return false }
	pin, _ := hex.DecodeString(n.self.Pin)
	port := lanPort(pin)
	l, err := net.ListenTCP("tcp4", &net.TCPAddr{Port: port})
	if err != nil {
		return nil, err
	}
	go func() {
		slots := make(chan struct{}, 4)
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			select {
			case slots <- struct{}{}:
				go func() { defer func() { <-slots }(); _ = n.serve(c) }()
			default:
				c.Close()
			}
		}
	}()
	return l, nil
}

// PairLogin uses the normal LAN transcript and two-sided comparison, only
// while an administrator explicitly has the setup dialog open. No capture or
// other host worker is registered during setup.
func PairLogin(parent context.Context, name, platform string, announce func(int), compare func(string) bool) (LoginGrant, error) {
	ctx, cancel := context.WithTimeout(parent, 3*time.Minute)
	defer cancel()
	seed := make([]byte, ed25519.SeedSize)
	rand.Read(seed)
	defer clear(seed)
	id := make([]byte, 16)
	rand.Read(id)
	ch := make(chan event, 4)
	n, err := newNode(ctx, command{Device: Device{ID: hex.EncodeToString(id), Name: name, Platform: platform}, Seed: hex.EncodeToString(seed), Visible: true}, func(e event) {
		if e["kind"] == "confirm" || e["kind"] == "paired" || e["kind"] == "dismiss" {
			select {
			case ch <- e:
			case <-ctx.Done():
			}
		}
	})
	if err != nil {
		return LoginGrant{}, err
	}
	defer n.close()
	l, err := n.loginListen()
	if err != nil {
		return LoginGrant{}, err
	}
	defer l.Close()
	announce(l.Addr().(*net.TCPAddr).Port)
	for {
		select {
		case <-ctx.Done():
			return LoginGrant{}, ctx.Err()
		case e := <-ch:
			switch e["kind"] {
			case "confirm":
				if !compare(e["code"].(string)) {
					return LoginGrant{}, errDeclined
				}
				n.mu.Lock()
				p := n.pending[e["id"].(string)]
				n.mu.Unlock()
				if p == nil {
					return LoginGrant{}, errDenied
				}
				select {
				case p <- true:
				case <-ctx.Done():
					return LoginGrant{}, ctx.Err()
				}
			case "paired":
				return LoginGrant{Host: n.self, Peer: e["device"].(Device), Seed: append([]byte(nil), seed...)}, nil
			case "dismiss":
				return LoginGrant{}, errDenied
			}
		}
	}
}

// ServeLogin gives the existing agent only a local host capability. LAN mTLS
// and the controller's enrolled public key are checked before every request.
func ServeLogin(parent context.Context, g LoginGrant, host func(context.Context, string, string) error) error {
	if !g.Valid() {
		return errors.New("invalid login-screen enrollment")
	}
	ctx, cancel := context.WithCancel(parent)
	defer cancel()
	n, err := newNode(ctx, command{Device: g.Host, Seed: hex.EncodeToString(g.Seed), Peers: []Device{g.Peer}}, func(event) {})
	if err != nil {
		return err
	}
	n.automatic[g.Peer.ID] = true
	defer n.close()
	l, err := n.loginListen()
	if err != nil {
		return fmt.Errorf("login listener: %w", err)
	}
	defer l.Close()
	local, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	defer local.Close()
	mux := http.NewServeMux()
	mux.HandleFunc("/api/account/host", n.bridge)
	s := http.Server{Handler: mux, ReadHeaderTimeout: 5 * time.Second, MaxHeaderBytes: 8192}
	defer s.Close()
	go func() { _ = s.Serve(local); cancel() }()
	return host(ctx, "http://"+local.Addr().String(), n.hostToken)
}
