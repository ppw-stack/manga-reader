#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PYTHON="${PYTHON:-python3}"

if ! "${PYTHON}" -c 'import PIL' >/dev/null 2>&1; then
  echo "Error: Pillow is required. Install it with '${PYTHON} -m pip install Pillow' or set PYTHON." >&2
  exit 1
fi

exec "${PYTHON}" "${ROOT_DIR}/scripts/generate-app-icons.py" "$@"
