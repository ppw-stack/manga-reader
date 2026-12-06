#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

usage() {
  cat <<'EOF'
Usage:
  ./scripts/release.sh --patch [release_notes] [--local-ota]
  ./scripts/release.sh --minor [release_notes] [--local-ota]
  ./scripts/release.sh <X.Y.Z> [release_notes] [--local-ota]

Options:
  --patch       自动递增补丁版本（如 1.0.3 -> 1.0.4）
  --minor       自动递增次版本（如 1.0.3 -> 1.1.0）
  --local-ota   PR 合并并打 Tag 后，直接在本地编译并推送 OTA（默认由推送的 v* Tag 触发 GitHub Actions 发布）
EOF
}

if [[ $# -lt 1 ]]; then
  usage >&2
  exit 1
fi

MODE=""
TARGET_VERSION=""
RELEASE_NOTES_ARG=""
LOCAL_OTA=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --patch)
      MODE="patch"
      shift
      ;;
    --minor)
      MODE="minor"
      shift
      ;;
    --local-ota)
      LOCAL_OTA=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      if [[ -z "${MODE}" && -z "${TARGET_VERSION}" && "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        MODE="explicit"
        TARGET_VERSION="$1"
      elif [[ -z "${RELEASE_NOTES_ARG}" ]]; then
        RELEASE_NOTES_ARG="$1"
      else
        echo "Error: Unknown argument: $1" >&2
        usage >&2
        exit 1
      fi
      shift
      ;;
  esac
done

if [[ -z "${MODE}" ]]; then
  echo "Error: 请指定 --patch、--minor 或明确版本号 X.Y.Z。" >&2
  usage >&2
  exit 1
fi

for cmd in git gh xcodegen python3; do
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    echo "Error: Missing required command: ${cmd}" >&2
    exit 1
  fi
done

if [[ -n "$(git status --porcelain)" ]]; then
  echo "Error: 工作区存在未提交改动，请先清理后再发版。" >&2
  exit 1
fi

CURRENT_BRANCH="$(git symbolic-ref --quiet --short HEAD 2>/dev/null || true)"
if [[ "${CURRENT_BRANCH}" != "main" ]]; then
  echo "Error: 请先切换到 main 分支再执行发版脚本（当前：${CURRENT_BRANCH:-detached}）。" >&2
  exit 1
fi

echo "==> Syncing main with origin..."
git fetch origin main --tags
if [[ "$(git rev-parse HEAD)" != "$(git rev-parse origin/main)" ]]; then
  echo "Error: 本地 main 与 origin/main 不一致，请先执行 git pull --ff-only origin main。" >&2
  exit 1
fi

# Load OTA_BASE_URL from .env.ota if present to inspect live version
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

read -r NEW_VERSION NEW_BUILD <<EOF
$(python3 - "${ROOT_DIR}/project.yml" "${MODE}" "${TARGET_VERSION}" "${OTA_BASE_URL:-}" "${ROOT_DIR}/dist-ota/source.json" <<'PY'
import json
import os
import re
import sys
import urllib.request

project_yml, mode, target_version, ota_base_url, local_source = sys.argv[1:6]

with open(project_yml, "r", encoding="utf-8") as f:
    text = f.read()

m_ver = re.search(r'CFBundleShortVersionString:\s*"([^"]+)"', text)
m_bld = re.search(r'CFBundleVersion:\s*"([^"]+)"', text)
if not m_ver or not m_bld:
    sys.stderr.write("Error: 无法从 project.yml 解析版本号或构建号。\n")
    sys.exit(1)

cur_ver = m_ver.group(1)
cur_bld = int(m_bld.group(1))

def parse(v):
    return tuple(int(x) for x in v.split("."))

live_ver = None
if ota_base_url:
    try:
        with urllib.request.urlopen(ota_base_url.rstrip("/") + "/source.json", timeout=8) as resp:
            data = json.loads(resp.read().decode("utf-8"))
            apps = data.get("apps") or []
            if apps:
                live_ver = apps[0].get("version")
    except Exception:
        pass
if not live_ver and os.path.exists(local_source):
    try:
        with open(local_source, "r", encoding="utf-8") as f:
            data = json.load(f)
            apps = data.get("apps") or []
            if apps:
                live_ver = apps[0].get("version")
    except Exception:
        pass

base_ver = cur_ver
if live_ver and parse(live_ver) > parse(base_ver):
    base_ver = live_ver

major, minor, patch = parse(base_ver)
if mode == "patch":
    new_ver = f"{major}.{minor}.{patch + 1}"
elif mode == "minor":
    new_ver = f"{major}.{minor + 1}.0"
else:
    if parse(target_version) <= parse(base_ver):
        sys.stderr.write(
            f"Error: 目标版本 {target_version} 必须严格大于当前基线版本 {base_ver}。\n"
        )
        sys.exit(1)
    new_ver = target_version

print(new_ver, cur_bld + 1)
PY
)
EOF

TAG_NAME="v${NEW_VERSION}"
if git rev-parse "${TAG_NAME}" >/dev/null 2>&1; then
  echo "Error: Git tag ${TAG_NAME} 已存在。" >&2
  exit 1
fi

RELEASE_NOTES="${RELEASE_NOTES_ARG:-Taka ${NEW_VERSION} (${NEW_BUILD}) 构建版本}"
if [[ "${RELEASE_NOTES}" != "Taka ${NEW_VERSION}"* ]]; then
  RELEASE_NOTES="Taka ${NEW_VERSION} (${NEW_BUILD})：${RELEASE_NOTES}"
fi

RELEASE_BRANCH="chore/release-${TAG_NAME}"
echo "==> Preparing release ${TAG_NAME} (build ${NEW_BUILD}) on branch ${RELEASE_BRANCH}..."
git checkout -b "${RELEASE_BRANCH}"

python3 - "${ROOT_DIR}/project.yml" "${NEW_VERSION}" "${NEW_BUILD}" <<'PY'
import re
import sys

path, new_ver, new_bld = sys.argv[1:4]
with open(path, "r", encoding="utf-8") as f:
    text = f.read()

text, n1 = re.subn(r'(CFBundleShortVersionString:\s*")[^"]+(")', rf'\g<1>{new_ver}\g<2>', text, count=1)
text, n2 = re.subn(r'(CFBundleVersion:\s*")[^"]+(")', rf'\g<1>{new_bld}\g<2>', text, count=1)
if n1 != 1 or n2 != 1:
    sys.stderr.write("Error: 更新 project.yml 版本字段失败。\n")
    sys.exit(1)

with open(path, "w", encoding="utf-8") as f:
    f.write(text)
PY

xcodegen generate
git add project.yml MangaReader/Resources/Info.plist MangaReader.xcodeproj/project.pbxproj
git commit -m "chore(release): bump version to ${TAG_NAME} (${NEW_BUILD})"
git push -u origin "${RELEASE_BRANCH}"

echo "==> Creating release PR and waiting for CI..."
PR_URL="$(gh pr create \
  --base main \
  --head "${RELEASE_BRANCH}" \
  --title "chore(release): ${TAG_NAME} (${NEW_BUILD})" \
  --body "${RELEASE_NOTES}")"
echo "    PR: ${PR_URL}"

gh pr checks "${PR_URL}" --watch
gh pr merge "${PR_URL}" --squash --delete-branch

echo "==> Pulling merged main and tagging ${TAG_NAME}..."
git checkout main
git pull --ff-only origin main
git tag -a "${TAG_NAME}" -m "${RELEASE_NOTES}"

if [[ "${LOCAL_OTA}" == "1" ]]; then
  echo "==> Building and publishing OTA locally..."
  RELEASE_NOTES="${RELEASE_NOTES}" "${ROOT_DIR}/scripts/publish-ota.sh" "${NEW_VERSION}" "${NEW_BUILD}"
  git push origin "${TAG_NAME}"
else
  git push origin "${TAG_NAME}"
  echo "==> Tag ${TAG_NAME} pushed! GitHub Actions (Release iOS OTA) will build and publish automatically."
fi

echo "==> Release ${TAG_NAME} (${NEW_BUILD}) completed!"
