#!/usr/bin/env bash
# Check the PE import, not strings in GTK's help text or the package name.
# MSYS2 can satisfy the package dependency with a different AccessKit ABI.
set -euo pipefail
bin="${1:?expected a directory containing the GTK DLL}"
dll="$(objdump -p "$bin/libgtk-4-1.dll" |
    awk 'tolower($0) ~ /dll name:.*accesskit/ { print $3 }')"
if [ -z "$dll" ]; then
    echo "GTK lacks the AccessKit accessibility backend" >&2
    exit 1
fi
if [ ! -f "$bin/$dll" ]; then
    echo "GTK imports $dll but it is missing from $bin" >&2
    exit 1
fi
