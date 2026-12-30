// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package signal

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"
	sigproto "github.com/pepedd864/open-remote/internal/signal/proto"
)

func TestControllerPresenceIdentityAndLifecycle(t *testing.T) {
	store := accountsForTest(t)
	server := accountSocketServer(t, store)
	var desktop AccountSession
	credentials := Credentials{User: "presence-test@example.com", Password: "test password 001"}
	phone := seedAccountSession(t, store, server.URL, credentials)
	accountRequest(t, server.URL, "POST", "/api/accounts/login", "", credentials, 200, &desktop)
	outsider := seedAccountSession(t, store, server.URL, Credentials{User: "another-user@example.com", Password: credentials.Password})
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	endpoint, err := Endpoint(server.URL, "account/presence")
	if err != nil {
		t.Fatal(err)
	}
	if conn, response, err := websocket.Dial(ctx, endpoint, nil); err == nil {
		conn.CloseNow()
		t.Fatal("unauthenticated presence accepted")
	} else if response == nil || response.StatusCode != 401 {
		t.Fatalf("unexpected presence authentication response: %v", err)
	}
	dial := func(role, token string) *websocket.Conn {
		t.Helper()
		conn, err := DialAuthorized(ctx, server.URL, role, token)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { conn.CloseNow() })
		return conn
	}
	send := func(conn *websocket.Conn, msg Message) {
		t.Helper()
		if err := Write(ctx, conn, msg); err != nil {
			t.Fatal(err)
		}
	}
	read := func(conn *websocket.Conn, kind string) Message {
		t.Helper()
		msg, err := Read(ctx, conn)
		if err != nil || msg.Kind != kind {
			t.Fatalf("got %q, expected %q: %v", msg.Kind, kind, err)
		}
		return msg
	}
	phoneDevice := Device{ID: strings.Repeat("a", 32), Name: "  Test iPhone  ", Platform: "ios"}
	hostDevice := Device{ID: strings.Repeat("b", 32), Name: "Synthetic desktop", Platform: "windows", Accepts: true}
	bad := dial("account/presence", phone.Token)
	badDevice := phoneDevice
	badDevice.Accepts = true
	send(bad, Message{Kind: "register", Device: &badDevice})
	read(bad, "error")
	// Adding iOS as a controller must not enable iOS as a host.
	badHost := dial("account/host", phone.Token)
	send(badHost, Message{Kind: "register", Device: &phoneDevice})
	read(badHost, "error")
	presence := dial("account/presence", phone.Token)
	send(presence, Message{Kind: "register", Device: &phoneDevice})
	if !read(presence, "ready").Account {
		t.Fatal("presence was not account scoped")
	}
	duplicate := dial("account/presence", phone.Token)
	send(duplicate, Message{Kind: "register", Device: &phoneDevice})
	read(duplicate, "error")
	var devices []Device
	accountRequest(t, server.URL, "GET", "/api/account/devices", phone.Token, nil, 200, &devices)
	if len(devices) != 1 || devices[0].Name != "Test iPhone" || !devices[0].Online || devices[0].Accepts || devices[0].Busy || devices[0].Platform != "ios" {
		t.Fatalf("invalid presence: %+v", devices)
	}
	rejected := dial("controller", phone.Token)
	send(rejected, Message{Kind: "join", Target: phoneDevice.ID, Mode: ModeView})
	read(rejected, "error")
	host := dial("account/host", desktop.Token)
	send(host, Message{Kind: "register", Device: &hostDevice})
	read(host, "ready")
	collision := dial("account/presence", phone.Token)
	collisionDevice := hostDevice
	collisionDevice.Accepts = false
	send(collision, Message{Kind: "register", Device: &collisionDevice})
	read(collision, "error")
	foreign := dial("controller", outsider.Token)
	send(foreign, Message{Kind: "join", Target: hostDevice.ID, Source: phoneDevice.ID, Mode: ModeView})
	read(foreign, "error")
	viewer := dial("controller", phone.Token)
	send(viewer, Message{Kind: "join", Target: hostDevice.ID, Source: phoneDevice.ID, Mode: ModeView})
	request := read(host, "request")
	if request.Requester == nil || request.Requester.Name != "Test iPhone" || request.Requester.Platform != "ios" {
		t.Fatalf("wrong requester: %+v", request.Requester)
	}
	read(viewer, "waiting")
	send(host, Message{Kind: "approval", Mode: ModeView})
	read(viewer, "accepted")
	read(host, "accepted")
	viewer.CloseNow()
	host.CloseNow()
	// Logout actively closes the controller presence, rather than waiting for
	// its normal heartbeat; it also immediately fails future authentication.
	accountRequest(t, server.URL, "DELETE", "/api/account/session", phone.Token, nil, 204, nil)
	closeCtx, closeCancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer closeCancel()
	if err := readUntilClosed(closeCtx, presence); err != nil {
		t.Fatalf("presence did not close promptly after logout: %v", err)
	}
	devices = nil
	accountRequest(t, server.URL, "GET", "/api/account/devices", desktop.Token, nil, 200, &devices)
	found := false
	for _, d := range devices {
		if d.ID == phoneDevice.ID {
			found = true
			if d.Online || d.Accepts {
				t.Fatalf("logged-out phone still available: %+v", d)
			}
		}
	}
	if !found {
		t.Fatal("offline device history was lost")
	}
}

func TestControllerPresenceAndroidAndSessionBinding(t *testing.T) {
	store := accountsForTest(t)
	server := accountSocketServer(t, store)
	credentials := Credentials{User: "binding-test@example.com", Password: "test password 001"}
	var other AccountSession
	registered := seedAccountSession(t, store, server.URL, credentials)
	accountRequest(t, server.URL, "POST", "/api/accounts/login", "", credentials, 200, &other)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	dial := func(role, token string) *websocket.Conn {
		t.Helper()
		c, e := DialAuthorized(ctx, server.URL, role, token)
		if e != nil {
			t.Fatal(e)
		}
		t.Cleanup(func() { c.CloseNow() })
		return c
	}
	send := func(c *websocket.Conn, m Message) {
		t.Helper()
		if e := Write(ctx, c, m); e != nil {
			t.Fatal(e)
		}
	}
	read := func(c *websocket.Conn, k string) Message {
		t.Helper()
		m, e := Read(ctx, c)
		if e != nil || m.Kind != k {
			t.Fatalf("got %s, want %s: %v", m.Kind, k, e)
		}
		return m
	}
	phone := Device{ID: strings.Repeat("c", 32), Name: "Android phone", Platform: "android"}
	host := Device{ID: strings.Repeat("d", 32), Name: "Mac", Platform: "macos", Accepts: true}
	p := dial("account/presence", registered.Token)
	send(p, Message{Kind: "register", Device: &phone})
	read(p, "ready")
	h := dial("account/host", registered.Token)
	send(h, Message{Kind: "register", Device: &host})
	read(h, "ready")
	v := dial("controller", other.Token)
	send(v, Message{Kind: "join", Target: host.ID, Source: phone.ID, Mode: ModeView})
	if request := read(h, "request"); request.Requester != nil {
		t.Fatalf("different login could impersonate controller: %+v", request.Requester)
	}
	read(v, "waiting")
	v.CloseNow()
	h.CloseNow()
	p.CloseNow()
	deadline := time.Now().Add(3 * time.Second)
	for {
		var list []Device
		accountRequest(t, server.URL, "GET", "/api/account/devices", other.Token, nil, 200, &list)
		offline := false
		for _, d := range list {
			if d.ID == phone.ID && !d.Online && !d.Accepts {
				offline = true
			}
		}
		if offline {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("closed presence still online: %+v", list)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

// A signed-in app keeps its presence and, while it accepts sessions, also a
// host connection for the same device. Both run on the device's session.
func TestPresenceAndHostShareADevice(t *testing.T) {
	store := accountsForTest(t)
	server := httptest.NewServer(NewServer(ServerConfig{Accounts: store, IssueICE: func(time.Time) []ICEServer {
		return []ICEServer{{URLs: []string{"turn:127.0.0.1:3478"}, Username: "test", Credential: "test"}}
	}}))
	defer server.Close()
	var laptop AccountSession
	credentials := Credentials{User: "coexist-test@example.com", Password: "test password 001"}
	mac := seedAccountSession(t, store, server.URL, credentials)
	accountRequest(t, server.URL, "POST", "/api/accounts/login", "", credentials, 200, &laptop)
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	dial := func(role, token string) *websocket.Conn {
		t.Helper()
		conn, err := DialAuthorized(ctx, server.URL, role, token)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { conn.CloseNow() })
		return conn
	}
	send := func(conn *websocket.Conn, msg Message) {
		t.Helper()
		if err := Write(ctx, conn, msg); err != nil {
			t.Fatal(err)
		}
	}
	read := func(conn *websocket.Conn, kind string) Message {
		t.Helper()
		for {
			msg, err := Read(ctx, conn)
			if err != nil {
				t.Fatalf("expected %q: %v", kind, err)
			}
			if msg.Kind == "devices" && kind != "devices" {
				continue
			}
			if msg.Kind != kind {
				t.Fatalf("got %q (%s), expected %q", msg.Kind, msg.Error, kind)
			}
			return msg
		}
	}
	status := func(id string) Device {
		t.Helper()
		var devices []Device
		accountRequest(t, server.URL, "GET", "/api/account/devices", laptop.Token, nil, 200, &devices)
		for _, d := range devices {
			if d.ID == id {
				return d
			}
		}
		t.Fatalf("device %s missing", id)
		return Device{}
	}
	macDevice := Device{ID: strings.Repeat("c", 32), Name: "Test Mac", Platform: "macos"}
	laptopDevice := Device{ID: strings.Repeat("d", 32), Name: "Test Laptop", Platform: "macos"}
	presence := dial("account/presence", mac.Token)
	send(presence, Message{Kind: "register", Device: &macDevice})
	read(presence, "ready")
	controller := dial("account/presence", laptop.Token)
	send(controller, Message{Kind: "register", Device: &laptopDevice})
	read(controller, "ready")
	if d := status(macDevice.ID); !d.Online || d.Accepts {
		t.Fatalf("presence only: %+v", d)
	}
	refused := dial("controller", laptop.Token)
	send(refused, Message{Kind: "join", Target: macDevice.ID, Source: laptopDevice.ID, Mode: ModeControl})
	if msg := read(refused, "error"); msg.ErrorCode != "account_host_unavailable" {
		t.Fatalf("unexpected refusal: %+v", msg)
	}
	disabled := dial("account/host", mac.Token)
	send(disabled, Message{Kind: "register", Device: &macDevice})
	read(disabled, "ready")
	refused = dial("controller", laptop.Token)
	send(refused, Message{Kind: "join", Target: macDevice.ID, Mode: ModeControl})
	if msg := read(refused, "error"); msg.ErrorCode != "account_host_disabled" {
		t.Fatalf("explicit refusal was treated as a temporary outage: %+v", msg)
	}
	// Cancel the non-accepting registration and wait for it to leave before
	// registering an accepting one. The app's presence stays online.
	disabled.CloseNow()
	deadline := time.Now().Add(5 * time.Second)
	for {
		probe := dial("controller", laptop.Token)
		send(probe, Message{Kind: "join", Target: macDevice.ID, Mode: ModeControl})
		if read(probe, "error").ErrorCode == "account_host_unavailable" {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("disabled host did not unregister")
		}
		time.Sleep(100 * time.Millisecond)
	}
	// Another session cannot add a host for this device.
	hosting := macDevice
	hosting.Accepts = true
	foreign := dial("account/host", laptop.Token)
	send(foreign, Message{Kind: "register", Device: &hosting})
	read(foreign, "error")
	host := dial("account/host", mac.Token)
	send(host, Message{Kind: "register", Device: &hosting})
	read(host, "ready")
	if d := status(macDevice.ID); !d.Online || !d.Accepts || d.Busy {
		t.Fatalf("with host: %+v", d)
	}
	viewer := dial("controller", laptop.Token)
	send(viewer, Message{Kind: "join", Target: macDevice.ID, Source: laptopDevice.ID, Mode: ModeControl})
	request := read(host, "request")
	if request.Requester == nil || request.Requester.Name != "Test Laptop" {
		t.Fatalf("wrong requester: %+v", request.Requester)
	}
	if d := status(macDevice.ID); !d.Busy || d.ControllerID != laptopDevice.ID || d.Controller == nil || d.Controller.Name != "Test Laptop" {
		t.Fatalf("busy device without its controller: %+v", d)
	}
	read(viewer, "waiting")
	send(host, Message{Kind: "approval", Mode: ModeControl})
	read(host, "accepted")
	if msg := read(viewer, "accepted"); msg.RelayOnly {
		t.Fatalf("initial session should select its route automatically: %+v", msg)
	}
	send(host, Message{Kind: "offer", SDP: "v=0"})
	read(viewer, "offer")
	send(viewer, Message{Kind: "answer", SDP: "v=0"})
	read(host, "answer")
	// A route switch may arrive before the old viewer has closed.
	joinRelay := Message{Kind: "join", Target: macDevice.ID, Source: laptopDevice.ID, Mode: ModeControl, RelayOnly: true}
	busy := dial("controller", laptop.Token)
	send(busy, joinRelay)
	if msg := read(busy, "error"); msg.ErrorCode != "account_host_busy" {
		t.Fatalf("unexpected refusal before the old session closed: %+v", msg)
	}

	viewer.CloseNow()
	read(host, "end")
	if err := readUntilClosed(ctx, host); err != nil {
		t.Fatalf("host session not ended by disconnect: %v", err)
	}
	deadline = time.Now().Add(5 * time.Second)
	for {
		d := status(macDevice.ID)
		if !d.Online || !d.Accepts {
			t.Fatalf("agent restart leaked into device list: %+v", d)
		}
		if !d.Busy {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("host stayed busy")
		}
		time.Sleep(10 * time.Millisecond)
	}
	// A normal click must survive a gap longer than the ICE retry window.
	viewer = dial("controller", laptop.Token)
	send(viewer, joinRelay)
	time.Sleep(550 * time.Millisecond)
	host = dial("account/host", mac.Token)
	send(host, Message{Kind: "register", Device: &hosting})
	read(host, "ready")
	read(host, "request")
	read(viewer, "waiting")
	send(host, Message{Kind: "approval", Mode: ModeControl})
	read(host, "accepted")
	if msg := read(viewer, "accepted"); !msg.RelayOnly {
		t.Fatalf("reconnecting lost relay-only policy: %+v", msg)
	}
	send(host, Message{Kind: "offer", SDP: "v=0"})
	read(viewer, "offer")
	send(viewer, Message{Kind: "answer", SDP: "v=0"})
	read(host, "answer")
	// Reasons a host gives reach the viewer; anything else it adds does not.
	send(host, Message{Kind: "end", ErrorCode: sigproto.ErrRecoveryFailed, Error: "private"})
	if msg := read(viewer, "end"); msg.ErrorCode != sigproto.ErrRecoveryFailed || msg.Error != "" {
		t.Fatalf("lost path reached the viewer as a hang-up: %+v", msg)
	}
	read(host, "end")
	if err := readUntilClosed(ctx, host); err != nil {
		t.Fatalf("reconnected host session did not close: %v", err)
	}
	// A lost agent cannot leave a permanently actionable directory entry.
	deadline = time.Now().Add(hostReturnGrace + 2*time.Second)
	for {
		d := status(macDevice.ID)
		if !d.Online {
			t.Fatal("persistent presence disappeared")
		}
		if !d.Accepts && !d.Busy {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("host grace did not expire")
		}
		time.Sleep(100 * time.Millisecond)
	}
	// Let the server record both devices offline before the store goes.
	presence.CloseNow()
	controller.CloseNow()
	for _, id := range []string{macDevice.ID, laptopDevice.ID} {
		for status(id).Online {
			if time.Now().After(deadline.Add(5 * time.Second)) {
				t.Fatalf("%s still online", id)
			}
			time.Sleep(50 * time.Millisecond)
		}
	}
}

// Taking over ends the session a host is serving; the request returns when
// a new host connection for the device is up.
func TestTakeOverDevice(t *testing.T) {
	store := accountsForTest(t)
	server := accountSocketServer(t, store)
	var laptop AccountSession
	credentials := Credentials{User: "takeover-test@example.com", Password: "test password 001"}
	mac := seedAccountSession(t, store, server.URL, credentials)
	accountRequest(t, server.URL, "POST", "/api/accounts/login", "", credentials, 200, &laptop)
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	hosting := Device{ID: strings.Repeat("e", 32), Name: "Taken Mac", Platform: "macos", Accepts: true}
	register := func() *websocket.Conn {
		conn, err := DialAuthorized(ctx, server.URL, "account/host", mac.Token)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { conn.CloseNow() })
		if err := Write(ctx, conn, Message{Kind: "register", Device: &hosting}); err != nil {
			t.Fatal(err)
		}
		if msg, err := Read(ctx, conn); err != nil || msg.Kind != "ready" {
			t.Fatalf("host not ready: %v %+v", err, msg)
		}
		return conn
	}
	path := "/api/account/devices/" + hosting.ID + "/takeover"
	accountRequest(t, server.URL, "POST", path, laptop.Token, nil, 409, nil)
	host := register()
	// Not busy: nothing to end.
	accountRequest(t, server.URL, "POST", path, laptop.Token, nil, 204, nil)
	viewer, err := DialAuthorized(ctx, server.URL, "controller", laptop.Token)
	if err != nil {
		t.Fatal(err)
	}
	defer viewer.CloseNow()
	if err := Write(ctx, viewer, Message{Kind: "join", Target: hosting.ID, Mode: ModeControl}); err != nil {
		t.Fatal(err)
	}
	if msg, err := Read(ctx, host); err != nil || msg.Kind != "request" {
		t.Fatalf("no request: %v %+v", err, msg)
	}
	// The takeover POST waits for the next host. Run it in the background
	// so all websocket assertions (including register) stay on the test goroutine.
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, server.URL+path, nil)
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Authorization", "Bearer "+laptop.Token)
	result := make(chan error, 1)
	go func() {
		resp, err := server.Client().Do(req)
		if err == nil {
			resp.Body.Close()
			if resp.StatusCode != http.StatusNoContent {
				err = fmt.Errorf("takeover: got %s, want 204", resp.Status)
			}
		}
		result <- err
	}()
	// "end" is sent before the old host is unregistered. Only the socket
	// closing guarantees that the directory entry has been removed.
	if msg, err := Read(ctx, host); err != nil || msg.Kind != "end" {
		t.Fatalf("expected host end: %v %+v", err, msg)
	}
	if err := readUntilClosed(ctx, host); err != nil {
		t.Fatal(err)
	}
	register()
	if err := <-result; err != nil {
		t.Fatal(err)
	}
}

func TestResidentTakeoverDeliversEndAndBlocksEvictedRejoin(t *testing.T) {
	store := accountsForTest(t)
	server := accountSocketServer(t, store)
	credentials := Credentials{User: "takeover-resident@example.com", Password: "test password 001"}
	mac := seedAccountSession(t, store, server.URL, credentials)
	var desktop, phone AccountSession
	desktopID := strings.Repeat("d", 32)
	phoneID := strings.Repeat("b", 32)
	accountRequest(t, server.URL, "POST", "/api/accounts/login", "", Credentials{
		User: credentials.User, Password: credentials.Password,
		Device: &LoginDevice{ID: desktopID, Name: "Controller Desktop", Platform: "macos"},
	}, 200, &desktop)
	accountRequest(t, server.URL, "POST", "/api/accounts/login", "", Credentials{
		User: credentials.User, Password: credentials.Password,
		Device: &LoginDevice{ID: phoneID, Name: "Controller Phone", Platform: "android"},
	}, 200, &phone)

	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()

	hosting := Device{ID: strings.Repeat("a", 32), Name: "Resident Mac", Platform: "macos", Accepts: true}
	host, err := DialAuthorized(ctx, server.URL, "account/host", mac.Token)
	if err != nil {
		t.Fatal(err)
	}
	defer host.CloseNow()
	if err := Write(ctx, host, Message{Kind: "register", Resident: true, Device: &hosting}); err != nil {
		t.Fatal(err)
	}
	if msg, err := Read(ctx, host); err != nil || msg.Kind != "ready" || !msg.Resident {
		t.Fatalf("resident host not ready: %v %+v", err, msg)
	}

	// Desktop connects and pairs fully (approval -> accepted -> offer -> answer).
	desktopConn, err := DialAuthorized(ctx, server.URL, "controller", desktop.Token)
	if err != nil {
		t.Fatal(err)
	}
	defer desktopConn.CloseNow()
	if err := Write(ctx, desktopConn, Message{
		Kind: "join", Target: hosting.ID, Source: desktopID, Mode: ModeControl, ICERestart: true,
	}); err != nil {
		t.Fatal(err)
	}
	if msg, err := Read(ctx, host); err != nil || msg.Kind != "request" {
		t.Fatalf("host missing request: %v %+v", err, msg)
	}
	if err := Write(ctx, host, Message{Kind: "approval", Mode: ModeControl, ICERestart: true}); err != nil {
		t.Fatal(err)
	}
	if msg, err := Read(ctx, host); err != nil || msg.Kind != "accepted" {
		t.Fatalf("host missing accepted: %v %+v", err, msg)
	}
	if msg, err := Read(ctx, desktopConn); err != nil || msg.Kind != "waiting" {
		t.Fatalf("desktop missing waiting: %v %+v", err, msg)
	}
	if msg, err := Read(ctx, desktopConn); err != nil || msg.Kind != "accepted" {
		t.Fatalf("desktop missing accepted: %v %+v", err, msg)
	}
	if err := Write(ctx, host, Message{Kind: "offer", SDP: "v=0\r\n"}); err != nil {
		t.Fatal(err)
	}
	if msg, err := Read(ctx, desktopConn); err != nil || msg.Kind != "offer" {
		t.Fatalf("desktop missing offer: %v %+v", err, msg)
	}
	if err := Write(ctx, desktopConn, Message{Kind: "answer", SDP: "v=0\r\n"}); err != nil {
		t.Fatal(err)
	}
	if msg, err := Read(ctx, host); err != nil || msg.Kind != "answer" {
		t.Fatalf("host missing answer: %v %+v", err, msg)
	}

	// Resident host responds to end + reset-host on the SAME WebSocket.
	hostIdleSent := make(chan error, 1)
	go func() {
		for {
			msg, err := Read(ctx, host)
			if err != nil {
				hostIdleSent <- err
				return
			}
			if msg.Kind == "reset-host" {
				hostIdleSent <- Write(ctx, host, Message{Kind: "host-idle"})
				return
			}
		}
	}()

	// Displaced desktop must receive explicit "end" (not silent EOF).
	desktopEnd := make(chan Message, 1)
	go func() {
		msg, err := Read(ctx, desktopConn)
		if err == nil {
			desktopEnd <- msg
		} else {
			desktopEnd <- Message{Kind: "err", Error: err.Error()}
		}
	}()

	// Phone takes over.
	path := "/api/account/devices/" + hosting.ID + "/takeover"
	accountRequest(t, server.URL, "POST", path, phone.Token, nil, 204, nil)

	if err := <-hostIdleSent; err != nil {
		t.Fatalf("resident host reset failed: %v", err)
	}
	if msg := <-desktopEnd; msg.Kind != "end" {
		t.Fatalf("displaced desktop got %+v, want kind=end", msg)
	}

	// Even if displaced desktop aggressively tries to rejoin immediately,
	// the takeover lease must block it with account_host_busy.
	rejoin, err := DialAuthorized(ctx, server.URL, "controller", desktop.Token)
	if err != nil {
		t.Fatal(err)
	}
	defer rejoin.CloseNow()
	if err := Write(ctx, rejoin, Message{
		Kind: "join", Target: hosting.ID, Source: desktopID, Mode: ModeControl, ICERestart: true,
	}); err != nil {
		t.Fatal(err)
	}
	if msg, err := Read(ctx, rejoin); err != nil || msg.Kind != "error" || msg.ErrorCode != "account_host_busy" {
		t.Fatalf("evicted desktop rejoin got err=%v msg=%+v, want account_host_busy", err, msg)
	}

	// Phone (the taker) joins cleanly on the SAME resident host socket.
	phoneConn, err := DialAuthorized(ctx, server.URL, "controller", phone.Token)
	if err != nil {
		t.Fatal(err)
	}
	defer phoneConn.CloseNow()
	if err := Write(ctx, phoneConn, Message{
		Kind: "join", Target: hosting.ID, Source: phoneID, Mode: ModeControl, ICERestart: true, Handoff: true,
	}); err != nil {
		t.Fatal(err)
	}
	if msg, err := Read(ctx, host); err != nil || msg.Kind != "request" || msg.Source != phoneID {
		t.Fatalf("host did not receive phone's request: err=%v msg=%+v", err, msg)
	}

	// Now verify the reverse direction: desktop takes over from mobile handoff!
	if err := Write(ctx, host, Message{Kind: "approval", Mode: ModeControl, ICERestart: true, Handoff: true}); err != nil {
		t.Fatal(err)
	}
	if msg, err := Read(ctx, host); err != nil || msg.Kind != "accepted" {
		t.Fatalf("host missing accepted for phone: %v %+v", err, msg)
	}
	if msg, err := Read(ctx, phoneConn); err != nil || msg.Kind != "waiting" {
		t.Fatalf("phone missing waiting: %v %+v", err, msg)
	}
	phoneAccepted, err := Read(ctx, phoneConn)
	if err != nil || phoneAccepted.Kind != "accepted" || phoneAccepted.ResumeID == "" {
		t.Fatalf("phone missing handoff accepted: %v %+v", err, phoneAccepted)
	}
	if err := Write(ctx, host, Message{Kind: "offer", SDP: "v=0\r\n"}); err != nil {
		t.Fatal(err)
	}
	if msg, err := Read(ctx, phoneConn); err != nil || msg.Kind != "offer" {
		t.Fatalf("phone missing offer: %v %+v", err, msg)
	}
	if err := Write(ctx, phoneConn, Message{Kind: "answer", SDP: "v=0\r\n"}); err != nil {
		t.Fatal(err)
	}
	if msg, err := Read(ctx, host); err != nil || msg.Kind != "answer" {
		t.Fatalf("host missing phone answer: %v %+v", err, msg)
	}

	hostIdleSent2 := make(chan error, 1)
	go func() {
		for {
			msg, err := Read(ctx, host)
			if err != nil {
				hostIdleSent2 <- err
				return
			}
			if msg.Kind == "reset-host" {
				hostIdleSent2 <- Write(ctx, host, Message{Kind: "host-idle"})
				return
			}
		}
	}()
	phoneEnd := make(chan Message, 1)
	go func() {
		msg, err := Read(ctx, phoneConn)
		if err == nil {
			phoneEnd <- msg
		} else {
			phoneEnd <- Message{Kind: "err", Error: err.Error()}
		}
	}()

	accountRequest(t, server.URL, "POST", path, desktop.Token, nil, 204, nil)
	if err := <-hostIdleSent2; err != nil {
		t.Fatalf("resident host reset 2 failed: %v", err)
	}
	if msg := <-phoneEnd; msg.Kind != "end" {
		t.Fatalf("displaced phone got %+v, want kind=end", msg)
	}

	// Desktop joins cleanly after taking over from phone.
	desktopConn2, err := DialAuthorized(ctx, server.URL, "controller", desktop.Token)
	if err != nil {
		t.Fatal(err)
	}
	defer desktopConn2.CloseNow()
	if err := Write(ctx, desktopConn2, Message{
		Kind: "join", Target: hosting.ID, Source: desktopID, Mode: ModeControl, ICERestart: true,
	}); err != nil {
		t.Fatal(err)
	}
	if msg, err := Read(ctx, host); err != nil || msg.Kind != "request" || msg.Source != desktopID {
		t.Fatalf("host did not receive desktop's takeover request: err=%v msg=%+v", err, msg)
	}
}
