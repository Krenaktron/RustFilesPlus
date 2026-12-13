#!/bin/bash
# Krenaktron fork: installs the NTFS reading service of the instant search (rf-mft-helper), once.
# Run as root by the app (Settings › Instant search), after macOS asks for the password:
#   install.sh <rf-mft-helper inside the app> <uid of the account that may use it>
# The service only sends the MFT of an NTFS partition, read-only (see crates/rf-mac/src/bin/rf-mft-helper.rs).
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "must run as root" >&2; exit 1; }
SRC="${1:?helper path}"
OWNER="${2:?uid}"
[[ "$OWNER" =~ ^[0-9]+$ ]] || { echo "not a uid: $OWNER" >&2; exit 1; }
[ -f "$SRC" ] || { echo "no helper at $SRC" >&2; exit 1; }
LABEL=com.krenaktron.rustyfiles.mfthelper
DEST=/Library/PrivilegedHelperTools/$LABEL
PLIST=/Library/LaunchDaemons/$LABEL.plist

# a service already running is stopped before the new one starts (never two)
launchctl bootout "system/$LABEL" 2>/dev/null || true

# root's copy, out of the app: the account cannot change what runs as root
mkdir -p /Library/PrivilegedHelperTools
install -o root -g wheel -m 755 "$SRC" "$DEST"

cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$LABEL</string>
    <key>ProgramArguments</key>
    <array><string>$DEST</string><string>--serve</string><string>$OWNER</string></array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><true/>
    <key>ProcessType</key><string>Background</string>
</dict>
</plist>
PLIST
chown root:wheel "$PLIST"
chmod 644 "$PLIST"
launchctl bootstrap system "$PLIST"
echo "installed"
