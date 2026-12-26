#!/bin/sh
# Local fast checks for Nodex. GitHub runs only the code scanning (docs/DECISIONS.md, D24).
# Usage: QA/fast-checks.sh [--guards-only]
set -eu
cd "$(dirname "$0")/.."

echo "Removed commerce references guard"
for scheme in "Nodex Dev" "Nodex"; do
  scheme_file="Nodex.xcodeproj/xcshareddata/xcschemes/$scheme.xcscheme"
  # grep on a missing file reads as "nothing found" below.
  [ -r "$scheme_file" ] || { echo "Scheme file not found: $scheme_file" >&2; exit 1; }
  if grep -Eq "StoreKitConfigurationFileReference|Products\.storekit" "$scheme_file"; then
    echo "Retired StoreKit configuration remains in $scheme" >&2
    exit 1
  fi
done

echo "Generated state and secret guard"
tracked=$(git -c core.quotePath=false ls-files) || { echo "git ls-files failed" >&2; exit 1; }
[ -n "$tracked" ] || { echo "git ls-files listed no tracked files" >&2; exit 1; }
if printf '%s\n' "$tracked" | grep -iE '(^|/)(DerivedData|\.build|xcuserdata)/|(^|/)\.env(\..*)?$|(^|/)id_(rsa|dsa|ecdsa|ed25519)[^/]*$|\.(mobileprovision|p12|p8|pem|key|log|xcuserstate)$'; then
  echo "Tracked generated or secret files found" >&2
  exit 1
fi
# Private key text in any tracked file. The files listed hold markers, invented bodies or throwaway parser seeds;
# RepositorySecurityChecksTests has the same list. git grep returns 1 when nothing matches and more on an error.
key_files=$(git -c core.quotePath=false grep -lIE -e '-----BEGIN [A-Z0-9 ]*PRIVATE KEY') || [ $? -eq 1 ] ||
  { echo "git grep failed" >&2; exit 1; }
[ -n "$key_files" ] || { echo "git grep missed the known key markers" >&2; exit 1; }
if printf '%s\n' "$key_files" | grep -vxE \
  -e '\.gitleaks\.toml' -e 'Nodex/Services/SSH/Encryption/OpenSSHKeyParser\.swift' \
  -e 'QA/LogicChecks/Tests/NodexLogicChecksTests/(RedactionPropertyTests|SourceRedactionChecksTests)\.swift' \
  -e 'QA/SSHRuntimeChecks/Tests/SSHRuntimeChecksTests/OpenSSHKeyHeaderBoundsTests\.swift' \
  -e 'fuzz/(seeds|crashes-smoke|dicts)/.*|fuzz/Sources/openssh-key/Harness\.swift'; then
  echo "Private key text found in a tracked file" >&2
  exit 1
fi

[ "${1:-}" = "--guards-only" ] && exit 0

swift test -j 4 --package-path Packages/NodexCore
swift test -j 4 --package-path QA/LogicChecks
swift test -j 4 --package-path QA/SSHRuntimeChecks
swift test -j 4 --package-path Packages/SSHHybridKEX
swift test -j 4 --package-path Packages/SSHPlatformCrypto
swift test -j 4 --package-path Packages/swift-nio-ssh
swift test -j 4 --package-path Packages/magrathean-stats
swift test -j 4 --package-path Packages/magrathean-telemetry
