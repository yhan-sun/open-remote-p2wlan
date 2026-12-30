// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package loginscreen

import (
	"context"
	"io"
	"os"
	"path/filepath"
	"time"
	"unsafe"

	"github.com/pepedd864/open-remote/internal/winsvc"
	"golang.org/x/sys/windows"
)

const platform = "windows"

func configPath() (string, error) {
	if !windows.GetCurrentProcessToken().IsElevated() {
		return "", os.ErrPermission
	}
	pf, err := winsvc.ProgramFiles()
	if err != nil {
		return "", err
	}
	if err = winsvc.Protected(pf); err != nil {
		return "", err
	}
	return filepath.Join(pf, winsvc.Name+"-Login.access"), nil
}

func protected(path string, st os.FileInfo) bool {
	if winsvc.Protected(path) != nil {
		return false
	}
	sd, err := windows.GetNamedSecurityInfo(path, windows.SE_FILE_OBJECT, windows.DACL_SECURITY_INFORMATION)
	if err != nil {
		return false
	}
	acl, _, err := sd.DACL()
	if err != nil || acl == nil || acl.AceCount != 2 {
		return false
	}
	var seen [2]bool
	for i := uint32(0); i < 2; i++ {
		var a *windows.ACCESS_ALLOWED_ACE
		if windows.GetAce(acl, i, &a) != nil || a.Header.AceType != windows.ACCESS_ALLOWED_ACE_TYPE {
			return false
		}
		switch (*windows.SID)(unsafe.Pointer(&a.SidStart)).String() {
		case "S-1-5-18":
			seen[0] = true
		case "S-1-5-32-544":
			seen[1] = true
		}
	}
	return seen[0] && seen[1]
}
func createGrant(path string) (*os.File, error) {
	sd, err := windows.SecurityDescriptorFromString("O:BAG:BAD:P(A;;FA;;;SY)(A;;FA;;;BA)")
	if err != nil {
		return nil, err
	}
	sa := &windows.SecurityAttributes{Length: uint32(unsafe.Sizeof(windows.SecurityAttributes{})), SecurityDescriptor: sd}
	name, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return nil, err
	}
	h, err := windows.CreateFile(name, windows.GENERIC_WRITE, 0, sa, windows.CREATE_NEW, windows.FILE_ATTRIBUTE_NORMAL, 0)
	if err != nil {
		return nil, err
	}
	return os.NewFile(uintptr(h), path), nil
}

type windowsConsole struct {
	session uint32
	path    string
	st      os.FileInfo
}

func (c windowsConsole) Current() bool {
	return c.session != 0 && winsvc.LoginSession() == c.session
}
func (c windowsConsole) Open(ctx context.Context, control bool) (io.ReadWriteCloser, error) {
	if !sameGrant(c.path, c.st) {
		return nil, os.ErrPermission
	}
	return winsvc.LoginDesktop(ctx, c.session, control)
}
func WindowsService(ctx context.Context) {
	path, err := configPath()
	if err != nil {
		return
	}
	g, st, err := readGrant(path)
	if err != nil {
		return
	} // Disabled by default. No extra listener or polling.
	defer clear(g.Seed)
	c := windowsConsole{path: path, st: st}
	for ctx.Err() == nil && sameGrant(path, st) {
		if c.session = winsvc.LoginSession(); c.session != 0 {
			_ = runGrant(ctx, path, st, g, c)
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(2 * time.Second):
		}
	}
}
