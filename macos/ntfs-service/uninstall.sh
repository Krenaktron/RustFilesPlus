#!/bin/bash
# Krenaktron fork: removes the NTFS reading service (see install.sh). Run as root.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "must run as root" >&2; exit 1; }
LABEL=com.krenaktron.rustyfiles.mfthelper
launchctl bootout "system/$LABEL" 2>/dev/null || true
rm -f "/Library/LaunchDaemons/$LABEL.plist" "/Library/PrivilegedHelperTools/$LABEL" /var/run/com.krenaktron.rustyfiles.mft.sock
echo "removed"
