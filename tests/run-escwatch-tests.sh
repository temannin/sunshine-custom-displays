#!/bin/sh
# Compiles the inline C# of scripts/Watch-EscapeRecovery.ps1 as C# 5 (as Windows PowerShell 5.1's
# Add-Type does) together with tests/EscWatch.Tests.cs, and runs the tests. Uses Mono's mcs and mono
# when installed, otherwise the docker.io/library/mono image through podman or docker (set TMPDIR
# to a directory the container engine can mount).
set -eu
repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
awk "/Add-Type -TypeDefinition @'\$/ { on = 1; next } /^'@\$/ { on = 0 } on" \
    "$repo/scripts/Watch-EscapeRecovery.ps1" > "$work/EscWatch.cs"
[ -s "$work/EscWatch.cs" ] || { echo 'could not find the inline C# in Watch-EscapeRecovery.ps1' >&2; exit 1; }
cp "$repo/tests/EscWatch.Tests.cs" "$work/"
build='mcs -langversion:5 -noconfig -r:System.dll -warnaserror -out:tests.exe EscWatch.cs EscWatch.Tests.cs && mono tests.exe'
if command -v mcs >/dev/null 2>&1 && command -v mono >/dev/null 2>&1; then
    (cd "$work" && sh -c "$build")
else
    runner=$(command -v podman || command -v docker || true)
    [ -n "$runner" ] || { echo 'needs mcs and mono, podman or docker' >&2; exit 1; }
    "$runner" run --rm -v "$work:/w" -w /w docker.io/library/mono:latest sh -c "$build"
fi
