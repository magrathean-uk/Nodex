#!/usr/bin/env bash
# Builds a small git repo to copy to a build machine without a full checkout. Usage: fuzz/stage.sh <stage-dir>
# Copies only what the fuzz build needs from the worktree: fuzz/, the four packages whose sources it compiles, and the
# few app files it compiles unchanged (Nodex/Services/SSH/{Encryption,Parsers} and Nodex/Models/Models.swift).
set -euo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STAGE="${1:?usage: stage.sh <stage-dir>}"
mkdir -p "$STAGE"
# keep .git, replace everything else
find "$STAGE" -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
tar -C "$REPO" \
  --exclude .git --exclude .build --exclude .swiftpm --exclude hostman-results --exclude Tests --exclude Docs.docc \
  --exclude 'fuzz/Sources/NIOSSH' --exclude 'fuzz/Sources/SSHPlatformCrypto' --exclude 'fuzz/Sources/CBcrypt' --exclude 'fuzz/Sources/NodexCore' \
  --exclude 'fuzz/Sources/NodexSSH' --exclude 'fuzz/Sources/NodexParsersLib/Parsers.swift' \
  --exclude 'fuzz/Sources/NodexParsersLib/Models.swift' --exclude 'fuzz/crashes-smoke' \
  -cf - fuzz Packages/swift-nio-ssh Packages/SSHPlatformCrypto Packages/NodexCore \
  Nodex/Services/SSH/Encryption Nodex/Services/SSH/Parsers/Parsers.swift Nodex/Models/Models.swift \
  | tar -C "$STAGE" -xf -
cd "$STAGE"
[ -d .git ] || git init -q
git add -A
git -c user.name=fuzz-stage -c user.email=fuzz-stage@localhost -c core.hooksPath=/dev/null commit -q --allow-empty -m "stage $(date -u +%Y%m%dT%H%M%SZ)"
git log --oneline | head -1
