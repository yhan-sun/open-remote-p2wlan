// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package filetransfer

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/pepedd864/open-remote/internal/logging"
	"io"
	"strings"
	"sync"
	"time"

	"github.com/pepedd864/open-remote/internal/rtc"
	sigclient "github.com/pepedd864/open-remote/internal/signal/client"
	sigproto "github.com/pepedd864/open-remote/internal/signal/proto"
	"github.com/pion/webrtc/v4"
)

type SessionConfig struct {
	Origin          string
	IncludeLoopback bool
	LoopbackOnly    bool
	LocalRoot       string // When set, the client may access only this workspace.
}

type HostRegistration struct {
	Token  string          `json:"token"`
	Device sigproto.Device `json:"device"`
}

type HostCommand struct {
	Kind string `json:"kind"`
	Mode string `json:"mode,omitempty"`
}

type HostEvent struct {
	Kind          string                `json:"kind"`
	Mode          string                `json:"mode,omitempty"`
	Account       bool                  `json:"account,omitempty"`
	Assist        bool                  `json:"assist,omitempty"`
	Verified      bool                  `json:"verified,omitempty"`
	Source        string                `json:"source,omitempty"`
	Requester     *sigproto.DeviceLabel `json:"requester,omitempty"`
	RequesterUser string                `json:"requesterUser,omitempty"`
	Route         string                `json:"route,omitempty"`
	Error         string                `json:"error,omitempty"`
}

type ClientCommand struct {
	Kind            string        `json:"kind"`
	ReqID           string        `json:"reqId,omitempty"`
	Token           string        `json:"token,omitempty"`
	Source          string        `json:"source,omitempty"`
	Target          string        `json:"target,omitempty"`
	AssistTarget    string        `json:"assistTarget,omitempty"`
	VerifyCode      string        `json:"verifyCode,omitempty"`
	UseFavoriteCode bool          `json:"useFavoriteCode,omitempty"`
	RelayOnly       bool          `json:"relayOnly,omitempty"`
	Path            string        `json:"path,omitempty"`
	ParentPath      string        `json:"parentPath,omitempty"`
	Name            string        `json:"name,omitempty"`
	NewName         string        `json:"newName,omitempty"`
	Paths           []string      `json:"paths,omitempty"`
	Direction       string        `json:"direction,omitempty"`
	Items           []EnqueueItem `json:"items,omitempty"`
	DestDir         string        `json:"destDir,omitempty"`
	Conflict        string        `json:"conflict,omitempty"`
	TaskID          string        `json:"taskId,omitempty"`
}

type ClientEvent struct {
	Kind                string            `json:"kind"`
	ReqID               string            `json:"reqId,omitempty"`
	State               string            `json:"state,omitempty"`
	Route               string            `json:"route,omitempty"`
	RouteProtocol       string            `json:"routeProtocol,omitempty"`
	LocalCandidateType  string            `json:"localCandidateType,omitempty"`
	RemoteCandidateType string            `json:"remoteCandidateType,omitempty"`
	LocalRelayProtocol  string            `json:"localRelayProtocol,omitempty"`
	RTT                 *int              `json:"rtt,omitempty"`
	Info                *SysInfo          `json:"info,omitempty"`
	List                *ListResult       `json:"list,omitempty"`
	Entry               *Entry            `json:"entry,omitempty"`
	Deleted             []string          `json:"deleted,omitempty"`
	Failed              map[string]string `json:"failed,omitempty"`
	Tasks               []TaskSnapshot    `json:"tasks,omitempty"`
	Side                string            `json:"side,omitempty"`
	Dir                 string            `json:"dir,omitempty"`
	Error               string            `json:"error,omitempty"`
}

type jsonLineWriter struct {
	mu  sync.Mutex
	enc *json.Encoder
}

func newJSONLineWriter(w io.Writer) *jsonLineWriter {
	enc := json.NewEncoder(w)
	enc.SetEscapeHTML(false)
	return &jsonLineWriter{enc: enc}
}

func (w *jsonLineWriter) write(v any) {
	w.mu.Lock()
	defer w.mu.Unlock()
	_ = w.enc.Encode(v)
}

func readJSONLines[T any](ctx context.Context, r io.Reader, out chan<- T) {
	defer close(out)
	scan := bufio.NewScanner(r)
	scan.Buffer(make([]byte, 4096), 512<<10)
	for scan.Scan() {
		line := strings.TrimSpace(scan.Text())
		if line == "" {
			continue
		}
		var item T
		if json.Unmarshal([]byte(line), &item) != nil {
			continue
		}
		select {
		case out <- item:
		case <-ctx.Done():
			return
		}
	}
}

// RunFilesHost runs a lightweight file-transfer host waiting for one incoming
// ModeFiles session on /api/account/files, then serving it until completion.
func RunFilesHost(ctx context.Context, cfg SessionConfig, in io.Reader, out io.Writer) error {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	events := newJSONLineWriter(out)
	defer events.write(HostEvent{Kind: "ended"})

	rawLines := make(chan json.RawMessage, 8)
	go readJSONLines(ctx, in, rawLines)

	var reg HostRegistration
	select {
	case raw, ok := <-rawLines:
		if !ok || json.Unmarshal(raw, &reg) != nil || reg.Token == "" {
			err := fmt.Errorf("缺少设备登记信息")
			events.write(HostEvent{Kind: "error", Error: err.Error()})
			return err
		}
	case <-ctx.Done():
		return ctx.Err()
	case <-time.After(5 * time.Second):
		err := fmt.Errorf("缺少设备登记信息")
		events.write(HostEvent{Kind: "error", Error: err.Error()})
		return err
	}

	dialCtx, stopDial := context.WithTimeout(ctx, 8*time.Second)
	ws, err := sigclient.DialAuthorized(dialCtx, cfg.Origin, "account/files", reg.Token)
	stopDial()
	if err != nil {
		events.write(HostEvent{Kind: "error", Error: fmt.Sprintf("无法连接信令服务器：%v", err)})
		return err
	}
	defer ws.CloseNow()

	messages := make(chan sigproto.Message, 4)
	signalFail := make(chan error, 1)
	go func() {
		for {
			msg, e := sigclient.Read(ctx, ws)
			if e != nil {
				signalFail <- e
				return
			}
			select {
			case messages <- msg:
			case <-ctx.Done():
				return
			}
		}
	}()

	writeSignal := func(msg sigproto.Message) error {
		d, stop := context.WithTimeout(ctx, 5*time.Second)
		defer stop()
		return sigclient.Write(d, ws, msg)
	}
	nextSignal := func(kind string, timeout time.Duration) (sigproto.Message, error) {
		var deadline <-chan time.Time
		if timeout > 0 {
			t := time.NewTimer(timeout)
			defer t.Stop()
			deadline = t.C
		}
		for {
			select {
			case msg := <-messages:
				if msg.Kind == "error" {
					return sigproto.Message{}, errors.New(msg.Error)
				}
				if msg.Kind == kind {
					return msg, nil
				}
			case raw, ok := <-rawLines:
				if !ok {
					return sigproto.Message{}, context.Canceled
				}
				var cmd HostCommand
				if json.Unmarshal(raw, &cmd) == nil && cmd.Kind == "stop" {
					return sigproto.Message{}, context.Canceled
				}
			case <-signalFail:
				return sigproto.Message{}, fmt.Errorf("信令连接已断开")
			case <-ctx.Done():
				return sigproto.Message{}, ctx.Err()
			case <-deadline:
				return sigproto.Message{}, fmt.Errorf("等待信令超时")
			}
		}
	}

	if err := writeSignal(sigproto.Message{Kind: "register", Device: &reg.Device}); err != nil {
		events.write(HostEvent{Kind: "error", Error: err.Error()})
		return err
	}
	if _, err := nextSignal("ready", 8*time.Second); err != nil {
		events.write(HostEvent{Kind: "error", Error: err.Error()})
		return err
	}
	events.write(HostEvent{Kind: "ready"})

	req, err := nextSignal("request", 0)
	if err != nil {
		if !errors.Is(err, context.Canceled) {
			events.write(HostEvent{Kind: "error", Error: err.Error()})
		}
		return err
	}
	events.write(HostEvent{
		Kind:          "request",
		Mode:          req.Mode,
		Account:       req.Account,
		Assist:        req.Assist,
		Verified:      req.Verified,
		Source:        req.Source,
		Requester:     req.Requester,
		RequesterUser: req.RequesterUser,
	})

	var approval HostCommand
	approveTimer := time.NewTimer(45 * time.Second)
	defer approveTimer.Stop()
	for {
		select {
		case raw, ok := <-rawLines:
			if !ok {
				return nil
			}
			if json.Unmarshal(raw, &approval) != nil {
				continue
			}
			if approval.Kind == "stop" {
				return nil
			}
			if approval.Kind == "approval" {
				goto approvedInput
			}
		case <-signalFail:
			return nil
		case <-ctx.Done():
			return nil
		case <-approveTimer.C:
			return fmt.Errorf("本机确认超时")
		}
	}

approvedInput:
	if approval.Mode != sigproto.ModeFiles {
		_ = writeSignal(sigproto.Message{Kind: "approval", Mode: "deny"})
		return nil
	}
	if err := writeSignal(sigproto.Message{Kind: "approval", Mode: sigproto.ModeFiles, Files: true}); err != nil {
		return err
	}
	accepted, err := nextSignal("accepted", 8*time.Second)
	if err != nil {
		events.write(HostEvent{Kind: "error", Error: err.Error()})
		return err
	}
	if accepted.Mode != sigproto.ModeFiles || !accepted.Files {
		err := fmt.Errorf("服务器返回的权限无效")
		events.write(HostEvent{Kind: "error", Error: err.Error()})
		return err
	}

	pc, err := newFilesPeerConnection(cfg.IncludeLoopback, cfg.LoopbackOnly, accepted)
	if err != nil {
		events.write(HostEvent{Kind: "error", Error: err.Error()})
		return err
	}
	defer pc.Close()

	engine := NewPeerEngine(true)
	defer engine.Close()
	if err := engine.CreateHostChannels(pc); err != nil {
		events.write(HostEvent{Kind: "error", Error: err.Error()})
		return err
	}

	states := make(chan webrtc.PeerConnectionState, 8)
	pc.OnConnectionStateChange(func(st webrtc.PeerConnectionState) {
		select {
		case states <- st:
		case <-ctx.Done():
		}
	})

	offer, err := pc.CreateOffer(nil)
	if err != nil {
		return err
	}
	gatherCtx, stopGather := context.WithTimeout(ctx, 8*time.Second)
	err = gatherDescription(gatherCtx, pc, offer)
	stopGather()
	if err != nil {
		events.write(HostEvent{Kind: "error", Error: err.Error()})
		return err
	}
	if err := writeSignal(sigproto.Message{Kind: "offer", SDP: pc.LocalDescription().SDP}); err != nil {
		return err
	}
	answer, err := nextSignal("answer", 25*time.Second)
	if err != nil {
		events.write(HostEvent{Kind: "error", Error: err.Error()})
		return err
	}
	if err := pc.SetRemoteDescription(webrtc.SessionDescription{Type: webrtc.SDPTypeAnswer, SDP: answer.SDP}); err != nil {
		events.write(HostEvent{Kind: "error", Error: err.Error()})
		return err
	}

	defer rtc.ReportPath(ctx, accepted, func() *webrtc.PeerConnection { return pc }, writeSignal)()
	connectTimeout := time.NewTimer(24 * time.Second)
	defer connectTimeout.Stop()
	connected := false
	for {
		select {
		case st := <-states:
			switch st {
			case webrtc.PeerConnectionStateConnected:
				if !connected {
					connectTimeout.Stop()
					readyCtx, stopReady := context.WithTimeout(ctx, 10*time.Second)
					readyErr := engine.WaitReady(readyCtx)
					stopReady()
					if readyErr != nil {
						events.write(HostEvent{Kind: "error", Error: readyErr.Error()})
						return readyErr
					}
					connected = true
					routeInfo := inspectRoute(pc)
					events.write(HostEvent{Kind: "connected", Mode: sigproto.ModeFiles, Route: routeInfo.Route})
				}
			case webrtc.PeerConnectionStateFailed:
				return fmt.Errorf("文件传输连接中断")
			case webrtc.PeerConnectionStateClosed:
				return nil
			}
		case msg := <-messages:
			if msg.Kind == "end" || msg.Kind == "error" {
				return nil
			}
		case raw, ok := <-rawLines:
			if !ok {
				return nil
			}
			var cmd HostCommand
			if json.Unmarshal(raw, &cmd) == nil && cmd.Kind == "stop" {
				return nil
			}
		case <-signalFail:
			return nil
		case <-connectTimeout.C:
			if !connected {
				err := fmt.Errorf("文件传输连接超时")
				events.write(HostEvent{Kind: "error", Error: err.Error()})
				return err
			}
		case <-ctx.Done():
			return nil
		}
	}
}

type activeClientConn struct {
	cancel context.CancelFunc
	done   chan struct{}
	engine *PeerEngine
	mgr    *TransferManager
}

// RunFilesClient exposes both immediate local filesystem operations and a
// managed WebRTC file-transfer connection over line-delimited JSON stdin/stdout.
func RunFilesClient(ctx context.Context, cfg SessionConfig, in io.Reader, out io.Writer) error {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	events := newJSONLineWriter(out)

	localInfo := func() SysInfo {
		if cfg.LocalRoot != "" {
			return SysInfo{DefaultLocal: cfg.LocalRoot}
		}
		return GetSysInfo()
	}
	localSys := localInfo()
	events.write(ClientEvent{Kind: "local_sys_info", Info: &localSys})

	commands := make(chan ClientCommand, 32)
	go readJSONLines(ctx, in, commands)

	var connMu sync.Mutex
	var active *activeClientConn

	getActive := func() (*PeerEngine, *TransferManager) {
		connMu.Lock()
		defer connMu.Unlock()
		if active == nil {
			return nil, nil
		}
		return active.engine, active.mgr
	}

	stopActive := func() {
		connMu.Lock()
		prev := active
		active = nil
		connMu.Unlock()
		if prev != nil {
			prev.cancel()
			<-prev.done
		}
	}
	defer stopActive()

	startConnect := func(cmd ClientCommand) {
		stopActive()
		connCtx, connCancel := context.WithCancel(ctx)
		holder := &activeClientConn{cancel: connCancel, done: make(chan struct{})}
		connMu.Lock()
		active = holder
		connMu.Unlock()
		go func() {
			defer close(holder.done)
			defer connCancel()
			defer func() {
				connMu.Lock()
				if active == holder {
					active = nil
				}
				connMu.Unlock()
			}()
			emit := func(event ClientEvent) {
				if connCtx.Err() == nil {
					events.write(event)
				}
			}
			emit(ClientEvent{Kind: "state", State: "connecting"})
			setup, stopSetup := context.WithTimeout(connCtx, 90*time.Second)
			defer stopSetup()
			ws, err := sigclient.DialAuthorized(setup, cfg.Origin, "controller", cmd.Token)
			if err != nil {
				stopSetup()
				if connCtx.Err() == nil {
					emit(ClientEvent{Kind: "state", State: "failed", Error: fmt.Sprintf("无法连接服务器：%v", err)})
				}
				return
			}
			defer ws.CloseNow()

			if err := sigclient.Write(setup, ws, sigproto.Message{
				Kind:            "join",
				Target:          cmd.Target,
				AssistTarget:    cmd.AssistTarget,
				VerifyCode:      cmd.VerifyCode,
				UseFavoriteCode: cmd.UseFavoriteCode,
				Source:          cmd.Source,
				Mode:            sigproto.ModeFiles,
				Profile:         "balanced",
				RelayOnly:       cmd.RelayOnly,
			}); err != nil {
				stopSetup()
				if connCtx.Err() == nil {
					emit(ClientEvent{Kind: "state", State: "failed", Error: err.Error()})
				}
				return
			}

			readSig := func(want string) (sigproto.Message, error) {
				msg, e := sigclient.Read(setup, ws)
				if e != nil {
					return msg, fmt.Errorf("连接已结束或等待超时")
				}
				if msg.Kind == "error" {
					return msg, errors.New(msg.Error)
				}
				if msg.Kind != want {
					return msg, fmt.Errorf("连接状态有误")
				}
				return msg, nil
			}
			if _, err := readSig("waiting"); err != nil {
				stopSetup()
				if connCtx.Err() == nil {
					emit(ClientEvent{Kind: "state", State: "failed", Error: err.Error()})
				}
				return
			}
			emit(ClientEvent{Kind: "state", State: "waiting"})

			accepted, err := readSig("accepted")
			if err != nil {
				stopSetup()
				if connCtx.Err() == nil {
					emit(ClientEvent{Kind: "state", State: "failed", Error: err.Error()})
				}
				return
			}
			if accepted.Mode != sigproto.ModeFiles || !accepted.Files {
				stopSetup()
				emit(ClientEvent{Kind: "state", State: "failed", Error: "被控端未允许文件传输"})
				return
			}
			if cmd.RelayOnly && !accepted.RelayOnly {
				stopSetup()
				emit(ClientEvent{Kind: "state", State: "failed", Error: "信令服务器不支持指定安全中转"})
				return
			}
			if accepted.RelayOnly && !sigproto.HasTURN(accepted.ICEServers) {
				stopSetup()
				emit(ClientEvent{Kind: "state", State: "failed", Error: "服务器未配置可用的 TURN 中转"})
				return
			}
			emit(ClientEvent{Kind: "state", State: "negotiating"})
			logging.Event("files-accepted")

			offer, err := readSig("offer")
			if err != nil {
				stopSetup()
				if connCtx.Err() == nil {
					emit(ClientEvent{Kind: "state", State: "failed", Error: err.Error()})
				}
				return
			}

			logging.Event("files-offer-received")
			answered := make(chan struct{})
			watchdog := time.AfterFunc(10*time.Second, func() {
				select {
				case <-answered:
				default:
					logging.Event("files-stall")
					logging.DumpStacks("files-answer")
				}
			})
			defer watchdog.Stop()
			pc, err := newFilesPeerConnection(cfg.IncludeLoopback, cfg.LoopbackOnly, accepted)
			if err != nil {
				stopSetup()
				emit(ClientEvent{Kind: "state", State: "failed", Error: err.Error()})
				return
			}
			defer pc.Close()
			engine := NewPeerEngine(false)
			defer engine.Close()
			states := make(chan webrtc.PeerConnectionState, 8)
			pc.OnConnectionStateChange(func(st webrtc.PeerConnectionState) {
				select {
				case states <- st:
				case <-connCtx.Done():
				}
			})
			pc.OnDataChannel(func(dc *webrtc.DataChannel) {
				engine.HandleDataChannel(dc)
			})
			if err := pc.SetRemoteDescription(webrtc.SessionDescription{Type: webrtc.SDPTypeOffer, SDP: offer.SDP}); err != nil {
				stopSetup()
				emit(ClientEvent{Kind: "state", State: "failed", Error: fmt.Sprintf("无法协商传输：%v", err)})
				return
			}
			logging.Event("files-remote-set")
			answer, err := pc.CreateAnswer(nil)
			if err != nil {
				stopSetup()
				emit(ClientEvent{Kind: "state", State: "failed", Error: err.Error()})
				return
			}
			logging.Event("files-answer-created")
			if err := gatherDescription(setup, pc, answer); err != nil {
				stopSetup()
				emit(ClientEvent{Kind: "state", State: "failed", Error: err.Error()})
				return
			}
			if err := sigclient.Write(setup, ws, sigproto.Message{Kind: "answer", SDP: pc.LocalDescription().SDP}); err != nil {
				stopSetup()
				logging.Event("files-failed")
				emit(ClientEvent{Kind: "state", State: "failed", Error: err.Error()})
				return
			}
			close(answered)
			logging.Event("files-answer-sent")
			stopSetup()

			sigClosed := make(chan struct{})
			go func() {
				defer close(sigClosed)
				for {
					msg, e := sigclient.Read(connCtx, ws)
					if e != nil || msg.Kind == "end" {
						return
					}
				}
			}()

			connectDeadline := time.NewTimer(24 * time.Second)
			defer connectDeadline.Stop()
			routeTick := time.NewTicker(1500 * time.Millisecond)
			defer routeTick.Stop()

			defer func() {
				connMu.Lock()
				mgr := holder.mgr
				holder.engine, holder.mgr = nil, nil
				connMu.Unlock()
				if mgr != nil {
					mgr.Close()
				}
			}()

			isConnected := false
			for {
				select {
				case st := <-states:
					switch st {
					case webrtc.PeerConnectionStateConnected:
						if !isConnected {
							connectDeadline.Stop()
							readyCtx, stopReady := context.WithTimeout(connCtx, 10*time.Second)
							readyErr := engine.WaitReady(readyCtx)
							stopReady()
							if readyErr != nil {
								emit(ClientEvent{Kind: "state", State: "failed", Error: readyErr.Error()})
								return
							}
							mgr := NewTransferManager(engine, 2, func(tasks []TaskSnapshot) {
								emit(ClientEvent{Kind: "tasks", Tasks: tasks})
							}, func(side, dir string) {
								emit(ClientEvent{Kind: "refresh", Side: side, Dir: dir})
							})
							connMu.Lock()
							holder.engine, holder.mgr = engine, mgr
							connMu.Unlock()
							isConnected = true
							emit(ClientEvent{Kind: "state", State: "connected"})
							emit(inspectRoute(pc))
							infoCtx, stopInfo := context.WithTimeout(connCtx, 8*time.Second)
							remoteInfo, infoErr := engine.RemoteSysInfo(infoCtx)
							stopInfo()
							if infoErr == nil {
								emit(ClientEvent{Kind: "remote_sys_info", Info: &remoteInfo})
							}
						} else {
							emit(ClientEvent{Kind: "state", State: "connected"})
						}
					case webrtc.PeerConnectionStateDisconnected:
						if isConnected {
							emit(ClientEvent{Kind: "state", State: "recovering"})
						}
					case webrtc.PeerConnectionStateFailed:
						if connCtx.Err() == nil {
							if !isConnected && sigproto.DirectOnly(accepted) {
								emit(ClientEvent{Kind: "state", State: "failed", Error: sigproto.DirectOnlyFailure})
								return
							}
							emit(ClientEvent{Kind: "state", State: "failed", Error: "文件传输连接中断"})
						}
						return
					case webrtc.PeerConnectionStateClosed:
						if connCtx.Err() == nil {
							emit(ClientEvent{Kind: "state", State: "ended"})
						}
						return
					}
				case <-routeTick.C:
					if isConnected {
						emit(inspectRoute(pc))
					}
				case <-sigClosed:
					// The host may notice the failed connection first and leave.
					if !isConnected && connCtx.Err() == nil && sigproto.DirectOnly(accepted) {
						emit(ClientEvent{Kind: "state", State: "failed", Error: sigproto.DirectOnlyFailure})
						return
					}
					emit(ClientEvent{Kind: "state", State: "ended"})
					return
				case <-connectDeadline.C:
					if !isConnected {
						if sigproto.DirectOnly(accepted) {
							emit(ClientEvent{Kind: "state", State: "failed", Error: sigproto.DirectOnlyFailure})
							return
						}
						emit(ClientEvent{Kind: "state", State: "failed", Error: "文件传输建立连接超时"})
						return
					}
				case <-connCtx.Done():
					return
				}
			}
		}()
	}

	for {
		select {
		case cmd, ok := <-commands:
			if !ok || cmd.Kind == "stop" {
				return nil
			}
			if err := restrictClientPaths(cfg.LocalRoot, &cmd); err != nil {
				events.write(ClientEvent{Kind: "resp", ReqID: cmd.ReqID, Error: err.Error()})
				continue
			}
			switch cmd.Kind {
			case "connect":
				startConnect(cmd)
			case "local_sys_info":
				info := localInfo()
				events.write(ClientEvent{Kind: "local_sys_info", ReqID: cmd.ReqID, Info: &info})
			case "local_list":
				go func(c ClientCommand) {
					res, err := ListDir(c.Path)
					if err != nil {
						events.write(ClientEvent{Kind: "resp", ReqID: c.ReqID, Error: err.Error()})
						return
					}
					if cfg.LocalRoot != "" && c.Path == cfg.LocalRoot {
						res.ParentPath = ""
					}
					events.write(ClientEvent{Kind: "resp", ReqID: c.ReqID, List: &res})
				}(cmd)
			case "local_mkdir":
				go func(c ClientCommand) {
					entry, err := MakeDir(c.ParentPath, c.Name)
					if err != nil {
						events.write(ClientEvent{Kind: "resp", ReqID: c.ReqID, Error: err.Error()})
						return
					}
					events.write(ClientEvent{Kind: "resp", ReqID: c.ReqID, Entry: &entry})
				}(cmd)
			case "local_rename":
				go func(c ClientCommand) {
					entry, err := RenameEntry(c.Path, c.NewName)
					if err != nil {
						events.write(ClientEvent{Kind: "resp", ReqID: c.ReqID, Error: err.Error()})
						return
					}
					events.write(ClientEvent{Kind: "resp", ReqID: c.ReqID, Entry: &entry})
				}(cmd)
			case "local_delete":
				go func(c ClientCommand) {
					deleted, failed := DeletePaths(c.Paths)
					events.write(ClientEvent{Kind: "resp", ReqID: c.ReqID, Deleted: deleted, Failed: failed})
				}(cmd)
			case "remote_list", "remote_mkdir", "remote_rename", "remote_delete":
				engine, _ := getActive()
				if engine == nil {
					events.write(ClientEvent{Kind: "resp", ReqID: cmd.ReqID, Error: "尚未连接远端设备"})
					continue
				}
				go handleRemoteClientCmd(ctx, engine, cmd, events)
			case "enqueue":
				_, mgr := getActive()
				if mgr == nil {
					events.write(ClientEvent{Kind: "resp", ReqID: cmd.ReqID, Error: "尚未连接远端设备"})
					continue
				}
				go func(c ClientCommand) {
					if _, err := mgr.Enqueue(c.Direction, c.Items, c.DestDir, c.Conflict); err != nil {
						events.write(ClientEvent{Kind: "resp", ReqID: c.ReqID, Error: err.Error()})
						return
					}
					events.write(ClientEvent{Kind: "resp", ReqID: c.ReqID})
				}(cmd)
			case "task_pause":
				if _, mgr := getActive(); mgr != nil {
					mgr.Pause(cmd.TaskID)
				}
			case "task_resume":
				if _, mgr := getActive(); mgr != nil {
					mgr.Resume(cmd.TaskID)
				}
			case "task_cancel":
				if _, mgr := getActive(); mgr != nil {
					mgr.Cancel(cmd.TaskID)
				}
			case "task_remove":
				if _, mgr := getActive(); mgr != nil {
					mgr.Remove(cmd.TaskID)
				}
			case "tasks_start_all":
				if _, mgr := getActive(); mgr != nil {
					mgr.StartAll()
				}
			case "tasks_pause_all":
				if _, mgr := getActive(); mgr != nil {
					mgr.PauseAll()
				}
			case "tasks_cancel_all":
				if _, mgr := getActive(); mgr != nil {
					mgr.CancelAll()
				}
			case "tasks_clear_finished":
				if _, mgr := getActive(); mgr != nil {
					mgr.ClearFinished()
				}
			}
		case <-ctx.Done():
			return nil
		}
	}
}

func handleRemoteClientCmd(ctx context.Context, engine *PeerEngine, c ClientCommand, events *jsonLineWriter) {
	reqCtx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	switch c.Kind {
	case "remote_list":
		res, err := engine.RemoteListDir(reqCtx, c.Path)
		if err != nil {
			events.write(ClientEvent{Kind: "resp", ReqID: c.ReqID, Error: err.Error()})
			return
		}
		events.write(ClientEvent{Kind: "resp", ReqID: c.ReqID, List: &res})
	case "remote_mkdir":
		entry, err := engine.RemoteMakeDir(reqCtx, c.ParentPath, c.Name)
		if err != nil {
			events.write(ClientEvent{Kind: "resp", ReqID: c.ReqID, Error: err.Error()})
			return
		}
		events.write(ClientEvent{Kind: "resp", ReqID: c.ReqID, Entry: &entry})
	case "remote_rename":
		entry, err := engine.RemoteRename(reqCtx, c.Path, c.NewName)
		if err != nil {
			events.write(ClientEvent{Kind: "resp", ReqID: c.ReqID, Error: err.Error()})
			return
		}
		events.write(ClientEvent{Kind: "resp", ReqID: c.ReqID, Entry: &entry})
	case "remote_delete":
		deleted, failed, err := engine.RemoteDelete(reqCtx, c.Paths)
		if err != nil {
			events.write(ClientEvent{Kind: "resp", ReqID: c.ReqID, Error: err.Error()})
			return
		}
		events.write(ClientEvent{Kind: "resp", ReqID: c.ReqID, Deleted: deleted, Failed: failed})
	}
}

func newFilesPeerConnection(includeLoopback, loopbackOnly bool, approved sigproto.Message) (*webrtc.PeerConnection, error) {
	se := webrtc.SettingEngine{}
	rtc.ConfigureSettings(&se, includeLoopback, loopbackOnly, SCTPMaxMessage)
	if !includeLoopback && !loopbackOnly {
		rtc.LimitPaths(&se)
	}
	rtc.RestrictLAN(&se, approved)
	return webrtc.NewAPI(webrtc.WithSettingEngine(se)).NewPeerConnection(rtc.PeerConfig(approved))
}

func gatherDescription(ctx context.Context, pc *webrtc.PeerConnection, desc webrtc.SessionDescription) error {
	// Never wait unbounded for complete gathering: send what is ready.
	started := time.Now()
	err := rtc.Gather(ctx, pc, desc, 8*time.Second)
	if pc.ICEGatheringState() != webrtc.ICEGatheringStateComplete && time.Since(started) >= 8*time.Second {
		logging.Event("files-gather-timeout")
	} else {
		logging.Event("files-gather-done")
	}
	return err
}

func inspectRoute(pc *webrtc.PeerConnection) ClientEvent {
	ev := ClientEvent{Kind: "route"}
	sctp := pc.SCTP()
	if sctp == nil || sctp.Transport() == nil || sctp.Transport().ICETransport() == nil {
		return ev
	}
	iceT := sctp.Transport().ICETransport()
	pair, err := iceT.GetSelectedCandidatePair()
	if err == nil && pair != nil && pair.Local != nil && pair.Remote != nil {
		ev.Route = "direct"
		ev.LocalCandidateType = pair.Local.Typ.String()
		ev.RemoteCandidateType = pair.Remote.Typ.String()
		if pair.Local.Typ == webrtc.ICECandidateTypeRelay || pair.Remote.Typ == webrtc.ICECandidateTypeRelay {
			ev.Route = "relay"
		}
		ev.RouteProtocol = pair.Local.Protocol.String()
		if pair.Local.Typ == webrtc.ICECandidateTypeRelay {
			if before, ok := iceT.GetSelectedCandidatePairStats(); ok {
				report := pc.GetStats()
				if stat, ok := report[before.LocalCandidateID].(webrtc.ICECandidateStats); ok && stat.RelayProtocol != "" {
					ev.LocalRelayProtocol = stat.RelayProtocol
				}
			}
		}
	}
	if stats, ok := iceT.GetSelectedCandidatePairStats(); ok && stats.CurrentRoundTripTime > 0 {
		ms := max(1, int(stats.CurrentRoundTripTime*1000+0.5))
		ev.RTT = &ms
	}
	return ev
}
