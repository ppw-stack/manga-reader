#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

chmod +x .githooks/pre-commit .githooks/pre-push scripts/publish-ota.sh scripts/release.sh scripts/build-unsigned-ipa.sh
git config core.hooksPath .githooks

echo "Git hooks installed (core.hooksPath=.githooks)."
