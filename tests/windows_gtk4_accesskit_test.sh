#!/usr/bin/env bash
# Exercise the installed GTK's real PE import without changing the runner.
set -euo pipefail
bin="${MINGW_PREFIX:-/ucrt64}/bin"
check="$(dirname "$0")/../scripts/windows/check-gtk-accesskit.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cp "$bin/libgtk-4-1.dll" "$tmp/"
runtimes=("$bin"/libaccesskit-c-*.dll)
cp "${runtimes[0]}" "$tmp/libaccesskit-c-wrong-version.dll"
if bash "$check" "$tmp"; then
    echo "GTK was accepted without its exact AccessKit runtime" >&2
    exit 1
fi
cp "${runtimes[@]}" "$tmp/"
bash "$check" "$tmp"
