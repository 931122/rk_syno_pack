#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/board.sh
. "${SCRIPT_DIR}/lib/board.sh"

msg() {
  printf '[kernel] %s\n' "$*"
}

usage() {
  cat <<'EOF'
Usage:
  scripts/build-kernel.sh [--config-only]

Build the DSM Rockchip kernel Image, Image.gz, DTB, and modules for the active board.
EOF
}

CONFIG_ONLY=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --config-only) CONFIG_ONLY=1 ;;
    -h|--help)     usage; exit 0 ;;
    *)             usage >&2; exit 2 ;;
  esac
  shift
done

load_board_profile

configure_kernel_if_needed() {
  local config="${KERNEL_BUILD}/.config"
  local config_id="${KERNEL_BUILD}/.dsm-defconfig"
  local defconfig="${KERNEL_SRC}/arch/arm64/configs/${KERNEL_DEFCONFIG}"
  local applied_defconfig=""

  mkdir -p "${KERNEL_BUILD}"

  if [ -f "${config_id}" ]; then
    read -r applied_defconfig < "${config_id}" || true
  fi

  if [ ! -f "${config}" ] || [ "${applied_defconfig}" != "${KERNEL_DEFCONFIG}" ]; then
    msg "applying kernel config ${KERNEL_DEFCONFIG} -> ${KERNEL_BUILD}"
    make -C "${KERNEL_SRC}" O="${KERNEL_BUILD}" ARCH=arm64 CROSS_COMPILE="${CROSS_COMPILE}" "${KERNEL_DEFCONFIG}"
    printf '%s\n' "${KERNEL_DEFCONFIG}" > "${config_id}"
    return 0
  fi

  if [ "${defconfig}" -nt "${config}" ]; then
    msg "${KERNEL_DEFCONFIG} is newer than .config, reapplying defconfig"
    make -C "${KERNEL_SRC}" O="${KERNEL_BUILD}" ARCH=arm64 CROSS_COMPILE="${CROSS_COMPILE}" "${KERNEL_DEFCONFIG}"
    printf '%s\n' "${KERNEL_DEFCONFIG}" > "${config_id}"
    return 0
  fi

  msg "reusing existing kernel .config (${KERNEL_DEFCONFIG})"
}

prune_stale_kernel_modules() {
  local order="${KERNEL_BUILD}/modules.order"
  local ko rel removed=0
  declare -A current_modules=()

  need_file "${order}" "kernel modules were not built"

  while IFS= read -r rel; do
    [ -n "${rel}" ] || continue
    current_modules["${rel}"]=1
  done < "${order}"

  while IFS= read -r -d '' ko; do
    rel="${ko#${KERNEL_BUILD}/}"
    if [ -z "${current_modules[${rel}]+x}" ]; then
      rm -f "${ko}"
      removed=$((removed + 1))
    fi
  done < <(find "${KERNEL_BUILD}" -type f -name '*.ko' -print0)

  if [ "${removed}" -gt 0 ]; then
    msg "removed ${removed} stale kernel module outputs"
  fi
}

write_kernel_meta() {
  cat > "${KERNEL_BUILD}/.dsm-meta" <<EOF
BOARD_ID=${BOARD_ID}
SOC=${SOC}
KERNEL_DEFCONFIG=${KERNEL_DEFCONFIG}
DTB_NAME=${DTB_NAME}
EOF
}

need_file "${KERNEL_SRC}/Makefile" "kernel source tree is missing"
need_file "${KERNEL_SRC}/arch/arm64/configs/${KERNEL_DEFCONFIG}" "kernel defconfig is missing"
ensure_cross_compile

msg "board=${BOARD_ID} soc=${SOC} jobs=${JOBS}"
configure_kernel_if_needed

if [ "${CONFIG_ONLY}" -eq 1 ]; then
  write_kernel_meta
  msg "configured ${KERNEL_BUILD}"
  exit 0
fi

msg "building Image, Image.gz, and dtbs"
make -C "${KERNEL_SRC}" O="${KERNEL_BUILD}" ARCH=arm64 CROSS_COMPILE="${CROSS_COMPILE}" -j"${JOBS}" Image Image.gz dtbs

msg "building all kernel modules"
make -C "${KERNEL_SRC}" O="${KERNEL_BUILD}" ARCH=arm64 CROSS_COMPILE="${CROSS_COMPILE}" -j"${JOBS}" modules

prune_stale_kernel_modules
write_kernel_meta

KERNEL_IMAGE="${KERNEL_BUILD}/arch/arm64/boot/Image"
KERNEL_DTB="${KERNEL_BUILD}/arch/arm64/boot/dts/rockchip/${DTB_NAME}"
need_file "${KERNEL_IMAGE}" "kernel Image missing after build"
need_file "${KERNEL_DTB}" "DTB ${DTB_NAME} missing after build"

msg "done: ${KERNEL_IMAGE}"
msg "dtb:  ${KERNEL_DTB}"
