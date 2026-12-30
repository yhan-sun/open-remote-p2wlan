#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-only
# OpenRemote original portions only. Copyright (c) 2026 pepedd864.
# See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
# Third-party materials retain their own licenses. See THIRD_PARTY.md.

# Explicit, local administrator action. Run from a trusted checkout. The
# signed-in desktop app never runs as root. Only the LoginWindow session is
# eligible to launch the two pinned components, starting at the next login.
set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077
[ "$(id -u)" = 0 ] || { echo "Administrator privileges required" >&2; exit 1; }
case "${2:-}" in
  prod) bundle=org.openremote.app ;;
  *) echo "usage: $0 install prod app-path certificate-sha1 | remove prod" >&2; exit 2 ;;
esac
label="$bundle.login-screen"
tool="/Library/PrivilegedHelperTools/$label"
plist="/Library/LaunchAgents/$label.plist"
grant="/private/var/db/$label.access"
for dir in /Library/PrivilegedHelperTools /Library/LaunchAgents; do
  [ ! -L "$dir" ] || exit 1
  mkdir -p -m 755 "$dir"
  [ "$(stat -f %u "$dir")" = 0 ] || exit 1
  perm=$(stat -f %Lp "$dir")
  [ $((0$perm & 022)) = 0 ] || exit 1
done
case "$1" in
  remove)
    # Remove the grant first, including after a failed/partial installation.
    for item in "$grant" "$plist" "$tool-media" "$tool"; do
      [ ! -L "$item" ] || exit 1
      if [ -e "$item" ]; then
        [ -f "$item" ] && [ "$(stat -f %u "$item")" = 0 ] || exit 1
        rm "$item"
      fi
    done
    exit 0 ;;
  install) [ "$#" = 4 ] || exit 2 ;;
  *) exit 2 ;;
esac
app=$3
certificate=$4
[ "${#certificate}" = 40 ] || exit 2
case "$certificate" in *[!0-9A-Fa-f]*) exit 2 ;; esac
for item in "$grant" "$tool" "$tool-media" "$plist"; do
  [ ! -L "$item" ] && [ ! -e "$item" ] || { echo "Existing installation, remove explicitly first" >&2; exit 1; }
done
stage=$(mktemp -d /Library/PrivilegedHelperTools/.openremote-login.XXXXXXXX)
published=''
cleanup() {
  if [ "$published" != complete ]; then
    for item in $published; do rm "$item"; done
  fi
  for file in "$stage/host" "$stage/media" "$stage/agent"; do
    if [ -f "$file" ]; then rm "$file"; fi
  done
  rmdir "$stage"
}
trap cleanup EXIT
codesign --verify --strict --deep --test-requirement="=identifier \"$bundle\" and certificate leaf = H\"$certificate\"" "$app"
# Verify the bytes in protected staging, not a mutable source pathname.
cat < "$app/Contents/MacOS/open-remote" > "$stage/host"
cat < "$app/Contents/MacOS/login-media" > "$stage/media"
codesign --verify --strict --test-requirement="=identifier \"open-remote\" and certificate leaf = H\"$certificate\"" "$stage/host"
codesign --verify --strict --test-requirement="=identifier \"$bundle.login-media\" and certificate leaf = H\"$certificate\"" "$stage/media"
cat > "$stage/agent" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>Label</key><string>$label</string>
  <key>LimitLoadToSessionType</key><string>LoginWindow</string>
  <key>ProgramArguments</key><array>
    <string>$tool</string><string>login-screen</string><string>serve</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>ProcessType</key><string>Interactive</string>
</dict></plist>
PLIST
plutil -lint "$stage/agent"
chown root:wheel "$stage/host" "$stage/media" "$stage/agent"
chmod 755 "$stage/host" "$stage/media"
chmod 644 "$stage/agent"
ln "$stage/host" "$tool"
published=$tool
ln "$stage/media" "$tool-media"
published="$published $tool-media"
ln "$stage/agent" "$plist"
published=complete
echo "LoginWindow component installed. Disabled until an administrator pairs one controller."
