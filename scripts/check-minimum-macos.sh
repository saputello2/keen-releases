#!/usr/bin/env bash
# ============================================================================
# check-minimum-macos.sh [--require] <latest.json>
# ============================================================================
# Checks the `minimum_macos` field of every platform entry in an update
# manifest (B-1731). Keen from 0.39.0 reads it before it offers an update and
# says the update needs a newer macOS instead of installing one this Mac
# cannot open; an app on 0.38.0 or older ignores it.
#
# A present field must be a string of one to three dot-separated whole
# numbers with a major above zero ("15.0", "13.0", "15.10"). Without
# --require an absent field passes (a manifest from before B-1731 has none);
# with --require every platform entry must carry one. validate-manifest.yml
# runs it without --require; publish-release.sh runs it with --require on the
# manifest it is about to publish.
#
# Exit 0 when every entry passes, 1 when one does not, 2 on bad usage.
# Written to avoid bash 4 features, for the macOS system bash (3.2).
# ============================================================================

set -euo pipefail

REQUIRE=0
if [[ "${1:-}" == "--require" ]]; then
  REQUIRE=1
  shift
fi
if [[ $# -ne 1 ]]; then
  echo "Usage: check-minimum-macos.sh [--require] <latest.json>" >&2
  exit 2
fi
MANIFEST="$1"

# 0 when $1 is a macOS version as described above.
is_macos_version() {
  [[ "$1" =~ ^([0-9]+)(\.[0-9]+)?(\.[0-9]+)?$ ]] || return 1
  (( 10#${BASH_REMATCH[1]} > 0 ))
}

STATUS=0
PLATFORMS="$(jq -r '.platforms | keys[]' "$MANIFEST")"
for platform in $PLATFORMS; do
  # "absent" when the key is missing, else the value's JSON type.
  kind="$(jq -r --arg p "$platform" \
    '.platforms[$p] | if has("minimum_macos") then (.minimum_macos | type) else "absent" end' \
    "$MANIFEST")"
  if [[ "$kind" == "absent" ]]; then
    if [[ $REQUIRE -eq 1 ]]; then
      echo "✗ Platform '$platform' has no minimum_macos" >&2
      STATUS=1
    else
      echo "- Platform '$platform' states no minimum_macos (allowed: a manifest from before B-1731)"
    fi
    continue
  fi
  if [[ "$kind" != "string" ]]; then
    echo "✗ Platform '$platform' minimum_macos is a $kind, not a string" >&2
    STATUS=1
    continue
  fi
  # The dot keeps a line break at the value's end, which $( ) would drop; Keen refuses such a value.
  value="$(jq -r --arg p "$platform" '.platforms[$p].minimum_macos + "."' "$MANIFEST")"
  value="${value%.}"
  if is_macos_version "$value"; then
    echo "✓ Platform '$platform' needs macOS $value"
  else
    echo "✗ Platform '$platform' minimum_macos '$value' is not a macOS version" >&2
    STATUS=1
  fi
done

exit $STATUS
