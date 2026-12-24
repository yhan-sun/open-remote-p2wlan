#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
# OpenRemote original portions only. Copyright (c) 2026 pepedd864.
# See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
# Third-party materials retain their own licenses. See THIRD_PARTY.md.

# Sign the built macOS app with the stable OpenRemote signing identity and
# package a DMG + SHA-256. The identity is a fixed self-signed code-signing
# certificate, so macOS TCC (Accessibility, Screen Recording) keeps accepting
# later builds instead of treating every install as a new application.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
app="${1:-$repo/apps/openremote/build/macos/Build/Products/Release/OpenRemote.app}"
out="${2:-$repo/.build}"
identity="${OPENREMOTE_SIGN_IDENTITY:-OpenRemote Stable Signing}"
entitlements="$repo/apps/openremote/macos/Runner/Release.entitlements"
cert_pem="$repo/scripts/signing/OpenRemoteStableSigning.cer"

[ -d "$app" ] || { echo "missing app bundle: $app" >&2; exit 1; }
[ -f "$cert_pem" ] || { echo "missing signing certificate: $cert_pem" >&2; exit 1; }

keychain="${OPENREMOTE_SIGN_KEYCHAIN:-}"
cleanup_keychain=""
if [ -z "$keychain" ]; then
  # Local build: use the private signing files kept outside git in
  # .build/signing (or paths supplied through the environment).
  p12="${OPENREMOTE_SIGN_P12:-$repo/.build/signing/cert.p12}"
  password_file="${OPENREMOTE_SIGN_PASSWORD_FILE:-$repo/.build/signing/password.txt}"
  [ -f "$p12" ] || { echo "missing local signing key: $p12" >&2; exit 1; }
  [ -f "$password_file" ] || { echo "missing local signing password: $password_file" >&2; exit 1; }
  keychain="$repo/.build/signing/sign-$$.keychain-db"
  keychain_password="$(openssl rand -hex 24)"
  rm -f "$keychain"
  security create-keychain -p "$keychain_password" "$keychain"
  security unlock-keychain -p "$keychain_password" "$keychain"
  security import "$p12" -k "$keychain" -P "$(cat "$password_file")" -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$keychain_password" "$keychain" >/dev/null
  security add-trusted-cert -r trustRoot -k "$keychain" "$cert_pem" >/dev/null
  cleanup_keychain="$keychain"
  trap 'security delete-keychain "$cleanup_keychain" 2>/dev/null || true' EXIT
fi

# Sign nested frameworks/helpers first, then the outer bundle with its release
# entitlements. --deep alone would drop the main app's entitlements.
codesign --force --deep --sign "$identity" --keychain "$keychain" "$app"
codesign --force --sign "$identity" --keychain "$keychain" --entitlements "$entitlements" "$app"

codesign --verify --deep --strict --verbose=2 "$app"
requirement="$(codesign -d -r- "$app" 2>&1 | grep 'designated =>' || true)"
echo "$requirement"
case "$requirement" in
  *'certificate leaf = H"'*) ;;
  *) echo "app was not signed with the stable certificate identity" >&2; exit 1 ;;
esac

plist="$app/Contents/Info.plist"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")"
build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")"
archs="$(lipo -archs "$app/Contents/MacOS/OpenRemote" | tr ' ' '\n' | sort | tr '\n' ' ')"
case "$archs" in
  *arm64*x86_64*|*x86_64*arm64*) arch="universal" ;;
  *arm64*) arch="arm64" ;;
  *x86_64*) arch="x86_64" ;;
  *) echo "unexpected architectures: $archs" >&2; exit 1 ;;
esac

mkdir -p "$out"
name="OpenRemote-${version}+${build}-macos-${arch}.dmg"
dmg="$out/$name"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"; if [ -n "$cleanup_keychain" ]; then security delete-keychain "$cleanup_keychain" 2>/dev/null || true; fi' EXIT
cp -R "$app" "$stage/OpenRemote.app"
ln -s /Applications "$stage/Applications"
rm -f "$dmg" "$dmg.sha256"
hdiutil create -volname "OpenRemote" -srcfolder "$stage" -ov -format UDZO "$dmg" >/dev/null
(cd "$out" && shasum -a 256 "$name" > "$name.sha256")
echo "$dmg"
