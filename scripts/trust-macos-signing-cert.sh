#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
# OpenRemote original portions only. Copyright (c) 2026 pepedd864.
# See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
# Third-party materials retain their own licenses. See THIRD_PARTY.md.

# Trust the public OpenRemote Stable Signing certificate on this Mac. Run once
# per Mac; future builds signed with the same identity keep their macOS TCC
# permissions (Accessibility, Screen Recording, Full Disk Access).
set -euo pipefail
cert="$(cd "$(dirname "$0")" && pwd)/signing/OpenRemoteStableSigning.cer"
[ -f "$cert" ] || { echo "missing certificate: $cert" >&2; exit 1; }
security add-trusted-cert -r trustRoot -k "$HOME/Library/Keychains/login.keychain-db" "$cert"
echo "Trusted OpenRemote Stable Signing on this Mac."
security find-certificate -c "OpenRemote Stable Signing" -Z "$HOME/Library/Keychains/login.keychain-db" 2>/dev/null | head -4 || true
