// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

//go:build windows || (darwin && !ios)

package main

import (
	"context"
	"github.com/pepedd864/open-remote/internal/loginscreen"
	"os"
)

var loginAgent func(context.Context) error

func loginCommand(ctx context.Context, args []string) error {
	if len(args) == 1 && args[0] == "serve" && loginAgent != nil {
		return loginAgent(ctx)
	}
	return loginscreen.Setup(ctx, args, os.Stdin, os.Stdout)
}
