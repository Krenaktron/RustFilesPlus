#!/bin/bash
# Compiles rfp-server.rc into rfp-server.res with Zig's resource compiler (zig rc). Run it after changing the .rc or the icon;
# the .res is kept in git so that building needs no resource compiler.
set -euo pipefail
cd "$(dirname "$0")"
"${ZIG:-zig}" rc /fo rfp-server.res -- rfp-server.rc
echo "rfp-server.res: $(wc -c < rfp-server.res) bytes"
