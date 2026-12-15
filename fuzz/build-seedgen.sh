#!/usr/bin/env bash
# Builds and runs the seedgen tool (no sanitizer) on the box; it writes the ssh-agent session-bind seeds (real
# signatures over a session id) to $FZ/seedgen-out/ssh-agent. Copy them into fuzz/seeds/ssh-agent with
#   hostman-run fuzz-nodex --src <stage> --get fuzz/seedgen-out -- bash -c 'cd fuzz && bash build-seedgen.sh'
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FZ="${FZ:-/work/fuzz-nodex}"
export PATH="${FUZZ_SWIFT_ROOT:-/work/fuzz-swift-toolchain}/current/usr/bin:$PATH"
mkdir -p "$FZ/build-seedgen" "$FZ/cache" "$FZ/tmp"
export TMPDIR="${TMPDIR:-$FZ/tmp}"
bash "$HERE/make-links.sh"
cd "$HERE"
swift build -c release --product seedgen --scratch-path "$FZ/build-seedgen" --cache-path "${FUZZ_SWIFTPM_CACHE:-$FZ/cache}"
rm -rf "$HERE/seedgen-out"
"$FZ/build-seedgen/release/seedgen" "$HERE/seedgen-out"
