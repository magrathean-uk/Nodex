#!/bin/sh
# Local fast checks for Nodex. Hosted CI is off (G, 27 Nov 2026: "nodex: no more ci.").
# Usage: QA/fast-checks.sh [--guards-only]
# On the maintainer's Mac the swift shim routes builds through the hostload gate.
set -eu
cd "$(dirname "$0")/.."

echo "Removed commerce references guard"
for scheme in "Nodex Dev" "Nodex"; do
  if grep -Eq "StoreKitConfigurationFileReference|Products\.storekit" \
    "Nodex.xcodeproj/xcshareddata/xcschemes/$scheme.xcscheme"; then
    echo "Retired StoreKit configuration remains in $scheme" >&2
    exit 1
  fi
done

echo "Generated state and secret guard"
tracked=$(git -c core.quotePath=false ls-files) || { echo "git ls-files failed" >&2; exit 1; }
[ -n "$tracked" ] || { echo "git ls-files listed no tracked files" >&2; exit 1; }
if printf '%s\n' "$tracked" | grep -iE '(^|/)(DerivedData|\.build|xcuserdata)/|(^|/)\.env(\..*)?$|\.(mobileprovision|p12|p8|pem|key|log|xcuserstate)$'; then
  echo "Tracked generated or secret files found" >&2
  exit 1
fi

[ "${1:-}" = "--guards-only" ] && exit 0

swift test -j 4 --package-path Packages/NodexCore
swift test -j 4 --package-path QA/LogicChecks
swift test -j 4 --package-path QA/SSHRuntimeChecks
