#!/usr/bin/env bash
set -euo pipefail

# Pinned llama.cpp binary dependency setup & verification for neurotorq-ai-v1.
# Official release asset digest verified against ggml-org/llama.cpp GitHub API.
LLAMA_TAG="b13721"
LLAMA_ZIP_NAME="llama-${LLAMA_TAG}-xcframework.zip"
LLAMA_URL="https://github.com/ggml-org/llama.cpp/releases/download/${LLAMA_TAG}/${LLAMA_ZIP_NAME}"
LLAMA_ZIP_SHA256="3028175c92adbabddf5838077d7ae15b2b970dbab0a6e6fc2aead3c74c92a4cf"

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FRAMEWORKS_DIR="${REPO_ROOT}/Frameworks"
DEST="${FRAMEWORKS_DIR}/llama.xcframework"
IOS_BIN="${DEST}/ios-arm64/llama.framework/llama"

MODE="install"
for arg in "$@"; do
  case "$arg" in
    --verify-only) MODE="verify" ;;
    --force) MODE="force" ;;
    -h|--help)
      cat <<'EOF'
Usage: ./scripts/setup-llama.sh [--verify-only | --force]

Installs or verifies Frameworks/llama.xcframework pinned to llama.cpp b13721.
  (default)      Skips download if a valid ios-arm64 xcframework is already present.
  --verify-only  Verifies existing Frameworks/llama.xcframework without downloading.
  --force        Re-downloads, verifies SHA-256, and replaces Frameworks/llama.xcframework.
EOF
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 2
      ;;
  esac
done

verify_xcframework() {
  if [[ ! -f "${DEST}/Info.plist" ]]; then
    echo "ERROR: Missing ${DEST}/Info.plist" >&2
    return 1
  fi
  if [[ ! -f "${IOS_BIN}" ]]; then
    echo "ERROR: Missing ios-arm64 binary at ${IOS_BIN}" >&2
    return 1
  fi
  if ! grep -q "<string>ios-arm64</string>" "${DEST}/Info.plist"; then
    echo "ERROR: ${DEST}/Info.plist does not declare an ios-arm64 slice" >&2
    return 1
  fi
  if ! LC_ALL=C grep -aFq "GGML_METAL_NO_RESIDENCY" "${IOS_BIN}"; then
    echo "ERROR: ${IOS_BIN} is missing expected GGML_METAL_NO_RESIDENCY support (wrong llama.cpp build?)" >&2
    return 1
  fi
  if ! LC_ALL=C grep -aFq "ggml_metal_rsets_init" "${IOS_BIN}"; then
    echo "ERROR: ${IOS_BIN} is missing ggml_metal_rsets_init symbol check (expected llama.cpp ${LLAMA_TAG} baseline)" >&2
    return 1
  fi
  local slice_sha
  slice_sha="$(shasum -a 256 "${IOS_BIN}" | awk '{print $1}')"
  echo "OK: llama.xcframework verified (ios-arm64 slice sha256: ${slice_sha})"
}

if [[ "$MODE" == "verify" ]]; then
  verify_xcframework
  exit 0
fi

if [[ "$MODE" == "install" && -d "${DEST}" ]]; then
  if verify_xcframework; then
    exit 0
  fi
  echo "Existing Frameworks/llama.xcframework failed verification; re-run with --force to replace it." >&2
  exit 1
fi

mkdir -p "${FRAMEWORKS_DIR}"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/neurotorq-llama.XXXXXX")"
trap 'rm -rf "${TMP_DIR}"' EXIT

ZIP_PATH="${TMP_DIR}/${LLAMA_ZIP_NAME}"
EXTRACT_DIR="${TMP_DIR}/extract"
mkdir -p "${EXTRACT_DIR}"

echo "Downloading ${LLAMA_URL} ..."
curl -fL --retry 3 --output "${ZIP_PATH}" "${LLAMA_URL}"

echo "Verifying SHA-256 checksum ..."
ACTUAL_SHA="$(shasum -a 256 "${ZIP_PATH}" | awk '{print $1}')"
if [[ "${ACTUAL_SHA}" != "${LLAMA_ZIP_SHA256}" ]]; then
  echo "ERROR: SHA-256 mismatch!" >&2
  echo "  expected: ${LLAMA_ZIP_SHA256}" >&2
  echo "  actual:   ${ACTUAL_SHA}" >&2
  exit 1
fi

echo "Extracting ${LLAMA_ZIP_NAME} ..."
unzip -q "${ZIP_PATH}" -d "${EXTRACT_DIR}"

FOUND_XCFW="$(find "${EXTRACT_DIR}" -maxdepth 3 -type d -name "llama.xcframework" | head -n 1)"
if [[ -z "${FOUND_XCFW}" ]]; then
  echo "ERROR: Could not locate llama.xcframework inside ${LLAMA_ZIP_NAME}" >&2
  exit 1
fi

rm -rf "${DEST}"
mv "${FOUND_XCFW}" "${DEST}"

verify_xcframework
