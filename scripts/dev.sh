#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT="${REPO_ROOT}/MotoCue.xcodeproj"
SCHEME="MotoCue"
DERIVED_DATA="${REPO_ROOT}/.build/DerivedData"
RELEASE_APP="${DERIVED_DATA}/Build/Products/Release-iphoneos/MotoCue.app"

usage() {
  cat <<'EOF'
Usage: ./scripts/dev.sh <command> [args]

Commands:
  devices                        List connected physical/simulated devices.
  symbols                        Audit UI SF Symbols for validity & iOS 17.0 compatibility.
  check                          Verify llama.xcframework + SF Symbols + fast Debug build-for-testing.
  test [--reinstall-release] [UDID]
                                 Run XCTests on an unlocked physical iPhone.
                                 Pass --reinstall-release to restore Release immediately afterward.
  release [UDID]                 Build signed Release and install it on a physical iPhone.
  verify [UDID]                  Run symbols + test + signed Release reinstall in one shot.

Environment:
  MOTOCUE_UDID                 Optional default physical iPhone UDID.
EOF
}

resolve_udid() {
  local explicit="${1:-${MOTOCUE_UDID:-}}"
  if [[ -n "${explicit}" ]]; then
    echo "${explicit}"
    return 0
  fi

  local matches
  matches="$(xcrun devicectl list devices 2>/dev/null | python3 -c '
import re, sys
uuid_re = re.compile(r"\b([0-9A-F]{8}-[0-9A-F]{16}|[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12})\b", re.I)
for line in sys.stdin:
    low = line.lower()
    if "physical" in low and ("connected" in low or "available" in low):
        m = uuid_re.search(line)
        if m:
            print(m.group(1))
')"
  local count
  count="$(echo "${matches}" | sed '/^$/d' | wc -l | tr -d ' ')"
  if [[ "${count}" == "1" ]]; then
    echo "${matches}" | sed '/^$/d'
    return 0
  elif [[ "${count}" == "0" ]]; then
    echo "ERROR: No connected physical iPhone found. Unlock/connect your device or pass UDID / MOTOCUE_UDID." >&2
    exit 1
  else
    echo "ERROR: Multiple physical iPhones connected; pass explicit UDID or set MOTOCUE_UDID:" >&2
    echo "${matches}" >&2
    exit 1
  fi
}

cmd_symbols() {
  python3 - "${REPO_ROOT}" <<'PY'
import pathlib, plistlib, re, sys

repo = pathlib.Path(sys.argv[1])
plist_path = pathlib.Path("/System/Library/CoreServices/CoreGlyphs.bundle/Contents/Resources/name_availability.plist")
if not plist_path.exists():
    print(f"WARN: CoreGlyphs plist not found at {plist_path}; skipping macOS SF Symbol audit.", file=sys.stderr)
    raise SystemExit(0)

with plist_path.open("rb") as f:
    symbols = plistlib.load(f)["symbols"]

prefix_re = r'(?:arrow|figure|mic|waveform|exclamationmark|square|bolt|lock|gear|text|doc|trash|slider|ellipsis|record|stop|pause|play|xmark|key|mappin|speaker|bubble|gauge|location|antenna|chevron|wrench)'
by_name = {}
for path in sorted((repo / "MotoCue" / "UI").glob("*.swift")):
    text = path.read_text()
    rel = str(path.relative_to(repo))
    for rx in (
        r'(?:systemName|systemImage):\s*"([^"]+)"',
        rf'return\s+"({prefix_re}[a-z0-9.]*)"',
        rf'[?:]\s*"({prefix_re}[a-z0-9.]*)"',
    ):
        for m in re.finditer(rx, text):
            by_name.setdefault(m.group(1), set()).add(rel)

errors = []
for name in sorted(by_name):
    avail = symbols.get(name)
    locs = ", ".join(sorted(by_name[name]))
    if avail is None:
        errors.append(f"  INVALID SF Symbol '{name}' ({locs})")
    elif avail >= "2024":
        errors.append(f"  POST-iOS-17 SF Symbol '{name}' (added {avail}, {locs})")

if errors:
    print(f"ERROR: SF Symbol audit failed ({len(errors)} issue(s)):", file=sys.stderr)
    for err in errors:
        print(err, file=sys.stderr)
    raise SystemExit(1)

print(f"OK: Audited {len(by_name)} unique UI SF Symbols (all valid for iOS 17.0+).")
PY
}

resolve_build_version_args() {
  local build_number="0"
  local git_sha="unknown"
  if git -C "${REPO_ROOT}" rev-parse --git-dir >/dev/null 2>&1; then
    build_number="$(git -C "${REPO_ROOT}" rev-list --count HEAD 2>/dev/null || echo 0)"
    git_sha="$(git -C "${REPO_ROOT}" rev-parse --short HEAD 2>/dev/null || echo unknown)"
    if [[ -n "$(git -C "${REPO_ROOT}" status --porcelain 2>/dev/null || true)" ]]; then
      git_sha="${git_sha}-dirty"
    fi
  fi
  BUILD_VERSION_ARGS=(
    "CURRENT_PROJECT_VERSION=${build_number}"
    "GIT_COMMIT_SHA=${git_sha}"
  )
}

cmd_check() {
  "${REPO_ROOT}/scripts/setup-llama.sh" --verify-only
  cmd_symbols
  resolve_build_version_args
  xcodebuild \
    -project "${PROJECT}" \
    -scheme "${SCHEME}" \
    -destination 'generic/platform=iOS' \
    -configuration Debug \
    -derivedDataPath "${DERIVED_DATA}" \
    CODE_SIGNING_ALLOWED=NO \
    "${BUILD_VERSION_ARGS[@]}" \
    build-for-testing
}

cmd_release() {
  local udid
  udid="$(resolve_udid "${1:-}")"
  "${REPO_ROOT}/scripts/setup-llama.sh" --verify-only
  resolve_build_version_args
  xcodebuild \
    -project "${PROJECT}" \
    -scheme "${SCHEME}" \
    -destination "id=${udid}" \
    -configuration Release \
    -derivedDataPath "${DERIVED_DATA}" \
    -allowProvisioningUpdates \
    "${BUILD_VERSION_ARGS[@]}" \
    build
  if ! xcrun devicectl device install app --device "${udid}" "${RELEASE_APP}"; then
    echo "Transient CoreDevice install error; retrying once in 3 s ..." >&2
    sleep 3
    xcrun devicectl device install app --device "${udid}" "${RELEASE_APP}"
  fi
  echo "OK: Signed Release installed on ${udid} (${BUILD_VERSION_ARGS[*]})."
}

cmd_test() {
  local reinstall_release=0
  local udid_arg=""
  for arg in "$@"; do
    case "$arg" in
      --reinstall-release) reinstall_release=1 ;;
      -h|--help) usage; exit 0 ;;
      *)
        if [[ -n "${udid_arg}" ]]; then
          echo "ERROR: Unexpected extra argument: ${arg}" >&2
          exit 2
        fi
        udid_arg="${arg}"
        ;;
    esac
  done

  local udid
  udid="$(resolve_udid "${udid_arg}")"
  "${REPO_ROOT}/scripts/setup-llama.sh" --verify-only
  resolve_build_version_args
  xcodebuild \
    -project "${PROJECT}" \
    -scheme "${SCHEME}" \
    -destination "id=${udid}" \
    -derivedDataPath "${DERIVED_DATA}" \
    -allowProvisioningUpdates \
    "${BUILD_VERSION_ARGS[@]}" \
    test

  if [[ "${reinstall_release}" == "1" ]]; then
    echo "Restoring Release build on ${udid} ..."
    cmd_release "${udid}"
  else
    echo ""
    echo "WARNING: xcodebuild test left a DEBUG build installed on ${udid}."
    echo "         Run './scripts/dev.sh release' before live rides or battery profiling."
  fi
}

cmd_verify() {
  local udid
  udid="$(resolve_udid "${1:-}")"
  cmd_symbols
  cmd_test --reinstall-release "${udid}"
}

sub="${1:-help}"
shift || true
case "${sub}" in
  devices) xcrun devicectl list devices ;;
  symbols) cmd_symbols ;;
  check) cmd_check ;;
  test) cmd_test "$@" ;;
  release) cmd_release "$@" ;;
  verify) cmd_verify "$@" ;;
  help|-h|--help) usage ;;
  *)
    echo "Unknown command: ${sub}" >&2
    usage >&2
    exit 2
    ;;
esac
