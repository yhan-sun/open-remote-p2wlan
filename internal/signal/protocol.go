// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package signal

import (
	"context"

	"github.com/coder/websocket"
	"github.com/coder/websocket/wsjson"

	sigclient "github.com/pepedd864/open-remote/internal/signal/client"
	sigproto "github.com/pepedd864/open-remote/internal/signal/proto"
)

const (
	ModeView     = sigproto.ModeView
	ModeControl  = sigproto.ModeControl
	ModeFiles    = sigproto.ModeFiles
	ModeTerminal = sigproto.ModeTerminal
	ModeDisplay  = sigproto.ModeDisplay
	messageLimit = sigproto.MessageLimit
)

type (
	ICEServer         = sigproto.ICEServer
	DeviceLabel       = sigproto.DeviceLabel
	Credentials       = sigproto.Credentials
	LoginDevice       = sigproto.LoginDevice
	AccountSession    = sigproto.AccountSession
	DeviceDetails     = sigproto.DeviceDetails
	Device            = sigproto.Device
	DisplayInvitation = sigproto.DisplayInvitation
	toolEvent         = sigproto.ToolEvent
	Message           = sigproto.Message
	Profile           = sigproto.Profile
)

func OnlyLoopbackTURN(servers []ICEServer) bool {
	return sigproto.OnlyLoopbackTURN(servers)
}

func VideoProfile(name string) (Profile, bool) {
	return sigproto.VideoProfile(name)
}

func isLoopback(host string) bool {
	return sigclient.IsLoopback(host)
}

func Endpoint(origin, role string) (string, error) {
	return sigclient.Endpoint(origin, role)
}

func Dial(ctx context.Context, origin, role string) (*websocket.Conn, error) {
	return sigclient.Dial(ctx, origin, role)
}

func DialAuthorized(ctx context.Context, origin, role, token string) (*websocket.Conn, error) {
	return sigclient.DialAuthorized(ctx, origin, role, token)
}

func Read(ctx context.Context, conn *websocket.Conn) (Message, error) {
	return sigclient.Read(ctx, conn)
}

func readMessage(ctx context.Context, conn *websocket.Conn) (*Message, error) {
	msg := new(Message)
	if err := wsjson.Read(ctx, conn, msg); err != nil {
		return nil, err
	}
	return msg, nil
}

func Write(ctx context.Context, conn *websocket.Conn, msg Message) error {
	return sigclient.Write(ctx, conn, msg)
}
