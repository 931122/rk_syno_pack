#!/usr/bin/env bash
set -euo pipefail

# Backward-compatible wrapper around build-kernel.sh and pack-image.sh.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

KERNEL_ONLY=0
PACK_ONLY=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --kernel-only) KERNEL_ONLY=1 ;;
    --pack-only)   PACK_ONLY=1 ;;
    -h|--help)
      cat <<'EOF'
Usage:
  ./scripts/pack-updateimg.sh [--kernel-only] [--pack-only]

Compatibility wrapper:
  --kernel-only  delegates to scripts/build-kernel.sh
  --pack-only    delegates to scripts/pack-image.sh
  (no flags)     runs scripts/build-kernel.sh then scripts/pack-image.sh --repack-initrd
EOF
      exit 0
      ;;
    *)
      printf '[pack-updateimg] unknown option: %s\n' "$1" >&2
      exit 2
      ;;
  esac
  shift
done

if [ "${KERNEL_ONLY}" -eq 1 ]; then
  exec "${SCRIPT_DIR}/build-kernel.sh"
fi

if [ "${PACK_ONLY}" -eq 1 ]; then
  exec "${SCRIPT_DIR}/pack-image.sh"
fi

"${SCRIPT_DIR}/build-kernel.sh"
exec "${SCRIPT_DIR}/pack-image.sh" --repack-initrd
