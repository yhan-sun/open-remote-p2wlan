// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package main

import (
	"github.com/pepedd864/open-remote/internal/loginscreen"
	"github.com/pepedd864/open-remote/internal/winsvc"
)

func init() { winsvc.LoginListener = loginscreen.WindowsService }
