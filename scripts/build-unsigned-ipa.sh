#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

VERSION="${1:-}"
BUILD_NUMBER="${2:-${GITHUB_RUN_NUMBER:-$(date +%Y%m%d%H%M)}}"
OTA_BASE_URL="${OTA_BASE_URL:-}"
RELEASE_NOTES="${RELEASE_NOTES:-MangaReader ${VERSION} 构建版本}"
OUTPUT_DIR="${OUTPUT_DIR:-${ROOT_DIR}/dist-ota}"

if [[ -z "${VERSION}" ]]; then
  echo "Usage: OTA_BASE_URL=https://... $0 <version> [build_number]" >&2
  exit 1
fi

if [[ -z "${OTA_BASE_URL}" ]]; then
  echo "Error: OTA_BASE_URL environment variable is required." >&2
  exit 1
fi

OTA_BASE_URL="${OTA_BASE_URL%/}"
APP_NAME="MangaReader"
BUNDLE_ID="com.ppwstack.mangareader"
DEVELOPER_NAME="${DEVELOPER_NAME:-MangaReader}"
IPA_NAME="${APP_NAME}-${VERSION}.ipa"
DERIVED_DATA_DIR="${OUTPUT_DIR}/DerivedData"
STAGE_DIR="$(mktemp -d)"

cleanup() {
  rm -rf "${STAGE_DIR}"
}
trap cleanup EXIT

mkdir -p "${OUTPUT_DIR}"

echo "==> Building unsigned ${APP_NAME}.app (version ${VERSION}, build ${BUILD_NUMBER})..."
xcodebuild \
  -project "${ROOT_DIR}/MangaReader.xcodeproj" \
  -scheme "${APP_NAME}" \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "${DERIVED_DATA_DIR}" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  DEVELOPMENT_TEAM=""

APP_PATH="${DERIVED_DATA_DIR}/Build/Products/Release-iphoneos/${APP_NAME}.app"
if [[ ! -d "${APP_PATH}" ]]; then
  echo "Error: Built app not found at ${APP_PATH}" >&2
  exit 1
fi

echo "==> Packaging ${IPA_NAME} and stamping Info.plist version..."
mkdir -p "${STAGE_DIR}/Payload"
cp -R "${APP_PATH}" "${STAGE_DIR}/Payload/${APP_NAME}.app"

INFO_PLIST="${STAGE_DIR}/Payload/${APP_NAME}.app/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "${INFO_PLIST}"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD_NUMBER}" "${INFO_PLIST}"

rm -f "${OUTPUT_DIR}/${IPA_NAME}"
(
  cd "${STAGE_DIR}"
  zip -qry "${OUTPUT_DIR}/${IPA_NAME}" Payload
)

ICON_SRC="${ROOT_DIR}/MangaReader/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
if [[ -f "${ICON_SRC}" ]]; then
  cp "${ICON_SRC}" "${OUTPUT_DIR}/icon.png"
fi

IPA_SIZE="$(stat -f%z "${OUTPUT_DIR}/${IPA_NAME}")"
TODAY="$(date +%Y-%m-%d)"

echo "==> Generating source.json..."
python3 - "${OUTPUT_DIR}/source.json" "${VERSION}" "${BUILD_NUMBER}" "${TODAY}" "${IPA_NAME}" "${IPA_SIZE}" "${OTA_BASE_URL}" "${RELEASE_NOTES}" "${BUNDLE_ID}" "${DEVELOPER_NAME}" <<'PY'
import json
import sys

out_path, version, build_number, today, ipa_name, ipa_size, base_url, notes, bundle_id, developer_name = sys.argv[1:]
ipa_size_int = int(ipa_size)
download_url = f"{base_url}/{ipa_name}"

source = {
    "name": "MangaReader 私有测试源",
    "identifier": f"{bundle_id}.source",
    "sourceURL": f"{base_url}/source.json",
    "apps": [
        {
            "name": "MangaReader",
            "bundleIdentifier": bundle_id,
            "developerName": developer_name,
            "subtitle": "个人漫画阅读器",
            "localizedDescription": notes,
            "iconURL": f"{base_url}/icon.png",
            "tintColor": "#E85D04",
            "version": version,
            "buildVersion": build_number,
            "versionDate": today,
            "versionDescription": notes,
            "downloadURL": download_url,
            "size": ipa_size_int,
            "minOSVersion": "17.0",
            "versions": [
                {
                    "version": version,
                    "buildVersion": build_number,
                    "date": today,
                    "localizedDescription": notes,
                    "downloadURL": download_url,
                    "size": ipa_size_int,
                    "minOSVersion": "17.0",
                }
            ],
        }
    ],
}

with open(out_path, "w", encoding="utf-8") as f:
    json.dump(source, f, ensure_ascii=False, indent=2)
    f.write("\n")
PY

echo "==> Build complete:"
echo "    IPA:    ${OUTPUT_DIR}/${IPA_NAME} (${IPA_SIZE} bytes)"
echo "    Source: ${OUTPUT_DIR}/source.json"
