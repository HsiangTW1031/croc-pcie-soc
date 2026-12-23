#!/usr/bin/env bash
# Check that the tool image works and print every tool version (TOOLCHAIN.md).
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"
if [ "${EDA_NATIVE:-0}" != 1 ] && ! command -v docker >/dev/null; then
  echo "FAIL: docker not found (TOOLCHAIN.md)" >&2; exit 1
fi
scripts/eda.sh 'bash scripts/lib/tool_versions.sh'
echo "bootstrap_check: OK"
