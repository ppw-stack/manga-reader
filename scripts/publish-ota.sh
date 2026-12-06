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

if [[ ! "${VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Error: VERSION must follow SemVer X.Y.Z (got '${VERSION}')." >&2
  exit 1
fi

for var in SERVER_HOST SERVER_USER SERVER_TARGET_DIR OTA_BASE_URL; do
  if [[ -z "${!var:-}" ]]; then
    echo "Error: Missing required environment variable: ${var}" >&2
    exit 1
  fi
done

# Guard 1: require clean working tree and synced main branch for local releases
if [[ "${ALLOW_DIRTY:-0}" != "1" ]]; then
  if [[ -n "$(git status --porcelain)" ]]; then
    echo "Error: 工作区存在未提交改动，禁止直接发布 OTA。请先提交合并到 main（紧急情况可设 ALLOW_DIRTY=1）。" >&2
    exit 1
  fi
fi

if [[ "${GITHUB_ACTIONS:-false}" != "true" && "${ALLOW_NON_MAIN:-0}" != "1" ]]; then
  CURRENT_BRANCH="$(git symbolic-ref --quiet --short HEAD 2>/dev/null || true)"
  if [[ "${CURRENT_BRANCH}" != "main" ]]; then
    echo "Error: 本地发布 OTA 必须在 main 分支执行（当前分支：'${CURRENT_BRANCH:-detached}'；紧急情况可设 ALLOW_NON_MAIN=1）。" >&2
    exit 1
  fi
  if git rev-parse --verify origin/main >/dev/null 2>&1; then
    LOCAL_HEAD="$(git rev-parse HEAD)"
    REMOTE_HEAD="$(git rev-parse origin/main)"
    if [[ "${LOCAL_HEAD}" != "${REMOTE_HEAD}" ]]; then
      echo "Error: 本地 main (${LOCAL_HEAD:0:7}) 与 origin/main (${REMOTE_HEAD:0:7}) 不一致，请先同步后再发版。" >&2
      exit 1
    fi
  fi
fi

# Guard 2: enforce strictly increasing version compared to live OTA source.json
if [[ "${ALLOW_SAME_VERSION:-0}" != "1" ]]; then
  CURRENT_OTA_VERSION="$(python3 - "${OTA_BASE_URL%/}/source.json" "${OUTPUT_DIR}/source.json" <<'PY'
import json
import os
import sys
import urllib.request

url, local_path = sys.argv[1], sys.argv[2]
data = None
try:
    with urllib.request.urlopen(url, timeout=8) as resp:
        data = json.loads(resp.read().decode("utf-8"))
except Exception:
    if os.path.exists(local_path):
        try:
            with open(local_path, "r", encoding="utf-8") as f:
                data = json.load(f)
        except Exception:
            data = None

if isinstance(data, dict):
    apps = data.get("apps") or []
    if apps and isinstance(apps[0], dict):
        print(apps[0].get("version", ""))
PY
)"

  if [[ -n "${CURRENT_OTA_VERSION}" ]]; then
    python3 - "${VERSION}" "${CURRENT_OTA_VERSION}" <<'PY'
import sys

def parse(v):
    return tuple(int(x) for x in v.split("."))

new_v, cur_v = sys.argv[1], sys.argv[2]
try:
    new_t, cur_t = parse(new_v), parse(cur_v)
except ValueError:
    sys.exit(0)

if new_t <= cur_t:
    suggested = f"{cur_t[0]}.{cur_t[1]}.{cur_t[2] + 1}"
    sys.stderr.write(
        f"Error: OTA 版本号必须严格大于当前线上版本（当前：{cur_v}，本次：{new_v}），否则客户端无法检测更新。\n"
        f"建议使用下一个版本号：{suggested}（或使用 ./scripts/release.sh --patch）。\n"
    )
    sys.exit(1)
PY
  fi
fi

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
