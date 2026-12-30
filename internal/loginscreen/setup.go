// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

//go:build windows || (darwin && !ios)

package loginscreen

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"strings"
	"time"

	"github.com/pepedd864/open-remote/internal/lan"
)

var errInvalid = errors.New("no authorized login-screen controller")

func readGrant(path string) (lan.LoginGrant, os.FileInfo, error) {
	var g lan.LoginGrant
	st, err := os.Lstat(path)
	if err != nil {
		return g, nil, err
	}
	if !st.Mode().IsRegular() || st.Size() > 2048 || !protected(path, st) {
		return g, nil, errInvalid
	}
	f, err := os.Open(path)
	if err != nil {
		return g, nil, err
	}
	defer f.Close()
	opened, err := f.Stat()
	if err != nil || !os.SameFile(opened, st) {
		return g, nil, errInvalid
	}
	data, err := io.ReadAll(io.LimitReader(f, 2049))
	defer clear(data)
	if err != nil || len(data) > 2048 || json.Unmarshal(data, &g) != nil || !g.Valid() || g.Host.Platform != platform {
		return lan.LoginGrant{}, nil, errInvalid
	}
	return g, st, nil
}

// Setup is deliberately local and interactive. No pair strings or secrets
// are accepted in arguments. Replacing a grant requires revoking it first.
func Setup(ctx context.Context, args []string, input io.Reader, output io.Writer) error {
	if len(args) != 1 {
		return errors.New("login-screen: pair | status | revoke")
	}
	path, err := configPath()
	if err != nil {
		return err
	}
	g, _, err := readGrant(path)
	defer clear(g.Seed)
	switch args[0] {
	case "status":
		if os.IsNotExist(err) {
			fmt.Fprintln(output, "disabled")
			return nil
		}
		if err != nil {
			return err
		}
		fmt.Fprintf(output, "authorized controller %.12s, login-screen endpoint %.12s\n", g.Peer.ID, g.Host.ID)
		return nil
	case "revoke":
		if err != nil && !os.IsNotExist(err) && !errors.Is(err, errInvalid) {
			return err
		}
		if !os.IsNotExist(err) {
			if err = os.Remove(path); err != nil {
				return err
			}
		}
		fmt.Fprintln(output, "revoked")
		return nil
	case "pair":
		if err == nil {
			return errors.New("revoke existing login-screen access first")
		}
		if !os.IsNotExist(err) {
			return err
		}
	default:
		return errors.New("login-screen: pair | status | revoke")
	}
	name, _ := os.Hostname()
	if len(name) > 80 {
		name = "OpenRemote"
	}
	name += " (Login)"
	fmt.Fprintln(output, "Login screen only. The paired controller will be able to see the screen and use the mouse and keyboard before anyone signs in. Only authorize a device you control.")
	enrollment, err := lan.PairLogin(ctx, name, platform, func(port int) {
		fmt.Fprintf(output, "Open LAN pairing on the controller. Enter this computer's LAN IP and port %d.\n", port)
	}, func(code string) bool {
		fmt.Fprintf(output, "Verify on both screens: %s. Type those six digits here to grant login-screen access.\n", code)
		line, e := bufio.NewReader(io.LimitReader(input, 10)).ReadString('\n')
		return e == nil && strings.TrimSpace(line) == code
	})
	if err != nil {
		return err
	}
	defer clear(enrollment.Seed)
	if !enrollment.Valid() {
		return errInvalid
	}
	payload, err := json.Marshal(enrollment)
	if err != nil {
		return err
	}
	defer clear(payload)
	f, err := createGrant(path)
	if err != nil {
		return err
	}
	_, err = f.Write(payload)
	if err == nil {
		err = f.Sync()
	}
	if closeErr := f.Close(); err == nil {
		err = closeErr
	}
	if err == nil {
		_, _, err = readGrant(path)
	}
	if err != nil {
		_ = os.Remove(path)
		return err
	}
	fmt.Fprintln(output, "authorized. Use login-screen revoke here to remove access.")
	return nil
}

func sameGrant(path string, st os.FileInfo) bool {
	now, err := os.Lstat(path)
	return err == nil && os.SameFile(st, now) && now.ModTime() == st.ModTime() && now.Size() == st.Size()
}

// Revocation also terminates an in-flight viewer, without restarting the
// normal system service. A replacement must go through a fresh enrollment.
func runGrant(ctx context.Context, path string, st os.FileInfo, g lan.LoginGrant, c Console) error {
	active, stop := context.WithCancel(ctx)
	defer stop()
	go func() {
		poll := time.NewTicker(500 * time.Millisecond)
		defer poll.Stop()
		for {
			select {
			case <-active.Done():
				return
			case <-poll.C:
				if !sameGrant(path, st) {
					stop()
					return
				}
			}
		}
	}()
	return Serve(active, g, c)
}
