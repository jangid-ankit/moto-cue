#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT="${REPO_ROOT}/MotoCue.xcodeproj"
SCHEME="MotoCue"
DERIVED_DATA="${REPO_ROOT}/.build/DerivedData"
RELEASE_APP="${DERIVED_DATA}/Build/Products/Release-iphoneos/MotoCue.app"
BUILD_VERSION_XCCONFIG="${REPO_ROOT}/Config/BuildVersion.xcconfig"
PACKAGE_RESOLVED="${PROJECT}/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
MAC_TEST_DIR="${REPO_ROOT}/.build/mac-tests"

usage() {
  cat <<'EOF'
Usage: ./scripts/dev.sh <command> [args]

Commands:
  devices                        List connected physical/simulated devices.
  symbols                        Audit UI SF Symbols for validity & iOS 17.0 compatibility.
  unit [Suite[/testMethod]]      Run unit tests locally on macOS (~2 s, no iPhone needed).
  check                          Verify llama.xcframework + SF Symbols + fast Debug build-for-testing.
  test [--reinstall-release] [-only-testing:...] [UDID]
                                 Run XCTests on an unlocked physical iPhone.
                                 Pass --reinstall-release to restore Release immediately afterward.
  release [UDID]                 Build signed Release and install it on a physical iPhone.
  verify [UDID]                  Run symbols + llama verify + macOS unit tests + signed Release install.

Environment:
  MOTOCUE_UDID                   Optional default physical iPhone UDID.
  DEV_TIMING=0                   Set to 0 to omit xcodebuild -showBuildTimingSummary.
EOF
}

PACKAGE_ARGS=()
if [[ -f "${PACKAGE_RESOLVED}" ]]; then
  PACKAGE_ARGS=(
    -skipPackagePluginValidation
    -disableAutomaticPackageResolution
    -onlyUsePackageVersionsFromResolvedFile
  )
fi

TIMING_ARGS=()
if [[ "${DEV_TIMING:-1}" != "0" ]]; then
  TIMING_ARGS=(-showBuildTimingSummary)
fi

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

warn_if_network_device() {
  local udid="$1"
  local info
  info="$(xcrun devicectl list devices -v 2>/dev/null || true)"
  if echo "${info}" | grep -A 40 "${udid}" | grep -qi "network"; then
    echo "NOTE: Device ${udid} is connected via Wi-Fi (USB is faster and more reliable)." >&2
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

# Writes CURRENT_PROJECT_VERSION & GIT_COMMIT_SHA into a gitignored xcconfig
# included only by the MotoCue target (via Config/Secrets.xcconfig), avoiding
# global xcodebuild CLI overrides that invalidate SwiftPM (FluidAudio) caches.
write_build_version_xcconfig() {
  local build_number="0"
  local git_sha="unknown"
  if git -C "${REPO_ROOT}" rev-parse --git-dir >/dev/null 2>&1; then
    build_number="$(git -C "${REPO_ROOT}" rev-list --count HEAD 2>/dev/null || echo 0)"
    git_sha="$(git -C "${REPO_ROOT}" rev-parse --short HEAD 2>/dev/null || echo unknown)"
    if [[ -n "$(git -C "${REPO_ROOT}" status --porcelain 2>/dev/null || true)" ]]; then
      git_sha="${git_sha}-dirty"
    fi
  fi
  BUILD_VERSION_LABEL="CURRENT_PROJECT_VERSION=${build_number} GIT_COMMIT_SHA=${git_sha}"
  local content
  content="// Auto-generated by scripts/dev.sh — gitignored.
CURRENT_PROJECT_VERSION = ${build_number}
GIT_COMMIT_SHA = ${git_sha}
"
  if [[ ! -f "${BUILD_VERSION_XCCONFIG}" || "$(cat "${BUILD_VERSION_XCCONFIG}")" != "${content%$'\n'}" ]]; then
    printf '%s' "${content}" > "${BUILD_VERSION_XCCONFIG}"
  fi
}

cmd_unit() {
  local filter=""
  if [[ $# -gt 1 ]]; then
    echo "ERROR: Expected at most one test filter (Suite or Suite/testMethod)." >&2
    exit 2
  elif [[ $# -eq 1 ]]; then
    filter="$1"
  fi

  local mac_sdk
  mac_sdk="$(xcrun --sdk macosx --show-sdk-path)"
  local mac_platform_fw
  mac_platform_fw="$(xcrun --sdk macosx --show-sdk-platform-path)/Developer/Library/Frameworks"
  local mac_platform_lib
  mac_platform_lib="$(xcrun --sdk macosx --show-sdk-platform-path)/Developer/usr/lib"
  local swift_target="arm64-apple-macosx14.0"

  local module_dir="${MAC_TEST_DIR}/module"
  local xctest_bundle="${MAC_TEST_DIR}/MotoCueTests.xctest"
  local xctest_bin="${xctest_bundle}/Contents/MacOS/MotoCueTests"
  local xctest_res="${xctest_bundle}/Contents/Resources"
  local module_cache="${MAC_TEST_DIR}/ModuleCache"
  mkdir -p "${module_dir}" "${xctest_bundle}/Contents/MacOS" "${xctest_res}" "${module_cache}"

  local app_sources=(
    "${REPO_ROOT}/MotoCue/BLE/Honda/HondaCrypto.swift"
    "${REPO_ROOT}/MotoCue/BLE/Honda/HondaENT.swift"
    "${REPO_ROOT}/MotoCue/BLE/Honda/HondaBTUManager.swift"
    "${REPO_ROOT}/MotoCue/BLE/OBD2/ELM327Session.swift"
    "${REPO_ROOT}/MotoCue/BLE/OBD2/OBD2RideLogger.swift"
    "${REPO_ROOT}/MotoCue/BLE/OBD2/OBD2Manager.swift"
    "${REPO_ROOT}/MotoCue/Telemetry/TelemetryModels.swift"
    "${REPO_ROOT}/MotoCue/Telemetry/TelemetryRingBuffer.swift"
    "${REPO_ROOT}/MotoCue/Telemetry/DeterministicIntentRouter.swift"
    "${REPO_ROOT}/MotoCue/Telemetry/RideStorage.swift"
    "${REPO_ROOT}/MotoCue/Telemetry/RideSessionLogger.swift"
    "${REPO_ROOT}/MotoCue/Navigation/NavigationModels.swift"
    "${REPO_ROOT}/MotoCue/Navigation/PolylineDecoder.swift"
    "${REPO_ROOT}/MotoCue/Navigation/GoogleRoutesClient.swift"
    "${REPO_ROOT}/MotoCue/Navigation/RoutePOIModels.swift"
    "${REPO_ROOT}/MotoCue/Navigation/GooglePlacesClient.swift"
    "${REPO_ROOT}/MotoCue/Navigation/RouteGeometry.swift"
    "${REPO_ROOT}/MotoCue/Navigation/NavigationEngine.swift"
    "${REPO_ROOT}/MotoCue/Voice/Models.swift"
    "${REPO_ROOT}/MotoCue/Voice/LLMModels.swift"
    "${REPO_ROOT}/MotoCue/Voice/TTSModels.swift"
    "${REPO_ROOT}/MotoCue/Media/SpotifyClient.swift"
    "${REPO_ROOT}/MotoCue/App/SetupReadiness.swift"
    "${REPO_ROOT}/MotoCue/UI/AppTheme.swift"
  )

  local test_sources=(
    "${REPO_ROOT}/MotoCueTests/HondaBTUTests.swift"
    "${REPO_ROOT}/MotoCueTests/OBD2ManagerTests.swift"
    "${REPO_ROOT}/MotoCueTests/NavigationTests.swift"
    "${REPO_ROOT}/MotoCueTests/TelemetryAndVoicePolicyTests.swift"
  )

  # Incremental rebuild check for MotoCue host-testable library module
  local needs_app_build=0
  if [[ ! -f "${module_dir}/libMotoCue.dylib" || ! -f "${module_dir}/MotoCue.swiftmodule" ]]; then
    needs_app_build=1
  else
    for src in "${app_sources[@]}"; do
      if [[ "${src}" -nt "${module_dir}/libMotoCue.dylib" ]]; then
        needs_app_build=1
        break
      fi
    done
  fi

  if [[ "${needs_app_build}" == "1" ]]; then
    xcrun swiftc \
      -sdk "${mac_sdk}" \
      -target "${swift_target}" \
      -swift-version 5 \
      -Onone \
      -num-threads 8 \
      -enable-testing \
      -parse-as-library \
      -emit-module \
      -emit-library \
      -module-name MotoCue \
      -module-cache-path "${module_cache}" \
      -emit-module-path "${module_dir}/MotoCue.swiftmodule" \
      -o "${module_dir}/libMotoCue.dylib" \
      -Xlinker -install_name -Xlinker "@rpath/libMotoCue.dylib" \
      "${app_sources[@]}"
  fi

  # Incremental rebuild check for XCTest bundle
  local needs_test_build=0
  if [[ ! -f "${xctest_bin}" || "${module_dir}/libMotoCue.dylib" -nt "${xctest_bin}" ]]; then
    needs_test_build=1
  else
    for src in "${test_sources[@]}"; do
      if [[ "${src}" -nt "${xctest_bin}" ]]; then
        needs_test_build=1
        break
      fi
    done
  fi

  if [[ "${needs_test_build}" == "1" ]]; then
    xcrun swiftc \
      -sdk "${mac_sdk}" \
      -target "${swift_target}" \
      -swift-version 5 \
      -Onone \
      -num-threads 8 \
      -parse-as-library \
      -emit-library \
      -module-name MotoCueTests \
      -module-cache-path "${module_cache}" \
      -I "${module_dir}" \
      -I "${mac_platform_lib}" \
      -F "${mac_platform_fw}" \
      -L "${module_dir}" \
      -L "${mac_platform_lib}" \
      -lMotoCue \
      -lXCTestSwiftSupport \
      -Xlinker -bundle \
      -Xlinker -rpath -Xlinker "${module_dir}" \
      -Xlinker -rpath -Xlinker "${mac_platform_fw}" \
      -Xlinker -rpath -Xlinker "${mac_platform_lib}" \
      -framework XCTest \
      -o "${xctest_bin}" \
      "${test_sources[@]}"
  fi

  # Bundle metadata & JSON test fixtures
  cat > "${xctest_bundle}/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>MotoCueTests</string>
  <key>CFBundleIdentifier</key>
  <string>com.ankit.MotoCueTests.mac</string>
  <key>CFBundlePackageType</key>
  <string>BNDL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
</dict>
</plist>
PLIST
  cp -f "${REPO_ROOT}/MotoCueTests/Fixtures/"*.json "${xctest_res}/"

  if [[ -n "${filter}" ]]; then
    xcrun xctest -XCTest "MotoCueTests.${filter}" "${xctest_bundle}"
  else
    xcrun xctest "${xctest_bundle}"
  fi
}

cmd_check() {
  if [[ "${SKIP_LLAMA_VERIFY:-0}" != "1" ]]; then
    "${REPO_ROOT}/scripts/setup-llama.sh" --verify-only
  fi
  if [[ "${SKIP_SYMBOLS:-0}" != "1" ]]; then
    cmd_symbols
  fi
  write_build_version_xcconfig
  xcodebuild \
    -project "${PROJECT}" \
    -scheme "${SCHEME}" \
    -destination 'generic/platform=iOS' \
    -configuration Debug \
    -derivedDataPath "${DERIVED_DATA}" \
    CODE_SIGNING_ALLOWED=NO \
    "${PACKAGE_ARGS[@]}" \
    "${TIMING_ARGS[@]}" \
    build-for-testing
}

cmd_release() {
  local udid
  udid="$(resolve_udid "${1:-}")"
  if [[ "${SKIP_LLAMA_VERIFY:-0}" != "1" ]]; then
    "${REPO_ROOT}/scripts/setup-llama.sh" --verify-only
  fi
  write_build_version_xcconfig
  xcodebuild \
    -project "${PROJECT}" \
    -scheme "${SCHEME}" \
    -destination "id=${udid}" \
    -configuration Release \
    -derivedDataPath "${DERIVED_DATA}" \
    -allowProvisioningUpdates \
    "${PACKAGE_ARGS[@]}" \
    "${TIMING_ARGS[@]}" \
    build
  if ! xcrun devicectl device install app --device "${udid}" "${RELEASE_APP}"; then
    echo "Transient CoreDevice install error; retrying once in 3 s ..." >&2
    sleep 3
    xcrun devicectl device install app --device "${udid}" "${RELEASE_APP}"
  fi
  echo "OK: Signed Release installed on ${udid} (${BUILD_VERSION_LABEL})."
}

cmd_test() {
  local reinstall_release=0
  local udid_arg=""
  local only_testing=()
  for arg in "$@"; do
    case "$arg" in
      --reinstall-release) reinstall_release=1 ;;
      -only-testing:*) only_testing+=("$arg") ;;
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
  if [[ "${SKIP_LLAMA_VERIFY:-0}" != "1" ]]; then
    "${REPO_ROOT}/scripts/setup-llama.sh" --verify-only
  fi
  warn_if_network_device "${udid}"
  echo "NOTE: Keep iPhone ${udid} unlocked — xcodebuild test stalls while locked." >&2
  write_build_version_xcconfig
  xcodebuild \
    -project "${PROJECT}" \
    -scheme "${SCHEME}" \
    -destination "id=${udid}" \
    -derivedDataPath "${DERIVED_DATA}" \
    -allowProvisioningUpdates \
    "${PACKAGE_ARGS[@]}" \
    "${TIMING_ARGS[@]}" \
    "${only_testing[@]}" \
    test

  if [[ "${reinstall_release}" == "1" ]]; then
    echo "Restoring Release build on ${udid} ..."
    SKIP_LLAMA_VERIFY=1 cmd_release "${udid}"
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
  "${REPO_ROOT}/scripts/setup-llama.sh" --verify-only
  cmd_unit
  SKIP_LLAMA_VERIFY=1 cmd_release "${udid}"
}

sub="${1:-help}"
shift || true
case "${sub}" in
  devices) xcrun devicectl list devices ;;
  symbols) cmd_symbols ;;
  unit) cmd_unit "$@" ;;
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
