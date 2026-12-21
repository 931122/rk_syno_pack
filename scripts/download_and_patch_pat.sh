#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "${SCRIPT_DIR}/common.sh"

need_cmd curl
need_cmd xz
need_cmd cpio
need_cmd patch
need_cmd fdtput
need_cmd fdtget

prepare_dirs

PAT_SELECTOR="${1:-${DSM_PAT_VERSION_DEFAULT}}"
PAT_URL="${PAT_URL:-$(pat_url_for "${PAT_SELECTOR}")}"
if [ -n "${2:-}" ]; then
  PAT_FILE="$2"
elif [ -n "${PAT_FILE:-}" ]; then
  PAT_FILE="${PAT_FILE}"
else
  PAT_FILE="$(default_pat_file_for_url "${PAT_URL}")"
fi
FALLBACK_PAT_DIR="${3:-${FALLBACK_PAT_DIR_DEFAULT}}"
FALLBACK_RD_DIR="${4:-${FALLBACK_RD_DIR_DEFAULT}}"

mkdir -p "$(dirname "${PAT_FILE}")"

if [ ! -f "${PAT_FILE}" ]; then
  msg "downloading pat: ${PAT_URL}"
  curl -L --fail --output "${PAT_FILE}.tmp" "${PAT_URL}"
  mv -f "${PAT_FILE}.tmp" "${PAT_FILE}"
else
  msg "using cached pat: ${PAT_FILE}"
fi

extract_pat "${PAT_FILE}" "${FALLBACK_PAT_DIR}" "${FALLBACK_RD_DIR}"
apply_patches
repack_rd
cp -f "${PATCHED_RD_BIN}" "${PATCHED_UINITRD}"
write_initrd_meta "${MODEL_BUILD_DIR}/.initrd-meta"

msg "done (model=${DSM_MODEL} root=${ROOT_DEVICE} max_disks=${SYNO_MAX_DISKS})"
msg "patched rd.bin: ${PATCHED_RD_BIN}"
msg "uInitrd:        ${PATCHED_UINITRD}"
