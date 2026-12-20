#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/board.sh
. "${SCRIPT_DIR}/lib/board.sh"

msg() {
  printf '[uboot] %s\n' "$*"
}

load_board_profile

UBOOT_DIR="${PROJECT_DIR}/u-boot"
UBOOT_OUT_DIR="${BOARD_BUILD_DIR}/uboot"

if [ "${UBOOT_MODE}" = "vendor" ] && [ "${FORCE_UBOOT:-0}" != "1" ]; then
  if [ "${ALLOW_SKIP_VENDOR_UBOOT:-0}" = "1" ]; then
    msg "board ${BOARD_ID} uses vendor bootloader (${VENDOR_LOADER_BIN}); skipping U-Boot build"
    exit 0
  fi
  board_die "board ${BOARD_ID} uses verified vendor bootloader (${VENDOR_LOADER_BIN}); set FORCE_UBOOT=1 only if you intend to replace it and can recover via MaskROM"
fi

need_file "${UBOOT_DIR}/make.sh" "u-boot source tree is missing"
ensure_cross_compile

msg "building ${UBOOT_DEFCONFIG}_defconfig for ${BOARD_ID} (${SOC})"
(
  cd "${UBOOT_DIR}"
  ./make.sh CROSS_COMPILE="${CROSS_COMPILE}" "${UBOOT_DEFCONFIG}"
)

need_file "${UBOOT_DIR}/uboot.img" "uboot.img was not generated"
if [ "${NEED_TRUST}" -eq 1 ]; then
  need_file "${UBOOT_DIR}/trust.img" "trust.img was not generated"
fi

FOUND_LOADER=""
for loader in "${UBOOT_DIR}"/${UBOOT_LOADER_PATTERN}; do
  if [ -f "${loader}" ]; then
    FOUND_LOADER="${loader}"
    break
  fi
done
[ -n "${FOUND_LOADER}" ] || board_die "missing loader matching ${UBOOT_DIR}/${UBOOT_LOADER_PATTERN}"

# Stage per-board U-Boot outputs so switching between SoCs never clobbers artifacts.
mkdir -p "${UBOOT_OUT_DIR}"
cp -f "${UBOOT_DIR}/uboot.img" "${UBOOT_OUT_DIR}/uboot.img"
if [ "${NEED_TRUST}" -eq 1 ]; then
  cp -f "${UBOOT_DIR}/trust.img" "${UBOOT_OUT_DIR}/trust.img"
fi
cp -f "${FOUND_LOADER}" "${UBOOT_OUT_DIR}/MiniLoaderAll.bin"

msg "staged u-boot artifacts in ${UBOOT_OUT_DIR}"
msg "loader: ${FOUND_LOADER}"
