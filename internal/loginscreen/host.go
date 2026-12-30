// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

// Package loginscreen serves a separately enrolled physical sign-in screen.
// It has no credential, terminal, application, clipboard or file-transfer API.
package loginscreen

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"time"

	"github.com/pepedd864/open-remote/internal/agent"
	"github.com/pepedd864/open-remote/internal/hostio"
	"github.com/pepedd864/open-remote/internal/lan"
	"github.com/pepedd864/open-remote/internal/signal/proto"
)

// Console is backed by the OS login session. Current must fail closed when
// its identity changes or a user logs on. Open happens only after acceptance.
type Console interface {
	Current() bool
	Open(context.Context, bool) (io.ReadWriteCloser, error)
}

func Serve(parent context.Context, g lan.LoginGrant, c Console) error {
	if !c.Current() {
		return errors.New("no login screen")
	}
	ctx, cancel := context.WithCancel(parent)
	defer cancel()
	go func() {
		ticker := time.NewTicker(250 * time.Millisecond)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				if !c.Current() {
					cancel()
					return
				}
			}
		}
	}()
	return lan.ServeLogin(ctx, g, func(ctx context.Context, origin, token string) error {
		for ctx.Err() == nil {
			_ = session(ctx, origin, token, g.Host, c)
			select {
			case <-ctx.Done():
				return ctx.Err()
			case <-time.After(250 * time.Millisecond):
			}
		}
		return ctx.Err()
	})
}

func command(w io.Writer, body any) error {
	b, err := json.Marshal(body)
	if err != nil {
		return err
	}
	return hostio.Write(w, hostio.Frame{Kind: hostio.Command, Data: b})
}

func session(parent context.Context, origin, token string, self lan.Device, c Console) error {
	ctx, cancel := context.WithCancel(parent)
	defer cancel()
	in, toAgent := io.Pipe()
	fromAgent, out := io.Pipe()
	defer toAgent.Close()
	defer fromAgent.Close()
	go func() {
		defer out.Close()
		_ = agent.Run(ctx, agent.Config{Origin: origin, Account: true}, in, out)
	}()
	stop := context.AfterFunc(ctx, func() { fromAgent.Close(); toAgent.Close() })
	defer stop()
	if err := command(toAgent, agent.Registration{Token: token, Device: proto.Device{ID: self.ID, Name: self.Name, Platform: self.Platform, Accepts: true}}); err != nil {
		return err
	}
	dec := json.NewDecoder(fromAgent)
	mode := ""
	var desk io.ReadWriteCloser
	for {
		var e agent.Event
		if err := dec.Decode(&e); err != nil {
			return err
		}
		if !c.Current() {
			return context.Canceled
		}
		switch e.Kind {
		case "request":
			if mode != "" || !e.Verified || e.Account || e.Assist || (e.Mode != "view" && e.Mode != "control") {
				return errors.New("refused login session")
			}
			mode = e.Mode
			if err := command(toAgent, hostio.Approval{Mode: mode}); err != nil {
				return err
			}
		case "connected":
			if desk != nil || mode == "" || e.Mode != mode || e.Codec != hostio.CodecH264 {
				return errors.New("unapproved login capture")
			}
			opened, err := c.Open(ctx, mode == "control")
			if err != nil {
				return err
			}
			desk = opened
			closeDesk := context.AfterFunc(ctx, func() { opened.Close() })
			defer func() {
				if closeDesk() {
					opened.Close()
				}
			}()
			go func() {
				defer cancel()
				for {
					frame, err := hostio.Read(opened)
					if err != nil {
						return
					}
					switch frame.Kind {
					case hostio.Video:
						if !c.Current() || hostio.Write(toAgent, frame) != nil {
							return
						}
					case hostio.Command:
						var resp struct{ Kind string }
						if json.Unmarshal(frame.Data, &resp) != nil || resp.Kind == "failed" {
							return
						}
					default:
						return
					}
				}
			}()
			if err := command(desk, map[string]any{"kind": "start", "limitWidth": min(e.Width, 1920), "limitHeight": min(e.Height, 1080), "fps": min(e.FPS, 30), "bitrate": min(e.Bitrate, 6000000), "cursor": true}); err != nil {
				return err
			}
		case "error", "offline", "ended":
			return io.EOF
		default:
			if desk != nil {
				if op := forward(e, mode == "control"); op != nil {
					if err := command(desk, op); err != nil {
						return err
					}
				}
			}
		}
	}
}

// Construct fresh commands. Never forward arbitrary viewer objects to an
// elevated helper. No input data is written to disk.
func forward(e agent.Event, control bool) any {
	switch e.Kind {
	case "keyframe":
		return map[string]string{"kind": "keyframe"}
	case "bitrate":
		if e.Bitrate > 0 {
			return map[string]any{"kind": "bitrate", "bitrate": min(e.Bitrate, 6000000)}
		}
	case "input":
		in := e.Input
		if !control || in == nil || in.TargetDisplay != "" || in.TargetWindow != 0 {
			return nil
		}
		switch in.Kind {
		case "key", "text", "move", "move-relative", "click", "wheel", "release":
			return map[string]any{"kind": "input", "input": in}
		}
	}
	return nil
}
