// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

// Package lan provides a local trust domain for OpenRemote. Only the TLS
// listener is reachable from the network. Native helpers talk to an authenticated
// loopback adapter; its capabilities never cross the LAN.
package lan

import (
	"bufio"
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math/big"
	"net"
	"net/http"
	"net/netip"
	"regexp"
	"runtime"
	"strings"
	"sync"
	"time"

	"github.com/pepedd864/open-remote/internal/devicetools"
	"github.com/pepedd864/open-remote/internal/signal/proto"
)

const MobileOrigin = "openremote://local-network-v1"
const protocol = "openremote-lan/1"

var validID = regexp.MustCompile("^[a-f0-9]{32}$")
var validKey = regexp.MustCompile("^[a-f0-9]{64}$")
var errDenied = errors.New("untrusted LAN connection")

type Device struct {
	ID       string `json:"id"`
	Name     string `json:"name"`
	Platform string `json:"platform"`
	Pin      string `json:"pin,omitempty"`
}

func (d Device) valid() bool {
	if !validID.MatchString(d.ID) || strings.TrimSpace(d.Name) == "" || len(d.Name) > 256 || strings.ContainsAny(d.Name, "\r\n\x00") {
		return false
	}
	switch d.Platform {
	case "macos", "windows", "linux", "ios", "android":
		return true
	}
	return false
}

type command struct {
	Ref       string                    `json:"ref"`
	Operation string                    `json:"operation"`
	Data      json.RawMessage           `json:"data"`
	Wake      devicetools.WakeInterface `json:"wake"`
	Kind      string                    `json:"kind"`
	Device    Device                    `json:"device"`
	Peers     []Device                  `json:"peers"`
	Seed      string                    `json:"seed"`
	Host      bool                      `json:"host"`
	Visible   bool                      `json:"visible"`
	Address   string                    `json:"address"`
	ID        string                    `json:"id"`
	Allow     bool                      `json:"allow"`
}
type event map[string]any
type identity struct {
	Device
	token string
}
type node struct {
	replies     map[string]chan json.RawMessage
	ctx         context.Context
	self        Device
	cert        tls.Certificate
	hostToken   string
	mu          sync.Mutex
	address     map[string]string
	peers       map[string]identity
	visible     bool
	active      map[net.Conn]string
	pending     map[string]chan bool
	pairSlot    chan struct{}
	lastPrompt  time.Time
	usage       string
	desktop     *desktopSession
	switching   bool
	workers     map[string]chan *worker
	terminals   map[string]chan *worker
	automatic   map[string]bool
	outMu       sync.Mutex
	send        func(event)
	allowed     func(net.IP) bool
	trustMu     sync.Mutex
	p2wlanNets  []*net.IPNet
	p2wlanPeers map[string]bool
}

func token() string          { b := make([]byte, 30); rand.Read(b); return "lan:" + hex.EncodeToString(b) }
func (n *node) emit(e event) { n.outMu.Lock(); defer n.outMu.Unlock(); n.send(e) }
func newNode(ctx context.Context, cmd command, send func(event)) (*node, error) {
	if cmd.Seed == "" && (runtime.GOOS == "linux" || runtime.GOOS == "darwin") && cmd.Device.valid() {
		saved, err := fileSeed(cmd.Device.ID)
		if err != nil {
			return nil, err
		}
		cmd.Seed = saved
	}
	seed, e := hex.DecodeString(cmd.Seed)
	if e != nil || len(seed) != ed25519.SeedSize || !cmd.Device.valid() {
		return nil, errDenied
	}
	key := ed25519.NewKeyFromSeed(seed)
	template := &x509.Certificate{
		SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: "OpenRemote"},
		NotBefore: time.Now().Add(-24 * time.Hour), NotAfter: time.Now().AddDate(10, 0, 0),
		KeyUsage: x509.KeyUsageDigitalSignature,
	}
	der, e := x509.CreateCertificate(rand.Reader, template, template, key.Public(), key)
	if e != nil {
		return nil, e
	}
	n := &node{
		self: cmd.Device, ctx: ctx, visible: cmd.Visible, hostToken: token(), send: send,
		cert:      tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key},
		address:   make(map[string]string),
		peers:     make(map[string]identity),
		active:    make(map[net.Conn]string),
		pending:   make(map[string]chan bool),
		pairSlot:  make(chan struct{}, 1),
		workers:   make(map[string]chan *worker),
		replies:   make(map[string]chan json.RawMessage),
		automatic: make(map[string]bool),
		terminals: make(map[string]chan *worker),
	}
	n.self.Pin = hex.EncodeToString(key.Public().(ed25519.PublicKey))
	n.allowed = n.linkAllowed
	for _, role := range []string{"host", "files", "terminal"} {
		n.workers[role] = make(chan *worker)
	}
	for _, d := range cmd.Peers {
		if d.valid() && d.ID != n.self.ID && validKey.MatchString(d.Pin) {
			n.peers[d.ID] = identity{d, token()}
		}
	}
	return n, nil
}
func (n *node) peer(id string) (identity, bool) {
	n.mu.Lock()
	defer n.mu.Unlock()
	p, ok := n.peers[id]
	return p, ok
}
func (n *node) open() bool { n.mu.Lock(); defer n.mu.Unlock(); return n.visible }
func (n *node) forget(id string) {
	n.mu.Lock()
	delete(n.peers, id)
	delete(n.automatic, id)
	delete(n.terminals, id)
	delete(n.address, id)
	for c, k := range n.active {
		if k == id {
			delete(n.active, c)
			c.Close()
		}
	}
	for _, ch := range n.pending {
		select {
		case ch <- false:
		default:
		}
	}
	n.mu.Unlock()
	n.emit(event{"kind": "forgot", "id": id})
}
func (n *node) runConn(c *tls.Conn, fn func(*wire) error) error {
	defer c.Close()
	c.SetDeadline(time.Now().Add(5 * time.Second))
	n.mu.Lock()
	if n.ctx.Err() != nil {
		n.mu.Unlock()
		return context.Canceled
	}
	n.active[c] = ""
	n.mu.Unlock()
	defer func() { n.mu.Lock(); delete(n.active, c); n.mu.Unlock() }()
	if err := c.HandshakeContext(n.ctx); err != nil {
		return err
	}
	st := c.ConnectionState()
	if st.NegotiatedProtocol != protocol || len(st.PeerCertificates) != 1 {
		return errDenied
	}
	public, ok := st.PeerCertificates[0].PublicKey.(ed25519.PublicKey)
	if !ok {
		return errDenied
	}
	w := &wire{Conn: c, scan: bufio.NewScanner(c), pin: hex.EncodeToString(public)}
	w.scan.Buffer(nil, proto.MessageLimit)
	return fn(w)
}
func (n *node) track(w *wire, id string) bool {
	n.mu.Lock()
	defer n.mu.Unlock()
	p, ok := n.peers[id]
	if !ok || p.Pin != w.pin {
		return false
	}
	n.active[w.Conn] = id
	return true
}
func (n *node) dial(address string, fn func(*wire) error) error {
	return n.dialWithTimeout(address, 3*time.Second, fn)
}

func (n *node) dialWithTimeout(address string, timeout time.Duration, fn func(*wire) error) error {
	addr, e := netip.ParseAddrPort(address)
	if e != nil || addr.Port() == 0 || !addr.Addr().Is4() || !n.allowed(net.IP(addr.Addr().AsSlice())) {
		return errDenied
	}
	d := net.Dialer{Timeout: timeout, KeepAlive: 10 * time.Second}
	c, e := d.DialContext(n.ctx, "tcp4", addr.String())
	if e != nil {
		return e
	}
	// Discovery has no PKI. TLS proves key possession. A session must match
	// both pins before any signaling; first pairing requires a human check.
	cfg := &tls.Config{MinVersion: tls.VersionTLS13, NextProtos: []string{protocol}, Certificates: []tls.Certificate{n.cert}, InsecureSkipVerify: true}
	return n.runConn(tls.Client(c, cfg), fn)
}

type wire struct {
	*tls.Conn
	scan *bufio.Scanner
	pin  string
}

func (w *wire) read(dst any) error {
	if !w.scan.Scan() {
		return io.EOF
	}
	return json.Unmarshal(w.scan.Bytes(), dst)
}
func (w *wire) write(v any) error {
	w.SetWriteDeadline(time.Now().Add(5 * time.Second))
	return json.NewEncoder(w).Encode(v)
}

type hello struct {
	Kind    string `json:"kind"`
	Device  Device `json:"device"`
	Target  string `json:"target,omitempty"`
	Mode    string `json:"mode,omitempty"`
	Profile string `json:"profile,omitempty"`
	Trusted bool   `json:"trusted,omitempty"`
	Usage   string `json:"usage,omitempty"`
}

func (n *node) serve(c net.Conn) error {
	if !n.allowed(c.RemoteAddr().(*net.TCPAddr).IP) {
		c.Close()
		return errDenied
	}
	cfg := &tls.Config{MinVersion: tls.VersionTLS13, NextProtos: []string{protocol}, ClientAuth: tls.RequireAnyClientCert, Certificates: []tls.Certificate{n.cert}}
	return n.runConn(tls.Server(c, cfg), func(w *wire) error {
		var h hello
		if w.read(&h) != nil || w.pin == n.self.Pin || !h.Device.valid() || h.Device.ID == n.self.ID || h.Device.Pin != w.pin {
			return errDenied
		}
		p, known := n.peer(h.Device.ID)
		trusted := known && p.Pin == w.pin
		if !trusted && !n.open() {
			return errDenied
		}
		switch h.Kind {
		case "probe", "pair":
			if h.Kind == "pair" && (!n.open() || h.Target != n.self.ID || known && !trusted) {
				return errDenied
			}
			if e := w.write(hello{Kind: h.Kind, Device: n.self, Trusted: trusted, Usage: n.usageFor(h.Device)}); e != nil {
				return e
			}
			if h.Kind == "pair" {
				return n.confirm(w, h.Device, true)
			}
			return nil
		case "service", "session":
			if !trusted || h.Target != n.self.ID || !n.track(w, p.ID) {
				return errDenied
			}
			if h.Kind == "service" {
				return n.handleService(w, p, h.Mode)
			}
			return n.incoming(w, p, h)
		}
		return errDenied
	})
}
func (n *node) discover(cmd command) error {
	return n.discoverWithTimeout(cmd, 3*time.Second)
}

func (n *node) discoverWithTimeout(cmd command, timeout time.Duration) error {
	return n.dialWithTimeout(cmd.Address, timeout, func(w *wire) error {
		if w.pin == n.self.Pin || cmd.Kind == "pair" && w.pin != cmd.Device.Pin {
			return errDenied
		}
		self := n.self
		if cmd.Kind == "probe" {
			n.mu.Lock()
			paired := false
			for _, p := range n.peers {
				if p.Pin == w.pin {
					paired = true
					break
				}
			}
			n.mu.Unlock()
			if !paired {
				self.Name = "OpenRemote"
				self.ID = token()[4:36]
			}
		}
		if e := w.write(hello{Kind: cmd.Kind, Device: self, Target: cmd.Device.ID}); e != nil {
			return e
		}
		var h hello
		if w.read(&h) != nil || h.Kind != cmd.Kind || !h.Device.valid() || h.Device.ID == n.self.ID || h.Device.Pin != w.pin {
			return errDenied
		}
		if cmd.Kind == "pair" {
			if h.Device.ID != cmd.Device.ID {
				return errDenied
			}
			if err := n.confirm(w, h.Device, false); err != nil {
				return err
			}
			n.mu.Lock()
			n.address[h.Device.ID] = cmd.Address
			n.mu.Unlock()
			return nil
		}
		p, known := n.peer(h.Device.ID)
		if known && p.Pin != w.pin {
			return errDenied
		}
		if known && h.Trusted {
			n.mu.Lock()
			n.address[h.Device.ID] = cmd.Address
			n.mu.Unlock()
		}
		usage := ""
		if known && h.Trusted && (h.Usage == "lan" || h.Usage == "account") {
			usage = h.Usage
		}
		n.emit(event{"kind": "seen", "device": h.Device, "address": cmd.Address, "trusted": known && h.Trusted, "usage": usage})
		return nil
	})
}
func (n *node) confirm(w *wire, d Device, incoming bool) error {
	select {
	case n.pairSlot <- struct{}{}:
		defer func() { <-n.pairSlot }()
	default:
		return errDenied
	}
	if incoming {
		if time.Since(n.lastPrompt) < 5*time.Second {
			return errDenied
		}
		n.lastPrompt = time.Now()
	}
	if old, ok := n.peer(d.ID); ok && old.Pin != w.pin {
		return errDenied
	}
	st := w.ConnectionState()
	// Both certificates and the specific TLS handshake are bound to the
	// comparison. Neither side sends the number over the network.
	a, b := n.self, d
	if incoming {
		a, b = b, a
	}
	transcript, _ := json.Marshal([]Device{a, b})
	material, e := st.ExportKeyingMaterial("EXPORTER-OpenRemote-pair-v1", transcript, 8)
	if e != nil {
		return e
	}
	code := fmt.Sprintf("%06d", binary.BigEndian.Uint64(material)%1000000)
	id := token()
	decision := make(chan bool, 1)
	n.mu.Lock()
	n.pending[id] = decision
	n.active[w.Conn] = d.ID
	n.mu.Unlock()
	defer func() { n.mu.Lock(); delete(n.pending, id); n.mu.Unlock(); n.emit(event{"kind": "dismiss", "id": id}) }()
	w.SetDeadline(time.Now().Add(65 * time.Second))
	n.emit(event{"kind": "confirm", "id": id, "device": d, "code": code, "incoming": incoming})
	// A peer may decline while the local confirmation UI is still open.
	// Read the remote decision immediately so a closed connection dismisses
	// both dialogs. Neither decision is sufficient on its own.
	remote := make(chan bool, 1)
	go func() {
		var answer string
		remote <- w.read(&answer) == nil && answer == "approve"
	}()
	local := decision
	timeout := time.NewTimer(60 * time.Second)
	defer timeout.Stop()
	for local != nil || remote != nil {
		select {
		case ok := <-local:
			if !ok || w.write("approve") != nil {
				return errDenied
			}
			local = nil
		case ok := <-remote:
			if !ok {
				return errDenied
			}
			remote = nil
		case <-n.ctx.Done():
			return n.ctx.Err()
		case <-timeout.C:
			return errDenied
		}
	}
	n.mu.Lock()
	if n.active[w.Conn] != d.ID || incoming && !n.visible {
		n.mu.Unlock()
		return errDenied
	}
	p := identity{d, token()}
	if old, ok := n.peers[d.ID]; ok {
		if old.Pin != d.Pin {
			n.mu.Unlock()
			return errDenied
		}
		p.token = old.token
	}
	delete(n.automatic, d.ID)
	n.peers[d.ID] = p
	n.mu.Unlock()
	n.emit(event{"kind": "paired", "device": d, "token": p.token, "incoming": incoming})
	return nil
}
func (n *node) close() {
	n.mu.Lock()
	defer n.mu.Unlock()
	for c := range n.active {
		c.Close()
	}
}

func Run(parent context.Context, in io.Reader, out io.Writer) error {
	return run(parent, in, out, true)
}

// RunController cannot be turned into a host by a mobile IPC command.
func RunController(parent context.Context, in io.Reader, out io.Writer) error {
	return run(parent, in, out, false)
}
func run(parent context.Context, in io.Reader, out io.Writer, allowHost bool) error {
	ctx, cancel := context.WithCancel(parent)
	defer cancel()
	scan := bufio.NewScanner(in)
	scan.Buffer(nil, 1<<20)
	var init command
	if !scan.Scan() || json.Unmarshal(scan.Bytes(), &init) != nil || init.Kind != "init" {
		return errDenied
	}
	enc := json.NewEncoder(out)
	n, err := newNode(ctx, init, func(e event) {
		if enc.Encode(e) != nil {
			cancel()
		}
	})
	if err != nil {
		return err
	}
	local, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	defer local.Close()
	svc := &http.Server{Handler: http.HandlerFunc(n.bridge), ReadHeaderTimeout: 5 * time.Second, MaxHeaderBytes: 8192}
	defer svc.Close()
	go svc.Serve(local)
	port := 0
	fixedPort, err := configuredLANPort()
	if err != nil {
		return err
	}
	slots := make(chan struct{}, 32)
	if allowHost && init.Host {
		listen := "0.0.0.0:0"
		if fixedPort > 0 {
			listen = fmt.Sprintf("0.0.0.0:%d", fixedPort)
		}
		l, err := net.Listen("tcp4", listen)
		if err != nil && listen != "0.0.0.0:0" {
			// Keep LAN mode usable with an ephemeral port when the
			// configured port is already taken.
			l, err = net.Listen("tcp4", "0.0.0.0:0")
		}
		if err != nil {
			return err
		}
		defer l.Close()
		port = l.Addr().(*net.TCPAddr).Port
		go func() {
			for {
				c, e := l.Accept()
				if e != nil {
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
	}
	defer n.close()
	go func() { <-ctx.Done(); n.close() }()
	origin := "http://" + local.Addr().String()
	bindings := map[string]string{}
	for _, d := range init.Peers {
		if p, ok := n.peer(d.ID); ok {
			bindings[d.ID] = p.token
		}
	}
	n.emit(event{"kind": "ready", "port": port, "origin": origin, "token": n.hostToken, "bindings": bindings})
	if allowHost && runtime.GOOS == "windows" {
		go n.browseLocal(slots)
	}
	if fixedPort > 0 {
		go n.scanVirtual(fixedPort)
	}
	for scan.Scan() {
		var cmd command
		if json.Unmarshal(scan.Bytes(), &cmd) != nil {
			continue
		}
		switch cmd.Kind {
		case "stop":
			return nil
		case "occupancy":
			n.reportUsage(cmd.Operation)
		case "visible":
			n.mu.Lock()
			n.visible = cmd.Visible
			n.mu.Unlock()
		case "auto":
			n.mu.Lock()
			if _, ok := n.peers[cmd.ID]; ok {
				n.automatic[cmd.ID] = cmd.Allow
			}
			n.mu.Unlock()
		case "forget":
			n.forget(cmd.ID)
		case "reply":
			n.mu.Lock()
			if ch := n.replies[cmd.Ref]; ch != nil {
				select {
				case ch <- cmd.Data:
				default:
				}
			}
			n.mu.Unlock()
		case "call":
			select {
			case slots <- struct{}{}:
				go func() { defer func() { <-slots }(); n.emit(n.call(cmd)) }()
			default:
				n.emit(event{"kind": "result", "ref": cmd.Ref, "id": cmd.ID})
			}
		case "answer":
			n.mu.Lock()
			if ch := n.pending[cmd.ID]; ch != nil {
				select {
				case ch <- cmd.Allow:
				default:
				}
			}
			n.mu.Unlock()
		case "probe", "pair":
			select {
			case slots <- struct{}{}:
				go func() {
					defer func() { <-slots }()
					if n.discover(cmd) != nil && cmd.Kind == "pair" {
						n.emit(event{"kind": "failed", "id": cmd.Device.ID})
					}
				}()
			default:
				if cmd.Kind == "pair" {
					n.emit(event{"kind": "failed", "id": cmd.Device.ID})
				}
			}
		}
	}
	return scan.Err()
}
