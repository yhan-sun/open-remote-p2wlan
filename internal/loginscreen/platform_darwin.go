// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

//go:build darwin && !ios

package loginscreen

import (
	"context"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"syscall"
	"time"
)

const platform = "macos"

// Only the admin-installed copy can manage a grant. The caller cannot choose
// a path.
func installed() (string, error) {
	path, err := os.Executable()
	if err != nil {
		return "", err
	}
	label := filepath.Base(path)
	if os.Geteuid() != 0 || filepath.Dir(path) != "/Library/PrivilegedHelperTools" ||
		label != "org.openremote.app.login-screen" {
		return "", os.ErrPermission
	}
	for _, p := range []string{filepath.Dir(path), path, path + "-media"} {
		st, err := os.Lstat(p)
		if err != nil || st.Sys().(*syscall.Stat_t).Uid != 0 || st.Mode()&022 != 0 || (p == filepath.Dir(path) && !st.IsDir()) || (p != filepath.Dir(path) && !st.Mode().IsRegular()) {
			return "", os.ErrPermission
		}
	}
	return path, nil
}
func configPath() (string, error) {
	path, err := installed()
	if err != nil {
		return "", err
	}
	return filepath.Join("/private/var/db", filepath.Base(path)+".access"), nil
}
func protected(_ string, st os.FileInfo) bool {
	t := st.Sys().(*syscall.Stat_t)
	return t.Uid == 0 && t.Nlink == 1 && st.Mode().Perm() == 0600
}
func createGrant(path string) (*os.File, error) {
	return os.OpenFile(path, os.O_CREATE|os.O_WRONLY|os.O_EXCL|syscall.O_NOFOLLOW, 0600)
}

type macConsole struct{ media string }

func (c macConsole) Current() bool {
	st, err := os.Stat("/dev/console")
	return err == nil && st.Sys().(*syscall.Stat_t).Uid == 0
}

type mediaPipe struct {
	io.ReadCloser
	io.WriteCloser
	cmd *exec.Cmd
}

func (m *mediaPipe) Close() error {
	m.WriteCloser.Close()
	m.ReadCloser.Close()
	timer := time.AfterFunc(2*time.Second, func() { _ = m.cmd.Process.Kill() })
	defer timer.Stop()
	return m.cmd.Wait()
}
func (c macConsole) Open(ctx context.Context, control bool) (io.ReadWriteCloser, error) {
	if !c.Current() {
		return nil, os.ErrPermission
	}
	mode := "view"
	if control {
		mode = "control"
	}
	cmd := exec.Command(c.media, mode)
	cmd.Env = []string{"PATH=/usr/bin:/bin:/usr/sbin:/sbin"}
	stdin, err := cmd.StdinPipe()
	if err != nil {
		return nil, err
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		stdin.Close()
		return nil, err
	}
	if err = cmd.Start(); err != nil {
		stdin.Close()
		stdout.Close()
		return nil, err
	}
	return &mediaPipe{stdout, stdin, cmd}, nil
}

func MacService(ctx context.Context) error {
	binary, err := installed()
	if err != nil {
		return err
	}
	path, err := configPath()
	if err != nil {
		return err
	}
	grant, st, err := readGrant(path)
	if err != nil {
		return err
	}
	defer clear(grant.Seed)
	console := macConsole{binary + "-media"}
	if !console.Current() {
		return errInvalid
	}
	return runGrant(ctx, path, st, grant, console)
}
