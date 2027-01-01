#!/usr/bin/env bash
# ============================================================================
# publish-release.test.sh — tests for the minimum-macOS field (B-1731)
# ============================================================================
# Runs `publish-release.sh --publish-manifest` against stubs only: a copy of the
# script in a temporary repo, a `gh` stub that serves fixture release assets
# from a folder, and a `git` stub that only records its arguments. Nothing is
# downloaded, committed or pushed. `tar` and `jq` are the real tools.
#
# Also runs `check-minimum-macos.sh`, the check validate-manifest.yml runs.
#
# Usage: bash scripts/publish-release.test.sh   (exit 0 when every case passes)
# ============================================================================

set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/publish-release-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0
VERSION="0.40.0"

pass() { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; [[ -n "${2:-}" ]] && printf '     %s\n' "$2"; }

# An Info.plist as Tauri writes it, with the given LSMinimumSystemVersion line
# (empty: no such key).
plist_with() {
  local key_lines="$1"
  printf '%s\n' \
    '<?xml version="1.0" encoding="UTF-8"?>' \
    '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
    '<plist version="1.0">' \
    '<dict>' \
    '  <key>CFBundleIdentifier</key>' \
    '  <string>app.thekeen.macos</string>' \
    "$key_lines" \
    '  <key>CFBundleShortVersionString</key>' \
    '  <string>0.40.0</string>' \
    '</dict>' \
    '</plist>'
}

min_key() {
  printf '  <key>LSMinimumSystemVersion</key>\n  <string>%s</string>' "$1"
}

# make_tarball <assets dir> <arch name in file> <plist text or "-" for none>
make_tarball() {
  local assets="$1" arch="$2" plist="$3" build
  build="$(mktemp -d "$WORK/build.XXXXXX")"
  mkdir -p "$build/Keen.app/Contents/MacOS"
  printf 'binary' > "$build/Keen.app/Contents/MacOS/keen"
  if [[ "$plist" != "-" ]]; then
    printf '%s\n' "$plist" > "$build/Keen.app/Contents/Info.plist"
  fi
  tar -czf "$assets/Keen_${VERSION}_${arch}.app.tar.gz" -C "$build" Keen.app
  printf 'sig-%s' "$arch" > "$assets/Keen_${VERSION}_${arch}.app.tar.gz.sig"
}

# A temporary repo with the script, stubs on PATH and an assets folder.
# Prints the repo path.
new_repo() {
  local repo
  repo="$(mktemp -d "$WORK/repo.XXXXXX")"
  mkdir -p "$repo/scripts" "$repo/assets" "$repo/bin"
  cp "$HERE/publish-release.sh" "$HERE/check-minimum-macos.sh" "$repo/scripts/"
  printf '%s\n' \
    '#!/usr/bin/env bash' \
    '# gh stub: `release view` succeeds, `release download --pattern P --dir D` copies matching assets.' \
    'assets="$(cd "$(dirname "$0")/../assets" && pwd)"' \
    'if [[ "$1 $2" == "release view" ]]; then' \
    '  for a in "$@"; do [[ "$a" == "--json" ]] && { printf "Real notes for testers\n"; exit 0; }; done' \
    '  exit 0' \
    'fi' \
    'if [[ "$1 $2" == "release download" ]]; then' \
    '  pattern=""; dir=""' \
    '  while [[ $# -gt 0 ]]; do case "$1" in --pattern) pattern="$2"; shift 2;; --dir) dir="$2"; shift 2;; *) shift;; esac; done' \
    '  found=0' \
    '  for f in "$assets"/*; do n="$(basename "$f")"; [[ "$n" == $pattern ]] && { cp "$f" "$dir/"; found=1; }; done' \
    '  [[ $found -eq 1 ]] || { echo "no assets match the pattern $pattern" >&2; exit 1; }' \
    '  exit 0' \
    'fi' \
    'echo "gh stub: unexpected $*" >&2; exit 1' > "$repo/bin/gh"
  printf '%s\n' \
    '#!/usr/bin/env bash' \
    'printf "%s\n" "$*" >> "$(dirname "$0")/../git-calls.log"' > "$repo/bin/git"
  chmod +x "$repo/bin/gh" "$repo/bin/git"
  printf '%s' "$repo"
}

# run_publish <repo> <answer>: runs the publish step with the stubs first on
# PATH. The answer is the operator's reply to "Proceed?"; stdin is closed when
# it is empty, so a case that wrongly reaches the prompt aborts instead of
# waiting. Output goes to <repo>/out.log; returns the script's exit code.
run_publish() {
  local repo="$1" answer="$2"
  if [[ -n "$answer" ]]; then
    printf '%s\n' "$answer" | PATH="$repo/bin:$PATH" bash "$repo/scripts/publish-release.sh" \
      --publish-manifest "$VERSION" > "$repo/out.log" 2>&1
  else
    PATH="$repo/bin:$PATH" bash "$repo/scripts/publish-release.sh" \
      --publish-manifest "$VERSION" > "$repo/out.log" 2>&1 < /dev/null
  fi
}

# expect_refused <name> <repo> <text the error must contain>
expect_refused() {
  local name="$1" repo="$2" text="$3" code
  run_publish "$repo" "y"
  code=$?
  if [[ $code -eq 0 ]]; then
    fail "$name" "exit 0, expected a refusal"
  elif [[ -f "$repo/latest.json" ]]; then
    fail "$name" "latest.json was written"
  elif [[ -f "$repo/git-calls.log" ]]; then
    fail "$name" "git ran: $(cat "$repo/git-calls.log")"
  elif ! grep -qF -- "$text" "$repo/out.log"; then
    fail "$name" "output lacks '$text': $(cat "$repo/out.log")"
  else
    pass "$name"
  fi
}

# ── the publish step ──

# A good Info.plist in each build, the two chips differing: each platform
# carries its own build's minimum, and the manifest is committed and pushed.
repo="$(new_repo)"
make_tarball "$repo/assets" aarch64 "$(plist_with "$(min_key 15.0)")"
make_tarball "$repo/assets" x64 "$(plist_with "$(min_key 13.0)")"
run_publish "$repo" "y"
code=$?
if [[ $code -ne 0 ]]; then
  fail "a good Info.plist in each build: published" "exit $code: $(cat "$repo/out.log")"
else
  arm="$(jq -r '.platforms["darwin-aarch64"].minimum_macos' "$repo/latest.json")"
  intel="$(jq -r '.platforms["darwin-x86_64"].minimum_macos' "$repo/latest.json")"
  keys="$(jq -r '.platforms | keys | join(",")' "$repo/latest.json")"
  top="$(jq -r 'has("minimum_macos")' "$repo/latest.json")"
  if [[ "$arm" == "15.0" && "$intel" == "13.0" && "$keys" == "darwin-aarch64,darwin-x86_64" && "$top" == "false" ]]; then
    pass "a good Info.plist in each build: each chip's own minimum, under its platform key"
  else
    fail "a good Info.plist in each build: each chip's own minimum, under its platform key" \
      "arm=$arm intel=$intel keys=$keys top-level=$top"
  fi
  if grep -q '^commit ' "$repo/git-calls.log" && grep -q '^push origin main' "$repo/git-calls.log"; then
    pass "a good Info.plist in each build: committed and pushed (stubbed git)"
  else
    fail "a good Info.plist in each build: committed and pushed (stubbed git)" "$(cat "$repo/git-calls.log" 2>/dev/null)"
  fi
  if grep -q 'arm64 needs macOS 15.0' "$repo/out.log" && grep -q 'x86_64 needs macOS 13.0' "$repo/out.log"; then
    pass "the confirmation shows each chip's minimum"
  else
    fail "the confirmation shows each chip's minimum" "$(cat "$repo/out.log")"
  fi
fi

# The same good builds, and the operator says no: nothing is written.
repo="$(new_repo)"
make_tarball "$repo/assets" aarch64 "$(plist_with "$(min_key 15.0)")"
make_tarball "$repo/assets" x64 "$(plist_with "$(min_key 13.0)")"
run_publish "$repo" ""
code=$?
if [[ $code -ne 0 && ! -f "$repo/latest.json" && ! -f "$repo/git-calls.log" ]]; then
  pass "no answer at the prompt: aborted, nothing written"
else
  fail "no answer at the prompt: aborted, nothing written" "exit $code"
fi

# A build with no Info.plist at all.
repo="$(new_repo)"
make_tarball "$repo/assets" aarch64 "-"
make_tarball "$repo/assets" x64 "$(plist_with "$(min_key 13.0)")"
expect_refused "a missing Info.plist (arm64): refused" "$repo" "no Info.plist"

# An Info.plist with no LSMinimumSystemVersion.
repo="$(new_repo)"
make_tarball "$repo/assets" aarch64 "$(plist_with "$(min_key 15.0)")"
make_tarball "$repo/assets" x64 "$(plist_with "")"
expect_refused "an Info.plist without LSMinimumSystemVersion (x64): refused" "$repo" "no LSMinimumSystemVersion"

# LSMinimumSystemVersion that is not a version.
for bad in fifteen "15.0.0.0" "" "0.9" "15.x"; do
  repo="$(new_repo)"
  make_tarball "$repo/assets" aarch64 "$(plist_with "$(min_key "$bad")")"
  make_tarball "$repo/assets" x64 "$(plist_with "$(min_key 13.0)")"
  expect_refused "LSMinimumSystemVersion '$bad' (arm64): refused" "$repo" "is not a macOS version"
done

# An updater tarball missing from the release.
repo="$(new_repo)"
make_tarball "$repo/assets" aarch64 "$(plist_with "$(min_key 15.0)")"
make_tarball "$repo/assets" x64 "$(plist_with "$(min_key 13.0)")"
rm "$repo/assets/Keen_${VERSION}_x64.app.tar.gz"
expect_refused "an updater tarball missing from the release (x64): refused" "$repo" "Keen_${VERSION}_x64.app.tar.gz"

# Two Info.plist files at the app's top level would make the reading ambiguous.
repo="$(new_repo)"
make_tarball "$repo/assets" x64 "$(plist_with "$(min_key 13.0)")"
build="$(mktemp -d "$WORK/build.XXXXXX")"
mkdir -p "$build/Keen.app/Contents" "$build/Other.app/Contents"
plist_with "$(min_key 15.0)" > "$build/Keen.app/Contents/Info.plist"
plist_with "$(min_key 11.0)" > "$build/Other.app/Contents/Info.plist"
tar -czf "$repo/assets/Keen_${VERSION}_aarch64.app.tar.gz" -C "$build" Keen.app Other.app
printf 'sig' > "$repo/assets/Keen_${VERSION}_aarch64.app.tar.gz.sig"
expect_refused "two apps' Info.plist in one tarball (arm64): refused" "$repo" "more than one app's Info.plist"

# A nested app's Info.plist (a helper inside the bundle) is not the app's own.
repo="$(new_repo)"
make_tarball "$repo/assets" x64 "$(plist_with "$(min_key 13.0)")"
build="$(mktemp -d "$WORK/build.XXXXXX")"
mkdir -p "$build/Keen.app/Contents/Helpers/Helper.app/Contents"
plist_with "$(min_key 15.0)" > "$build/Keen.app/Contents/Helpers/Helper.app/Contents/Info.plist"
tar -czf "$repo/assets/Keen_${VERSION}_aarch64.app.tar.gz" -C "$build" Keen.app
printf 'sig' > "$repo/assets/Keen_${VERSION}_aarch64.app.tar.gz.sig"
expect_refused "only a nested helper's Info.plist (arm64): refused" "$repo" "no Info.plist"

# ── check-minimum-macos.sh (validate-manifest.yml) ──

manifest_with() {
  local file="$1" arm="$2" intel="$3"
  jq -n --argjson arm "$arm" --argjson intel "$intel" '{
    version: "0.40.0", notes: "n", pub_date: "2027-01-10T00:00:00.000Z",
    platforms: {
      "darwin-aarch64": ({signature: "s", url: "u"} + $arm),
      "darwin-x86_64":  ({signature: "s", url: "u"} + $intel)
    }}' > "$file"
}

check_case() {
  local name="$1" want="$2" arm="$3" intel="$4" flag="${5:-}" code
  manifest_with "$WORK/m.json" "$arm" "$intel"
  if [[ -n "$flag" ]]; then
    bash "$HERE/check-minimum-macos.sh" "$flag" "$WORK/m.json" > "$WORK/check.log" 2>&1
  else
    bash "$HERE/check-minimum-macos.sh" "$WORK/m.json" > "$WORK/check.log" 2>&1
  fi
  code=$?
  if [[ "$want" == pass && $code -eq 0 ]] || [[ "$want" == fail && $code -ne 0 ]]; then
    pass "check-minimum-macos: $name"
  else
    fail "check-minimum-macos: $name" "exit $code: $(cat "$WORK/check.log")"
  fi
}

check_case "both readable" pass '{"minimum_macos":"15.0"}' '{"minimum_macos":"13.0"}'
check_case "absent everywhere (a manifest from before B-1731)" pass '{}' '{}'
check_case "absent, with --require" fail '{}' '{}' --require
check_case "one absent, with --require" fail '{"minimum_macos":"15.0"}' '{}' --require
check_case "both readable, with --require" pass '{"minimum_macos":"15.0"}' '{"minimum_macos":"13.0"}' --require
check_case "not a version" fail '{"minimum_macos":"fifteen"}' '{"minimum_macos":"13.0"}'
check_case "a number, not a string" fail '{"minimum_macos":15}' '{"minimum_macos":"13.0"}'
check_case "a line break after the version" fail '{"minimum_macos":"15.0\n"}' '{"minimum_macos":"13.0"}'
check_case "a major of zero" fail '{"minimum_macos":"0.9"}' '{"minimum_macos":"13.0"}'
check_case "four fields" fail '{"minimum_macos":"15.0"}' '{"minimum_macos":"13.0.0.1"}'
check_case "an explicit null" fail '{"minimum_macos":null}' '{"minimum_macos":"13.0"}'

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[[ $FAIL -eq 0 ]]
