// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package terminal

import (
	"bufio"
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/pepedd864/open-remote/internal/logging"
	"io"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/coder/websocket"
	"github.com/pepedd864/open-remote/internal/rtc"
	sigclient "github.com/pepedd864/open-remote/internal/signal/client"
	sigproto "github.com/pepedd864/open-remote/internal/signal/proto"
	"github.com/pion/webrtc/v4"
)

type start struct {
	Kind, Token, User, Source, Target string
	Device                            sigproto.Device
	RelayOnly                         bool
}
type sink struct {
	sync.Mutex
	enc *json.Encoder
}

func (s *sink) send(x any)      { s.Lock(); defer s.Unlock(); _ = s.enc.Encode(x) }
func (s *sink) failure(e error) { s.send(fail(e.Error())) }
func read(ctx context.Context, ws *websocket.Conn, kind string) (sigproto.Message, error) {
	msg, e := sigclient.Read(ctx, ws)
	if e != nil {
		return msg, e
	}
	if msg.Kind == "error" {
		return msg, errors.New(msg.Error)
	}
	if msg.Kind != kind {
		return msg, fmt.Errorf("终端信令异常 %s", msg.Kind)
	}
	return msg, nil
}
func dial(ctx context.Context, origin, role, token string) (*websocket.Conn, error) {
	wait, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	return sigclient.DialAuthorized(wait, origin, role, token)
}

// Run reads the authenticated local helper protocol. No credentials are
// forwarded over the terminal channel. A host dies with its owning app.
func Run(ctx context.Context, origin string, host, local bool, in io.Reader, out io.Writer) error {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	events := &sink{enc: json.NewEncoder(out)}
	scan := bufio.NewScanner(in)
	scan.Buffer(nil, 128<<10)
	var reg start
	if !scan.Scan() || json.Unmarshal(scan.Bytes(), &reg) != nil || reg.Token == "" {
		return errors.New("缺少终端登记信息")
	}
	lines := make(chan []byte, 128)
	go func() {
		defer cancel()
		for scan.Scan() {
			var kind struct{ Kind string }
			if json.Unmarshal(scan.Bytes(), &kind) != nil || kind.Kind == "stop" {
				return
			}
			select {
			case lines <- append([]byte(nil), scan.Bytes()...):
			case <-ctx.Done():
				return
			}
		}
	}()
	var err error
	if host {
		err = serve(ctx, origin, reg, local, lines, events)
	} else {
		err = connect(ctx, origin, reg, local, lines, events)
	}
	if err != nil && ctx.Err() == nil {
		events.failure(err)
	}
	return err
}

func serve(ctx context.Context, origin string, reg start, local bool, lines <-chan []byte, events *sink) error {
	if reg.User == "" || reg.Device.ID == "" || !reg.Device.Accepts {
		return errors.New("缺少终端被控设备登记信息")
	}
	dir, e := os.UserConfigDir()
	if e != nil {
		return e
	}
	namespace := origin
	if sigclient.LocalCapability(origin, reg.Token) {
		namespace = "openremote-lan"
	}
	key := sha256.Sum256([]byte(namespace + "\x00" + reg.User + "\x00" + reg.Device.ID))
	m, e := newManager(filepath.Join(dir, "OpenRemote", "Terminal", fmt.Sprintf("%x", key)), time.Now)
	if e != nil {
		return e
	}
	return serveSessions(ctx, origin, reg, local, lines, events, m)
}

func serveSessions(ctx context.Context, origin string, reg start, local bool, lines <-chan []byte, events *sink, m *manager) (err error) {
	ctx, cancel := context.WithCancel(ctx)
	var wg sync.WaitGroup
	var decisions sync.Map // random connection ID -> one-use chan bool
	defer func() {
		cancel()
		wg.Wait() // persist each disconnect before the final audit flush
		err = errors.Join(err, m.close())
	}()
	tick := time.NewTicker(2 * time.Second)
	defer tick.Stop()
	wg.Add(1)
	go func() {
		defer wg.Done()
		slots := make(chan bool, 8)
		for ctx.Err() == nil {
			select {
			case slots <- true:
			case <-ctx.Done():
				return
			}
			ws, req, err := listen(ctx, origin, reg, events)
			if err != nil {
				<-slots
				if ctx.Err() != nil {
					return
				}
				events.failure(err)
				select {
				case <-ctx.Done():
					return
				case <-time.After(5 * time.Second):
				}
				continue
			}
			wg.Add(1)
			go func() {
				defer wg.Done()
				defer func() { <-slots }()
				defer ws.CloseNow()
				// A decision belongs to this connection, whether the app can
				// verify access automatically or needs a local confirmation.
				id := uid()
				answer := make(chan bool, 1)
				decisions.Store(id, answer)
				defer decisions.Delete(id)
				defer events.send(map[string]string{"kind": "left", "id": id})
				logging.Event("terminal-request")
				events.send(map[string]any{
					"kind": "request", "id": id, "source": req.Source, "requester": req.Requester,
					"mode": req.Mode, "account": req.Account, "verified": req.Verified,
				})
				var allow bool
				select {
				case allow = <-answer:
				case <-time.After(40 * time.Second):
				case <-ctx.Done():
					return
				}
				m.mu.Lock()
				if allow {
					m.audit(req.Source, "approve")
				} else {
					m.audit(req.Source, "deny")
				}
				m.mu.Unlock()
				if !allow {
					logging.Event("terminal-denied")
					_ = sigclient.Write(ctx, ws, sigproto.Message{Kind: "approval", Mode: "deny"})
					return
				}
				if err := sigclient.Write(ctx, ws, sigproto.Message{Kind: "approval", Mode: sigproto.ModeTerminal}); err != nil {
					return
				}
				logging.Event("terminal-approved")
				defer func() {
					m.mu.Lock()
					m.detach(id)
					m.audit(req.Source, "disconnect")
					m.mu.Unlock()
				}()
				_ = exchange(ctx, ws, local, m, id, req, nil, events)
			}()
		}
	}()
	for {
		select {
		case <-ctx.Done():
			return nil
		case line := <-lines:
			var d struct {
				Kind, ID string
				Allow    bool
			}
			if json.Unmarshal(line, &d) == nil && d.Kind == "decision" {
				if ch, ok := decisions.LoadAndDelete(d.ID); ok {
					ch.(chan bool) <- d.Allow
				}
			}
		case <-tick.C:
			m.mu.Lock()
			err := m.flush()
			m.mu.Unlock()
			if err != nil {
				return err
			}
		}
	}
}

func listen(ctx context.Context, origin string, reg start, events *sink) (*websocket.Conn, sigproto.Message, error) {
	ws, e := dial(ctx, origin, "account/terminal", reg.Token)
	if e != nil {
		return nil, sigproto.Message{}, e
	}
	wait, stop := context.WithTimeout(ctx, 10*time.Second)
	defer stop()
	e = sigclient.Write(wait, ws, sigproto.Message{Kind: "register", Device: &reg.Device, Source: reg.Source})
	if e == nil {
		_, e = read(wait, ws, "ready")
	}
	var req sigproto.Message
	if e == nil {
		events.send(reply{Kind: "ready"})
		req, e = read(ctx, ws, "request")
	}
	local := sigclient.LocalCapability(origin, reg.Token)
	if e == nil && (req.LAN != local || req.Account == local || req.Assist || req.Mode != sigproto.ModeTerminal || req.Source == "" || req.Source == reg.Device.ID || req.Files || req.Audio || req.Clipboard) {
		e = errors.New("拒绝未绑定终端请求")
	}
	if e != nil {
		ws.CloseNow()
	}
	return ws, req, e
}
func connect(ctx context.Context, origin string, reg start, local bool, lines <-chan []byte, events *sink) error {
	if reg.Target == "" || reg.Source == "" {
		return errors.New("终端限同账号设备")
	}
	logging.Event("terminal-dial")
	ws, e := dial(ctx, origin, "controller", reg.Token)
	if e != nil {
		logging.Event("terminal-setup-failed")
		return e
	}
	defer ws.CloseNow()
	if e = sigclient.Write(ctx, ws, sigproto.Message{Kind: "join", Source: reg.Source, Target: reg.Target, Mode: sigproto.ModeTerminal, RelayOnly: reg.RelayOnly}); e != nil {
		logging.Event("terminal-setup-failed")
		return e
	}
	logging.Event("terminal-join-sent")
	if _, e = read(ctx, ws, "waiting"); e != nil {
		logging.Event("terminal-setup-failed")
		return e
	}
	logging.Event("terminal-waiting")
	events.send(reply{Kind: "waiting"})
	return exchange(ctx, ws, local, nil, "", sigproto.Message{RelayOnly: reg.RelayOnly}, lines, events)
}
func exchange(ctx context.Context, ws *websocket.Conn, local bool, m *manager, id string, request sigproto.Message, commands <-chan []byte, events *sink) error {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	setup, stop := context.WithTimeout(ctx, 75*time.Second)
	defer stop()
	accepted, e := read(setup, ws, "accepted")
	if e != nil {
		logging.Event("terminal-setup-failed")
		return e
	}
	logging.Event("terminal-accepted")
	if accepted.Mode != sigproto.ModeTerminal || accepted.Files || accepted.Audio || accepted.Clipboard {
		return errors.New("终端授权不匹配")
	}
	if m == nil && request.RelayOnly && !accepted.RelayOnly {
		return errors.New("信令服务器不支持指定安全中转")
	}
	if accepted.RelayOnly && !sigproto.HasTURN(accepted.ICEServers) {
		return errors.New("服务器未配置可用的 TURN 中转")
	}
	se := webrtc.SettingEngine{}
	rtc.ConfigureSettings(&se, local, false, 65536)
	if !local {
		rtc.LimitPaths(&se)
	}
	rtc.RestrictLAN(&se, accepted)
	pc, e := webrtc.NewAPI(webrtc.WithSettingEngine(se)).NewPeerConnection(rtc.PeerConfig(accepted))
	if e != nil {
		return e
	}
	defer pc.Close()
	pc.OnICEConnectionStateChange(func(st webrtc.ICEConnectionState) {
		switch st {
		case webrtc.ICEConnectionStateChecking:
			logging.Event("terminal-ice-checking")
		case webrtc.ICEConnectionStateConnected:
			logging.Event("terminal-ice-connected")
		case webrtc.ICEConnectionStateFailed:
			logging.Event("terminal-ice-failed")
		case webrtc.ICEConnectionStateDisconnected:
			logging.Event("terminal-ice-disconnected")
		}
	})
	pc.OnConnectionStateChange(func(st webrtc.PeerConnectionState) {
		if st == webrtc.PeerConnectionStateFailed || st == webrtc.PeerConnectionStateClosed {
			cancel()
		}
	})
	ready := make(chan *webrtc.DataChannel, 1)
	incoming := make(chan []byte, 64)
	bind := func(dc *webrtc.DataChannel) {
		if dc.Label() != "terminal-v1" || !dc.Ordered() || dc.MaxRetransmits() != nil || dc.MaxPacketLifeTime() != nil {
			cancel()
			return
		}
		dc.OnClose(cancel)
		dc.OnOpen(func() {
			logging.Event("terminal-channel-open")
			select {
			case ready <- dc:
			case <-ctx.Done():
			}
		})
		dc.OnMessage(func(msg webrtc.DataChannelMessage) {
			if len(msg.Data) > 48<<10 {
				cancel()
				return
			}
			select {
			case incoming <- msg.Data:
			case <-ctx.Done():
			}
		})
	}
	if m != nil {
		dc, err := pc.CreateDataChannel("terminal-v1", nil)
		if err != nil {
			return err
		}
		bind(dc)
		offer, err := pc.CreateOffer(nil)
		if err != nil {
			return err
		}
		if err = rtc.Gather(setup, pc, offer, 8*time.Second); err != nil {
			return err
		}
		if err = sigclient.Write(setup, ws, sigproto.Message{Kind: "offer", SDP: pc.LocalDescription().SDP}); err != nil {
			return err
		}
		logging.Event("terminal-offer-sent")
		answer, err := read(setup, ws, "answer")
		if err != nil {
			logging.Event("terminal-setup-failed")
			return err
		}
		logging.Event("terminal-answer-received")
		e = pc.SetRemoteDescription(webrtc.SessionDescription{Type: webrtc.SDPTypeAnswer, SDP: answer.SDP})
		defer rtc.ReportPath(ctx, accepted, func() *webrtc.PeerConnection { return pc }, func(msg sigproto.Message) error {
			deadline, stop := context.WithTimeout(ctx, 5*time.Second)
			defer stop()
			return sigclient.Write(deadline, ws, msg)
		})()
	} else {
		pc.OnDataChannel(bind)
		offer, err := read(setup, ws, "offer")
		if err != nil {
			logging.Event("terminal-setup-failed")
			return err
		}
		logging.Event("terminal-offer-received")
		var stopWatchdogOnce sync.Once
		answered := make(chan struct{})
		watchdog := time.AfterFunc(10*time.Second, func() {
			select {
			case <-answered:
			default:
				logging.Event("terminal-stall")
				logging.DumpStacks("terminal-answer")
			}
		})
		stopWatchdog := func() {
			stopWatchdogOnce.Do(func() {
				close(answered)
				watchdog.Stop()
			})
		}
		defer stopWatchdog()
		if err = pc.SetRemoteDescription(webrtc.SessionDescription{Type: webrtc.SDPTypeOffer, SDP: offer.SDP}); err != nil {
			logging.Event("terminal-setup-failed")
			return err
		}
		logging.Event("terminal-remote-set")
		answer, err := pc.CreateAnswer(nil)
		if err != nil {
			logging.Event("terminal-setup-failed")
			return err
		}
		logging.Event("terminal-answer-created")
		started := time.Now()
		if err = rtc.Gather(setup, pc, answer, 8*time.Second); err != nil {
			logging.Event("terminal-setup-failed")
			return err
		}
		if pc.ICEGatheringState() != webrtc.ICEGatheringStateComplete && time.Since(started) >= 8*time.Second {
			logging.Event("terminal-gather-timeout")
		} else {
			logging.Event("terminal-gather-done")
		}
		e = sigclient.Write(setup, ws, sigproto.Message{Kind: "answer", SDP: pc.LocalDescription().SDP})
		stopWatchdog()
		if e == nil {
			logging.Event("terminal-answer-sent")
		}
	}
	if e != nil {
		logging.Event("terminal-setup-failed")
		return e
	}
	go func() { _, _ = sigclient.Read(ctx, ws); cancel() }()
	var dc *webrtc.DataChannel
	select {
	case dc = <-ready:
	case <-setup.Done():
		logging.Event("terminal-setup-failed")
		if m == nil && sigproto.DirectOnly(accepted) {
			return errors.New(sigproto.DirectOnlyFailure)
		}
		return setup.Err()
	}
	stop()
	route := "direct"
	if pair, err := pc.SCTP().Transport().ICETransport().GetSelectedCandidatePair(); err != nil || pair == nil {
		route = "unknown"
	} else if pair.Local.Typ == webrtc.ICECandidateTypeRelay || pair.Remote.Typ == webrtc.ICECandidateTypeRelay {
		route = "relay"
	}
	events.send(map[string]any{"kind": "connected", "id": id, "source": request.Source, "requester": request.Requester, "route": route})
	// At most one outstanding pull. Keep reading commands while the PTY is
	// quiet, including input which may itself satisfy the waiting read.
	var pending command
	var wake <-chan struct{}
	var heartbeat <-chan time.Time
	for {
		var c command
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-wake:
			c = pending
		case <-heartbeat:
			c = pending
		case b := <-commands:
			if len(b) > 48<<10 || dc.BufferedAmount() > 512<<10 {
				return errors.New("终端输入积压，请重新连接")
			}
			if err := dc.Send(b); err != nil {
				return err
			}
			continue
		case b := <-incoming:
			if m == nil {
				var r reply
				if json.Unmarshal(b, &r) != nil {
					return errors.New("终端响应格式错误")
				}
				events.send(r)
				continue
			}
			if json.Unmarshal(b, &c) != nil {
				return errors.New("终端请求格式错误")
			}
			switch c.Kind {
			case "attach", "create", "detach", "pull":
				wake, heartbeat = nil, nil
			}
			r := m.handle(id, request.Source, c)
			if r.wake != nil {
				pending, wake, heartbeat = c, r.wake, time.After(250*time.Millisecond)
				continue
			}
			if r.Kind != "" {
				if err := sendReply(dc, r); err != nil {
					return err
				}
			}
			continue
		}
		wake, heartbeat = nil, nil
		c.Wait = false
		if err := sendReply(dc, m.handle(id, request.Source, c)); err != nil {
			return err
		}
	}
}

func sendReply(dc *webrtc.DataChannel, r reply) error {
	b, err := json.Marshal(r)
	if err != nil {
		return err
	}
	if dc.BufferedAmount() > 512<<10 {
		return errors.New("终端接收端积压")
	}
	return dc.Send(b)
}
