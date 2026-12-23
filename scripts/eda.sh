#!/usr/bin/env bash
# =============================================================================
# eda.sh -- run one command with the open-source EDA tools of this project.
#
#   scripts/eda.sh '<command line>'
#
# The tools (Verilator, Yosys + slang, OpenROAD, OpenSTA, eqy, Bender,
# RISC-V GCC) come from the IIC-OSIC-TOOLS docker image; scripts/docker/
# adds z3 and uvm-core on top. The first call builds that image. The repository is mounted at /work and the
# command runs in the same sub-directory you call it from.
#
# Inside that image already, or with every tool on PATH, set EDA_NATIVE=1
# and the command runs directly on this machine.
# =============================================================================
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$ROOT/scripts/project_config.sh"

if [ "$#" -eq 0 ]; then
  echo "usage: scripts/eda.sh '<command line>'" >&2
  exit 2
fi

if [ "${EDA_NATIVE:-0}" = 1 ]; then
  exec bash -c "$*"
fi

case "$PWD/" in
  "$ROOT"/*) rel=${PWD#"$ROOT"} ;;
  *) echo "eda.sh: run it from inside the repository ($ROOT)" >&2; exit 2 ;;
esac

if ! docker image inspect "$EDA_IMAGE" >/dev/null 2>&1; then
  echo "eda.sh: building $EDA_IMAGE from scripts/docker/Dockerfile (first run only)" >&2
  docker build -t "$EDA_IMAGE" "$ROOT/scripts/docker" >&2
fi

tty_flag=()
[ -t 0 ] && [ -t 1 ] && tty_flag=(-t)

# The image's login shell prints its PATH setup as "[INFO] Final ..." lines: drop them.
set +e
docker run --rm "${tty_flag[@]}" -u "$(id -u):$(id -g)" -e HOME=/tmp -e EDA_NATIVE=1 \
  -v "$ROOT":/work -w "/work$rel" --entrypoint /bin/bash "$EDA_IMAGE" -lc "$*" 2>&1 \
  | sed -u '/^\[INFO\] Final /d'
rc=${PIPESTATUS[0]}
exit "$rc"
