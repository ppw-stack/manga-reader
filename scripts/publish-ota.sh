#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

# Load local .env.ota if present without overriding already-set environment variables (e.g., CI Secrets)
ENV_FILE="${ROOT_DIR}/.env.ota"
if [[ -f "${ENV_FILE}" ]]; then
  while IFS='=' read -r key value; do
    [[ -z "${key}" || "${key}" =~ ^[[:space:]]*# ]] && continue
    key="${key// /}"
    value="${value%\"}"
    value="${value#\"}"
    value="${value%\'}"
    value="${value#\'}"
    if [[ -z "${!key:-}" ]]; then
      export "${key}=${value}"
    fi
  done < "${ENV_FILE}"
fi

VERSION="${1:-}"
BUILD_NUMBER="${2:-${GITHUB_RUN_NUMBER:-$(date +%Y%m%d%H%M)}}"
OUTPUT_DIR="${OUTPUT_DIR:-${ROOT_DIR}/dist-ota}"
SERVER_PORT="${SERVER_PORT:-22}"
KEEP_VERSIONS="${KEEP_VERSIONS:-3}"

if [[ -z "${VERSION}" ]]; then
  echo "Usage: $0 <version> [build_number]" >&2
  exit 1
fi

for var in SERVER_HOST SERVER_USER SERVER_TARGET_DIR OTA_BASE_URL; do
  if [[ -z "${!var:-}" ]]; then
    echo "Error: Missing required environment variable: ${var}" >&2
    exit 1
  fi
done

TEMP_KEY_FILE=""
CONTROL_PATH="$(mktemp -u /tmp/ios-ota-ssh-XXXXXX)"
cleanup() {
  if [[ -S "${CONTROL_PATH}" ]]; then
    ssh -S "${CONTROL_PATH}" -O exit "${SERVER_USER}@${SERVER_HOST}" >/dev/null 2>&1 || true
  fi
  rm -f "${CONTROL_PATH}"
  if [[ -n "${TEMP_KEY_FILE}" && -f "${TEMP_KEY_FILE}" ]]; then
    rm -f "${TEMP_KEY_FILE}"
  fi
}
trap cleanup EXIT

if [[ -n "${SERVER_SSH_KEY_PATH:-}" ]]; then
  SSH_KEY_FILE="${SERVER_SSH_KEY_PATH/#\~/$HOME}"
  if [[ ! -f "${SSH_KEY_FILE}" ]]; then
    echo "Error: SSH key file not found: ${SSH_KEY_FILE}" >&2
    exit 1
  fi
elif [[ -n "${SERVER_SSH_KEY:-}" ]]; then
  TEMP_KEY_FILE="$(mktemp)"
  printf '%s\n' "${SERVER_SSH_KEY}" > "${TEMP_KEY_FILE}"
  chmod 600 "${TEMP_KEY_FILE}"
  SSH_KEY_FILE="${TEMP_KEY_FILE}"
else
  echo "Error: Set either SERVER_SSH_KEY_PATH (local) or SERVER_SSH_KEY (CI)." >&2
  exit 1
fi

export OTA_BASE_URL OUTPUT_DIR
"${ROOT_DIR}/scripts/build-unsigned-ipa.sh" "${VERSION}" "${BUILD_NUMBER}"

IPA_NAME="MangaReader-${VERSION}.ipa"
SSH_COMMON_OPTS=(
  -i "${SSH_KEY_FILE}"
  -o BatchMode=yes
  -o StrictHostKeyChecking=accept-new
  -o ControlMaster=auto
  -o "ControlPath=${CONTROL_PATH}"
  -o ControlPersist=60
)
SSH_OPTS=("${SSH_COMMON_OPTS[@]}" -p "${SERVER_PORT}")
SCP_OPTS=("${SSH_COMMON_OPTS[@]}" -P "${SERVER_PORT}")
REMOTE="${SERVER_USER}@${SERVER_HOST}"

echo "==> Uploading ${IPA_NAME}, icon.png, and source.json to ${REMOTE}:${SERVER_TARGET_DIR}..."
ssh "${SSH_OPTS[@]}" "${REMOTE}" "mkdir -p '${SERVER_TARGET_DIR}'"

scp "${SCP_OPTS[@]}" \
  "${OUTPUT_DIR}/${IPA_NAME}" \
  "${REMOTE}:${SERVER_TARGET_DIR}/${IPA_NAME}.tmp"

if [[ -f "${OUTPUT_DIR}/icon.png" ]]; then
  scp "${SCP_OPTS[@]}" \
    "${OUTPUT_DIR}/icon.png" \
    "${REMOTE}:${SERVER_TARGET_DIR}/icon.png.tmp"
fi

scp "${SCP_OPTS[@]}" \
  "${OUTPUT_DIR}/source.json" \
  "${REMOTE}:${SERVER_TARGET_DIR}/source.json.tmp"

ssh "${SSH_OPTS[@]}" "${REMOTE}" "set -euo pipefail
  cd '${SERVER_TARGET_DIR}'
  chmod 644 '${IPA_NAME}.tmp' source.json.tmp
  mv -f '${IPA_NAME}.tmp' '${IPA_NAME}'
  if [[ -f icon.png.tmp ]]; then
    chmod 644 icon.png.tmp
    mv -f icon.png.tmp icon.png
  fi
  mv -f source.json.tmp source.json
  # Keep latest ${KEEP_VERSIONS} .ipa files
  ls -t MangaReader-*.ipa 2>/dev/null | tail -n +$((KEEP_VERSIONS + 1)) | xargs -r rm -f --
  ls -lh
"

echo "==> Publish succeeded!"
echo "    Source URL: ${OTA_BASE_URL%/}/source.json"
echo "    IPA URL:    ${OTA_BASE_URL%/}/${IPA_NAME}"
