#!/usr/bin/env bash
# ============================================================================
# publish-release.sh
# ============================================================================
# Multi-step release pipeline for Keen. Each step is a separate invocation:
#
#   Step A — Create GitHub Release (desktop client artifacts only)
#     publish-release.sh <version> [release-notes] \
#       [--arm64-bundle <dir>] [--x64-bundle <dir>]
#
#   Step B — Publish client update manifest (latest.json)
#     publish-release.sh --publish-manifest <version>
#
# Managed hosting (Fly Machines) is a SEPARATE pipeline — NOT this script.
# After keen-backend tag vX.Y.Z, CI publishes to GHCR; then follow
# keen/.cursor/skills/managed-backend-release/SKILL.md:
#   sign-and-publish-manifest → KEEN_IMAGE_TAG bump → flyctl machine update
# Machines pull ghcr.io/saputello2/keen-backend:<tag> directly.
#
#   --push-fly-registry  RETIRED (legacy GHCR→registry.fly.io docker mirror).
#   Do not use for managed hosting. Set KEEN_ALLOW_LEGACY_FLY_REGISTRY_PUSH=1
#   only if you still have a deployment that reads registry.fly.io/keen-backend-images.
#
# Expects the renamed updater artifacts produced by
# keen-frontend/scripts/rename-updater-artifacts.sh:
#   Keen_${VERSION}_aarch64.app.tar.gz  (+ .sig)
#   Keen_${VERSION}_x64.app.tar.gz       (+ .sig)
# plus DMGs (already version + arch named by Tauri):
#   Keen_${VERSION}_aarch64.dmg
#   Keen_${VERSION}_x64.dmg
#
# Defaults (matching dual-architecture-builds.md):
#   arm64 bundle dir: keen-frontend/src-tauri/target/release/bundle
#   x64   bundle dir: keen-frontend/src-tauri/target/x86_64-apple-darwin/release/bundle
# ============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
GH_REPO="saputello2/keen-releases"

print_managed_hosting_steps() {
  local version="$1"
  cat <<EOF

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
 REQUIRED — keen-provisioning (managed hosting) — release is NOT done without this
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

Desktop latest.json (above) and the provisioning image allow-list are DIFFERENT
manifests. Signing the allow-list alone does NOT advance client-triggered rolls.

  1. keen-backend tag v${version} → wait for "Publish Docker Images" CI (GHCR)
  2. cd ~/Developer/keen/keen-provisioning
       npm run sign-and-publish-manifest -- ${version} --bump-and-deploy
     (or sign alone, then: npm run bump-provisioning-tag -- ${version})
  3. Add keen-provisioning CHANGELOG [Unreleased] entry for the KEEN_IMAGE_TAG bump
  4. Optional: flyctl machine update <id> --image ghcr.io/saputello2/keen-backend:${version} -a <app> --yes

  Full runbook: keen/.cursor/skills/tauri-release/SKILL.md (Steps 6–7)
                keen/.cursor/skills/managed-backend-release/SKILL.md
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
EOF
}

# ── Release-notes placeholder guard ──
#
# The `notes` field in latest.json is rendered verbatim to every updating client
# in the in-app updater dialog. The CI publish-draft job (keen-frontend
# .github/workflows/release.yml) seeds each draft GitHub Release with a
# placeholder body; if that text — or an empty body, or the trivial
# "Release vX.Y.Z" default — flows through --publish-manifest unedited, users see
# a placeholder instead of a changelog (the 0.21.0 / 0.22.1 leak, where the
# operator instructions themselves shipped as the release note). Returns 0
# (match) when the notes are a placeholder that must NOT be shipped to users.
notes_are_placeholder() {
  local notes="$1"
  local version="$2"
  local trimmed
  trimmed="$(printf '%s' "$notes" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"

  [[ -z "$trimmed" ]] && return 0
  [[ "$trimmed" == "Release v${version}" ]] && return 0

  case "$notes" in
    *"keen:release-notes-placeholder"*) return 0 ;;                        # current CI marker
    *"Draft release built by keen-frontend release workflow"*) return 0 ;; # legacy CI text
    *"Operator: review artifacts"*) return 0 ;;                            # legacy CI text
  esac

  return 1
}

# ── Minimum macOS of a build (B-1731) ──
#
# Prints the minimum macOS a build states (LSMinimumSystemVersion) from the app
# inside its updater tarball (Keen_<version>_<arch>.app.tar.gz), read from that
# app's own Info.plist, so latest.json carries what the build states and nobody
# types it. Keen from 0.39.0 compares it with the Mac's version before it offers
# the update; tauri-plugin-updater alone would install a build macOS then
# refuses to open.
#
# Fails (with the reason on stderr) when the tarball holds no app Info.plist,
# more than one, no LSMinimumSystemVersion, or a value that is not a macOS
# version; the caller then refuses to publish. Only `<name>.app/Contents/Info.plist`
# at the archive's top (optionally under `./`) counts: a helper app nested in
# the bundle has its own Info.plist, which is not the app's floor.
min_macos_of_tarball() {
  local tarball="$1" entries count entry plist_file value
  if [[ ! -f "$tarball" ]]; then
    echo "ERROR: $(basename "$tarball") was not downloaded from the release." >&2
    return 1
  fi
  if ! entries="$(tar -tzf "$tarball")"; then
    echo "ERROR: $(basename "$tarball") could not be listed by tar." >&2
    return 1
  fi
  entries="$(printf '%s\n' "$entries" | grep -E '^(\./)?[^/]+\.app/Contents/Info\.plist$' || true)"
  count="$(printf '%s' "$entries" | grep -c . || true)"
  if [[ "$count" -eq 0 ]]; then
    echo "ERROR: $(basename "$tarball") holds no Info.plist at <name>.app/Contents/Info.plist." >&2
    return 1
  fi
  if [[ "$count" -gt 1 ]]; then
    echo "ERROR: $(basename "$tarball") holds more than one app's Info.plist:" >&2
    printf '  %s\n' $entries >&2
    return 1
  fi
  entry="$entries"
  plist_file="$(mktemp "${TMPDIR:-/tmp}/keen-info-plist.XXXXXX")"
  if ! tar -xzOf "$tarball" "$entry" > "$plist_file"; then
    rm -f "$plist_file"
    echo "ERROR: could not extract $entry from $(basename "$tarball")." >&2
    return 1
  fi
  # Tauri writes an XML plist. A binary one is converted where plutil exists
  # (every Mac); elsewhere it cannot be read and the publish stops.
  if command -v plutil >/dev/null 2>&1; then
    if ! plutil -convert xml1 "$plist_file" >/dev/null 2>&1; then
      rm -f "$plist_file"
      echo "ERROR: $entry in $(basename "$tarball") is not a property list." >&2
      return 1
    fi
  fi
  # The string after the one <key>LSMinimumSystemVersion</key>, the file read
  # as one line so the key and its value may sit on different lines.
  value="$(tr '\n\r\t' '   ' < "$plist_file" | awk '
    {
      n = split($0, parts, "<key>LSMinimumSystemVersion</key>")
      if (n != 2) { print "\001missing"; exit }
      rest = parts[2]
      sub(/^ */, "", rest)
      if (rest !~ /^<string>[^<]*<\/string>/) { print "\001missing"; exit }
      sub(/^<string>/, "", rest)
      sub(/<\/string>.*$/, "", rest)
      print rest
    }')"
  rm -f "$plist_file"
  if [[ "$value" == $'\001missing' ]]; then
    echo "ERROR: $entry in $(basename "$tarball") has no LSMinimumSystemVersion string (or more than one)." >&2
    return 1
  fi
  if ! [[ "$value" =~ ^([0-9]+)(\.[0-9]+)?(\.[0-9]+)?$ ]] || (( 10#${BASH_REMATCH[1]} == 0 )); then
    echo "ERROR: LSMinimumSystemVersion '$value' in $(basename "$tarball") is not a macOS version." >&2
    return 1
  fi
  printf '%s' "$value"
}

usage() {
  cat >&2 <<'USAGE'
Usage:
  Step A — Create GitHub Release (desktop):
    publish-release.sh <version> [release-notes] \
      [--arm64-bundle <dir>] [--x64-bundle <dir>]

  Step B — Publish client manifest (latest.json):
    publish-release.sh --publish-manifest <version>

  Managed hosting: see managed-backend-release skill (NOT --push-fly-registry).

  Legacy (retired): --push-fly-registry requires KEEN_ALLOW_LEGACY_FLY_REGISTRY_PUSH=1
USAGE
  exit 1
}

if [[ $# -lt 1 ]]; then
  usage
fi

# ── Route to the correct step ──
case "$1" in
  --push-fly-registry)
    # ── RETIRED: legacy docker mirror to registry.fly.io (not managed hosting) ──
    shift
    if [[ $# -lt 1 ]]; then
      echo "Usage: publish-release.sh --push-fly-registry <version>" >&2
      exit 1
    fi
    VERSION="$1"

    echo "ERROR: --push-fly-registry is retired for managed hosting." >&2
    echo "  Managed Fly machines pull ghcr.io/saputello2/keen-backend:${VERSION} directly." >&2
    print_managed_hosting_steps "$VERSION" >&2
    echo "" >&2
    if [[ "${KEEN_ALLOW_LEGACY_FLY_REGISTRY_PUSH:-}" != "1" ]]; then
      echo "To run the legacy registry.fly.io docker mirror anyway:" >&2
      echo "  KEEN_ALLOW_LEGACY_FLY_REGISTRY_PUSH=1 $0 --push-fly-registry ${VERSION}" >&2
      exit 1
    fi

    echo "=== LEGACY: Push keen-backend ${VERSION} to Fly registry (docker mirror) ==="
    echo ""

    if [[ ! -x "$SCRIPT_DIR/push-fly-registry.sh" ]]; then
      echo "ERROR: push-fly-registry.sh not found at $SCRIPT_DIR/push-fly-registry.sh" >&2
      exit 1
    fi

    "$SCRIPT_DIR/push-fly-registry.sh" "$VERSION"
    exit $?
    ;;

  --publish-manifest)
    # ── Step C: Publish latest.json ──
    shift
    if [[ $# -lt 1 ]]; then
      echo "Usage: publish-release.sh --publish-manifest <version> [--notes-file <path> | --notes <string>]" >&2
      exit 1
    fi
    VERSION="$1"
    shift

    # Optional user-facing-notes overrides. Full precedence (resolved below):
    # --notes > --notes-file > .release-notes-<version>.md > GitHub Release body.
    # Whichever wins is still validated by the placeholder guard before it can
    # reach latest.json.
    NOTES_OVERRIDE=""
    NOTES_FILE=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --notes)      NOTES_OVERRIDE="${2:?--notes requires a string}"; shift 2 ;;
        --notes-file) NOTES_FILE="${2:?--notes-file requires a path}"; shift 2 ;;
        *) echo "ERROR: Unknown flag for --publish-manifest: $1" >&2; exit 1 ;;
      esac
    done

    echo "=== Step C: Publish client manifest for ${VERSION} ==="
    echo ""

    # Verify the GitHub Release exists
    if ! gh release view "v${VERSION}" --repo "$GH_REPO" > /dev/null 2>&1; then
      echo "ERROR: GitHub Release v${VERSION} not found in ${GH_REPO}." >&2
      echo "Run Step A first: publish-release.sh ${VERSION}" >&2
      exit 1
    fi

    # Download .sig files from the release to read signatures
    TMPDIR_SIGS=$(mktemp -d)
    trap 'rm -rf "$TMPDIR_SIGS"' EXIT

    echo "Downloading signatures from GitHub Release v${VERSION}..."
    gh release download "v${VERSION}" \
      --repo "$GH_REPO" \
      --pattern "*.sig" \
      --dir "$TMPDIR_SIGS"

    ARM64_SIG_FILE="${TMPDIR_SIGS}/Keen_${VERSION}_aarch64.app.tar.gz.sig"
    X64_SIG_FILE="${TMPDIR_SIGS}/Keen_${VERSION}_x64.app.tar.gz.sig"

    if [[ ! -f "$ARM64_SIG_FILE" ]] || [[ ! -f "$X64_SIG_FILE" ]]; then
      echo "ERROR: Could not find both .sig files in the release." >&2
      echo "  Expected: Keen_${VERSION}_aarch64.app.tar.gz.sig" >&2
      echo "  Expected: Keen_${VERSION}_x64.app.tar.gz.sig" >&2
      ls -la "$TMPDIR_SIGS" >&2
      exit 1
    fi

    ARM64_SIGNATURE=$(cat "$ARM64_SIG_FILE")
    X64_SIGNATURE=$(cat "$X64_SIG_FILE")

    # The minimum macOS of each chip's build, read from the Info.plist inside
    # the very tarball the updater will install (B-1731). Never typed: a build
    # whose floor cannot be read stops the publish.
    echo "Downloading the updater tarballs to read each build's minimum macOS..."
    ARM64_TARBALL="${TMPDIR_SIGS}/Keen_${VERSION}_aarch64.app.tar.gz"
    X64_TARBALL="${TMPDIR_SIGS}/Keen_${VERSION}_x64.app.tar.gz"
    for tarball in "$ARM64_TARBALL" "$X64_TARBALL"; do
      if ! gh release download "v${VERSION}" \
        --repo "$GH_REPO" \
        --pattern "$(basename "$tarball")" \
        --dir "$TMPDIR_SIGS"; then
        echo "ERROR: Could not download $(basename "$tarball") from the release." >&2
        exit 1
      fi
    done
    if ! ARM64_MIN_MACOS="$(min_macos_of_tarball "$ARM64_TARBALL")"; then
      echo "ERROR: Refusing to publish: the arm64 build's minimum macOS could not be read." >&2
      exit 1
    fi
    if ! X64_MIN_MACOS="$(min_macos_of_tarball "$X64_TARBALL")"; then
      echo "ERROR: Refusing to publish: the x86_64 build's minimum macOS could not be read." >&2
      exit 1
    fi

    RELEASE_BASE="https://github.com/${GH_REPO}/releases/download/v${VERSION}"
    ARM64_URL="${RELEASE_BASE}/Keen_${VERSION}_aarch64.app.tar.gz"
    X64_URL="${RELEASE_BASE}/Keen_${VERSION}_x64.app.tar.gz"

    # Resolve the user-facing notes that will land in latest.json's "notes"
    # field — the exact text every updating client renders in the in-app updater
    # dialog. Precedence: --notes > --notes-file > the GitHub Release body.
    if [[ -n "$NOTES_OVERRIDE" ]]; then
      NOTES="$NOTES_OVERRIDE"
    elif [[ -n "$NOTES_FILE" ]]; then
      if [[ ! -f "$NOTES_FILE" ]]; then
        echo "ERROR: --notes-file not found: $NOTES_FILE" >&2
        exit 1
      fi
      NOTES="$(cat "$NOTES_FILE")"
    elif [[ -f "${REPO_DIR}/.release-notes-${VERSION}.md" ]]; then
      # Authored-notes convention: the operator drops user-facing notes in
      # keen-releases/.release-notes-<version>.md; consuming it automatically is
      # what makes real notes flow into latest.json with zero extra steps.
      NOTES="$(cat "${REPO_DIR}/.release-notes-${VERSION}.md")"
      echo "Using authored notes from .release-notes-${VERSION}.md"
    else
      NOTES=$(gh release view "v${VERSION}" --repo "$GH_REPO" --json body -q .body 2>/dev/null || true)
    fi

    # Hard stop: never let the CI operator placeholder, an empty body, or the
    # trivial "Release vX.Y.Z" default ship to users as the release note.
    if notes_are_placeholder "$NOTES" "$VERSION"; then
      echo "ERROR: Refusing to publish placeholder / empty release notes into latest.json." >&2
      echo "  Clients render 'notes' verbatim in the in-app updater dialog, so it must be a" >&2
      echo "  real, user-facing changelog — not the CI operator placeholder, an empty body," >&2
      echo "  or the trivial 'Release v${VERSION}' default." >&2
      echo "" >&2
      echo "  Fix it either way:" >&2
      echo "    a. Edit the GitHub Release body with real notes, then re-run:" >&2
      echo "         https://github.com/${GH_REPO}/releases/edit/v${VERSION}" >&2
      echo "         ./publish-release.sh --publish-manifest ${VERSION}" >&2
      echo "    b. Author the notes in a file (or inline) and pass them directly:" >&2
      echo "         ./publish-release.sh --publish-manifest ${VERSION} --notes-file <path>" >&2
      echo "         ./publish-release.sh --publish-manifest ${VERSION} --notes \"<string>\"" >&2
      exit 1
    fi

    PUB_DATE=$(date -u +"%Y-%m-%dT%H:%M:%S.000Z")

    echo ""
    echo "About to update latest.json and push to main:"
    echo "  Version:  ${VERSION}"
    echo "  arm64 URL: ${ARM64_URL}"
    echo "  x64 URL:   ${X64_URL}"
    echo "  arm64 needs macOS ${ARM64_MIN_MACOS} (LSMinimumSystemVersion in its Info.plist)"
    echo "  x86_64 needs macOS ${X64_MIN_MACOS} (LSMinimumSystemVersion in its Info.plist)"
    echo ""
    read -r -p "Proceed? (y/N) " CONFIRM
    if [[ "$CONFIRM" != "y" && "$CONFIRM" != "Y" ]]; then
      echo "Aborted."
      exit 1
    fi

    # Build latest.json via jq so the notes (which contain newlines, quotes,
    # backticks, and Unicode) are correctly JSON-escaped. Direct heredoc
    # interpolation produces invalid JSON as soon as $NOTES contains any
    # character that needs escaping, which silently breaks every client's
    # update check.
    if ! command -v jq >/dev/null 2>&1; then
      echo "ERROR: jq is required to build latest.json. Install it (brew install jq)." >&2
      exit 1
    fi
    jq -n \
      --arg version "$VERSION" \
      --arg notes "$NOTES" \
      --arg pub_date "$PUB_DATE" \
      --arg arm64_sig "$ARM64_SIGNATURE" \
      --arg arm64_url "$ARM64_URL" \
      --arg x64_sig "$X64_SIGNATURE" \
      --arg x64_url "$X64_URL" \
      --arg arm64_min "$ARM64_MIN_MACOS" \
      --arg x64_min "$X64_MIN_MACOS" \
      '{
        version: $version,
        notes: $notes,
        pub_date: $pub_date,
        platforms: {
          "darwin-aarch64": { signature: $arm64_sig, url: $arm64_url, minimum_macos: $arm64_min },
          "darwin-x86_64":  { signature: $x64_sig,   url: $x64_url,   minimum_macos: $x64_min }
        }
      }' > "${TMPDIR_SIGS}/latest.json"

    # Sanity-check that the generated file actually parses, and that each
    # platform states a readable minimum macOS, before it replaces latest.json.
    if ! jq empty "${TMPDIR_SIGS}/latest.json" >/dev/null 2>&1; then
      echo "ERROR: Generated latest.json is not valid JSON." >&2
      exit 1
    fi
    if ! bash "$SCRIPT_DIR/check-minimum-macos.sh" --require "${TMPDIR_SIGS}/latest.json"; then
      echo "ERROR: Generated latest.json does not state a minimum macOS for every platform." >&2
      exit 1
    fi
    cp "${TMPDIR_SIGS}/latest.json" "${REPO_DIR}/latest.json"

    cd "$REPO_DIR"
    git add latest.json
    git commit -m "release: v${VERSION}"
    git push origin main

    echo ""
    echo "=== Manifest published ==="
    echo "  Manifest: https://raw.githubusercontent.com/${GH_REPO}/main/latest.json"
    echo "  Clients will now see v${VERSION} as an available update."
    print_managed_hosting_steps "${VERSION}"
    exit 0
    ;;

  --help|-h)
    usage
    ;;

  --*)
    echo "ERROR: Unknown flag: $1" >&2
    usage
    ;;
esac

# ── Step A: Create GitHub Release ──
VERSION="$1"
shift

# Notes precedence: explicit positional arg > .release-notes-<version>.md
# (the authored-notes convention) > trivial default. The trivial default is
# rejected downstream by --publish-manifest's placeholder guard, so a release
# created without real notes can't silently ship a bare "Release vX.Y.Z".
NOTES=""
if [[ $# -gt 0 && "$1" != --* ]]; then
  NOTES="$1"
  shift
fi
if [[ -z "$NOTES" && -f "${REPO_DIR}/.release-notes-${VERSION}.md" ]]; then
  NOTES="$(cat "${REPO_DIR}/.release-notes-${VERSION}.md")"
  echo "Using authored notes from .release-notes-${VERSION}.md"
fi
if [[ -z "$NOTES" ]]; then
  NOTES="Release v${VERSION}"
fi

FRONTEND_DIR="$HOME/Developer/keen/keen-frontend"

# arm64 bundle candidates: default build writes to target/release/bundle;
# `--target aarch64-apple-darwin` writes to the triple-qualified path.
# Pick whichever actually contains the version+arch-named updater tarball.
ARM64_CANDIDATES=(
  "$FRONTEND_DIR/src-tauri/target/release/bundle"
  "$FRONTEND_DIR/src-tauri/target/aarch64-apple-darwin/release/bundle"
)
ARM64_BUNDLE=""
X64_BUNDLE="$FRONTEND_DIR/src-tauri/target/x86_64-apple-darwin/release/bundle"

# Optional explicit overrides (handled before auto-detect).
ARM64_OVERRIDE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --arm64-bundle)
      ARM64_OVERRIDE="${2:?--arm64-bundle requires a path}"
      shift 2
      ;;
    --x64-bundle)
      X64_BUNDLE="${2:?--x64-bundle requires a path}"
      shift 2
      ;;
    *)
      echo "ERROR: Unknown flag: $1" >&2
      usage
      ;;
  esac
done

if [[ -n "$ARM64_OVERRIDE" ]]; then
  ARM64_BUNDLE="$ARM64_OVERRIDE"
else
  for p in "${ARM64_CANDIDATES[@]}"; do
    if [[ -f "$p/macos/Keen_${VERSION}_aarch64.app.tar.gz" ]]; then
      ARM64_BUNDLE="$p"
      break
    fi
  done
  # Fall back to the default path so the missing-artifact error downstream
  # has a sensible path to report.
  [[ -z "$ARM64_BUNDLE" ]] && ARM64_BUNDLE="${ARM64_CANDIDATES[0]}"
fi

echo "=== Step A: Create GitHub Release v${VERSION} ==="
echo ""

ARM64_TAR="${ARM64_BUNDLE}/macos/Keen_${VERSION}_aarch64.app.tar.gz"
ARM64_SIG="${ARM64_BUNDLE}/macos/Keen_${VERSION}_aarch64.app.tar.gz.sig"
ARM64_DMG="${ARM64_BUNDLE}/dmg/Keen_${VERSION}_aarch64.dmg"

X64_TAR="${X64_BUNDLE}/macos/Keen_${VERSION}_x64.app.tar.gz"
X64_SIG="${X64_BUNDLE}/macos/Keen_${VERSION}_x64.app.tar.gz.sig"
X64_DMG="${X64_BUNDLE}/dmg/Keen_${VERSION}_x64.dmg"

MISSING=()
for f in "$ARM64_TAR" "$ARM64_SIG" "$ARM64_DMG" "$X64_TAR" "$X64_SIG" "$X64_DMG"; do
  if [[ ! -f "$f" ]]; then
    MISSING+=("$f")
  fi
done

if [[ ${#MISSING[@]} -gt 0 ]]; then
  echo "ERROR: Missing artifact(s):" >&2
  for f in "${MISSING[@]}"; do
    echo "  - $f" >&2
  done
  echo "" >&2
  echo "Expected workflow:" >&2
  echo "  1. Build arm64:  cd keen-frontend && npm run tauri build" >&2
  echo "  2. Rename arm64: ./scripts/rename-updater-artifacts.sh aarch64 ${VERSION}" >&2
  echo "  3. Build x64:    TARGET_ARCH=x86_64 npm run tauri build -- \\" >&2
  echo "                     --target x86_64-apple-darwin \\" >&2
  echo "                     --config src-tauri/tauri.conf.x86_64-patch.json" >&2
  echo "  4. Rename x64:   ./scripts/rename-updater-artifacts.sh x86_64 ${VERSION}" >&2
  exit 1
fi

echo "Creating GitHub Release v${VERSION} with arm64 + x86_64 artifacts..."
gh release create "v${VERSION}" \
  "$ARM64_TAR" \
  "$ARM64_SIG" \
  "$ARM64_DMG" \
  "$X64_TAR" \
  "$X64_SIG" \
  "$X64_DMG" \
  --repo "$GH_REPO" \
  --title "v${VERSION}" \
  --notes "$NOTES"

echo ""
echo "=== GitHub Release created ==="
echo "  Release: https://github.com/${GH_REPO}/releases/tag/v${VERSION}"
echo ""
echo "Next steps (desktop):"
echo "  1. Verify the release artifacts look correct"
echo "  2. Publish the client manifest:"
echo "       ./publish-release.sh --publish-manifest ${VERSION}"
print_managed_hosting_steps "${VERSION}"
