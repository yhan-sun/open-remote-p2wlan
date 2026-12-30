// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package winsvc

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"io"
	"os"
	"sync"
	"unsafe"

	"golang.org/x/sys/windows"
)

// LoginListener is set by the signed desktop transport at process start.
// It has no route through the application's normal broker or its grants.
var LoginListener func(context.Context)

var querySession = windows.NewLazySystemDLL("wtsapi32.dll").NewProc("WTSQuerySessionInformationW")

// Require a positive console ID and an explicitly empty WTSUserName.
// An unavailable user token is not proof that the console is unoccupied.
func LoginSession() uint32 {
	s := windows.WTSGetActiveConsoleSessionId()
	if s == 0 || s == 0xffffffff {
		return 0
	}
	var p *uint16
	var size uint32
	ok, _, _ := querySession.Call(0, uintptr(s), 5, uintptr(unsafe.Pointer(&p)), uintptr(unsafe.Pointer(&size)))
	if ok == 0 || p == nil {
		return 0
	}
	defer windows.WTSFreeMemory(uintptr(unsafe.Pointer(p)))
	if size != 2 || *p != 0 || windows.WTSGetActiveConsoleSessionId() != s {
		return 0
	}
	return s
}

// LoginDesktop uses the same protected helper, with a narrower mode and
// revocation event. The service keeps the pipe. No handle is given to a user.
func LoginDesktop(ctx context.Context, s uint32, control bool) (io.ReadWriteCloser, error) {
	if s == 0 || LoginSession() != s || ctx.Err() != nil {
		return nil, os.ErrPermission
	}
	var nonce [24]byte
	rand.Read(nonce[:])
	id := hex.EncodeToString(nonce[:])
	path := fmt.Sprintf(`\\.\pipe\openremote-desk-%s`, id)
	name, _ := windows.UTF16PtrFromString(path)
	sd, err := windows.SecurityDescriptorFromString("D:P(A;;GA;;;SY)")
	if err != nil {
		return nil, err
	}
	sa := &windows.SecurityAttributes{Length: uint32(unsafe.Sizeof(windows.SecurityAttributes{})), SecurityDescriptor: sd}
	pipe, err := windows.CreateNamedPipe(name, windows.PIPE_ACCESS_DUPLEX|windows.FILE_FLAG_FIRST_PIPE_INSTANCE|windows.FILE_FLAG_OVERLAPPED,
		windows.PIPE_TYPE_BYTE|windows.PIPE_WAIT|windows.PIPE_REJECT_REMOTE_CLIENTS, 1, 1<<20, 1<<16, 0, sa)
	if err != nil {
		return nil, err
	}
	event, _ := windows.UTF16PtrFromString(eventName(id))
	revoke, err := windows.CreateEvent(sa, 1, 0, event)
	if err != nil || revoke == 0 {
		windows.CloseHandle(pipe)
		if revoke != 0 {
			windows.CloseHandle(revoke)
		}
		return nil, os.ErrPermission
	}
	mode := "login-view"
	if control {
		mode = "login-control"
	}
	child, err := launch(s, path, mode, id, false)
	if err != nil {
		windows.CloseHandle(pipe)
		windows.CloseHandle(revoke)
		return nil, err
	}
	d := &loginPipe{h: pipe, revoke: revoke, proc: child.Process}
	var peer uint32
	if connect(pipe, 5000) != nil || windows.GetNamedPipeClientProcessId(pipe, &peer) != nil || peer != child.ProcessId || !alive(child.Process) || LoginSession() != s || ctx.Err() != nil {
		d.Close()
		return nil, os.ErrPermission
	}
	return d, nil
}

type loginPipe struct {
	h, revoke, proc windows.Handle
	mu              sync.RWMutex
	closing         sync.Once
}

func (d *loginPipe) Read(p []byte) (int, error) {
	d.mu.RLock()
	defer d.mu.RUnlock()
	if d.h == 0 {
		return 0, io.EOF
	}
	var done uint32
	n, err := pipeIO(d.h, 30000, func(ov *windows.Overlapped) error { return windows.ReadFile(d.h, p, &done, ov) })
	if err == nil && n == 0 {
		return 0, io.EOF
	}
	return int(n), err
}
func (d *loginPipe) Write(p []byte) (int, error) {
	d.mu.RLock()
	defer d.mu.RUnlock()
	if d.h == 0 {
		return 0, io.ErrClosedPipe
	}
	var done uint32
	n, err := pipeIO(d.h, 3000, func(ov *windows.Overlapped) error { return windows.WriteFile(d.h, p, &done, ov) })
	return int(n), err
}
func (d *loginPipe) Close() error {
	d.closing.Do(func() {
		windows.SetEvent(d.revoke)
		windows.CancelIoEx(d.h, nil)
		windows.DisconnectNamedPipe(d.h)
		d.mu.Lock()
		windows.CloseHandle(d.h)
		d.h = 0
		d.mu.Unlock()
		if state, _ := windows.WaitForSingleObject(d.proc, 2000); state != windows.WAIT_OBJECT_0 {
			windows.TerminateProcess(d.proc, 1)
		}
		windows.CloseHandle(d.proc)
		windows.CloseHandle(d.revoke)
	})
	return nil
}
