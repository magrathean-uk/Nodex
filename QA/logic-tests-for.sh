#!/bin/sh
# Prints the LogicChecks suites that read the given app files, as a filter for swift test:
#   swift test --package-path QA/LogicChecks --filter "$(QA/logic-tests-for.sh Nodex/App/AppViewModel+Alerts.swift)"
# The suites that read the whole tree are always in it. They compile nothing.
set -eu
[ $# -gt 0 ] || { echo "Usage: $0 FILE... (paths from the root of the repository)" >&2; exit 2; }
cd "$(dirname "$0")/LogicChecks/Tests/NodexLogicChecksTests"

found=""
for path in "$@"; do
  # A file that was split by subject is read under the name of its first file (splitFiles in SourceHarness.swift).
  first=$(awk -v path="$path" '
    /splitFiles:/ { on = 1 }
    on && /": \[/ { match($0, /"[^"]+"/); key = substr($0, RSTART + 1, RLENGTH - 2) }
    on {
      rest = $0
      while (match(rest, /"[^"]+"/)) {
        part = substr(rest, RSTART + 1, RLENGTH - 2); rest = substr(rest, RSTART + RLENGTH)
        if (part != key && (part == path || index(path, part "/") == 1)) print key
      }
    }
    on && /^    \]/ { exit }' SourceHarness.swift)
  for name in "$path" "$(dirname "$path")" $first; do
    found="$found $(grep -lF "\"$name\"" ./*Tests.swift || true)"
  done
done

# Some suites borrow the programs or the list of files of another one, and that in turn.
while :; do
  before=$(printf '%s\n' $found | sort -u)
  for file in $before; do
    suite=$(basename "$file" .swift)
    found="$found $(grep -lE "(^|[^A-Za-z])$suite\.(sourceFiles|modelSources|prelude|run|script|declarations|abstractions|fileStoreProgram)" ./*Tests.swift || true)"
  done
  [ "$before" = "$(printf '%s\n' $found | sort -u)" ] && break
done

{
  printf '%s\n' CodeShapeTests KeychainAccessibilityChecksTests RepositorySecurityChecksTests SourceRedactionChecksTests
  [ -z "$before" ] || grep -hoE '^(final class|struct) [A-Za-z]+Tests' $before | awk '{ print $NF }'
} | sort -u | paste -sd '|' -
