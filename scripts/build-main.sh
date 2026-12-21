#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/board.sh
. "${SCRIPT_DIR}/lib/board.sh"

usage() {
  cat <<'EOF'
Usage:
  ./build.sh [options] [command]

Options:
  -b, --board <name>      Select board profile or alias (e.g. rk3566, rk3566-wxy-oect, rk3399, rk3568)
  -m, --model <model>     Select DSM model: DS423 (default, multi-bay) or DS124 (1-bay)
  -j, --jobs <N>          Parallel build jobs (default: nproc)
  --pat-version <ver>     DSM PAT version: 7.4.1 (default), 7.4, 7.3.2
  --repack-initrd         Repack pat-rd-patched into uInitrd before image packing
  --dry-run               Show resolved board config and steps without executing
  -h, --help              Show this help

Commands:
  boards                  List available board profiles
  select <name>           Persist default board in build/.board
  status                  Show active board config and artifact readiness
  uboot                   Build U-Boot and loader artifacts (blocked on vendor-bootloader boards unless FORCE_UBOOT=1)
  kernel                  Build kernel Image, Image.gz, DTB, and modules
  pat                     Download/reuse PAT, patch initrd, and generate rd.bin / uInitrd
  image, updateimg        Package boot.img, Rockchip update.img, and raw disk image
  all                     Run [uboot ->] kernel -> pat -> image (auto-skips uboot for vendor boards)
  clean                   Remove current board build artifacts (keeps build/downloads/ PAT cache)
  clean-all               Remove current board build artifacts and output/<board>/

Environment (backward compatible):
  BOARD, SOC, DSM_MODEL, SYNO_HW_VERSION, ROOT_DEVICE, JOBS, DSM_PAT_VERSION,
  PAT_URL, PAT_FILE, KERNEL_SRC, KERNEL_BUILD, KERNEL_DEFCONFIG, DTB_NAME,
  CROSS_COMPILE, UBOOT_DEFCONFIG, LOADER_BIN, RAW_BOOTLOADER_BIN, BOOT_IMG_SIZE,
  SYNO_MAX_DISKS, SYNO_SATA_PCIE_ROOT, SYNO_MAC1, SYNO_SN, SYNO_CUSTOM_SN,
  SYNO_FW_VERSION, SWIOTLB, COHERENT_POOL, DEBUG_BOOTARGS, OUTPUT_DATE
EOF
}

msg() {
  printf '[build] %s\n' "$*"
}

format_file_status() {
  local path="$1"
  if [ -f "${path}" ]; then
    local size
    size="$(du -Lh --apparent-size "${path}" | awk '{print $1}')"
    printf 'READY (%s)  %s\n' "${size}" "${path}"
  else
    printf 'MISSING     %s\n' "${path}"
  fi
}

print_board_summary() {
  local raw_state="disabled"
  if [ -n "${RAW_BOOTLOADER_BIN:-}" ]; then
    raw_state="enabled (${RAW_BOOTLOADER_BIN})"
  fi
  cat <<EOF
Board:        ${BOARD_ID} (${BOARD_DESC})
Profile:      ${BOARD_CONF}
SoC:          ${SOC}
DSM model:    ${DSM_MODEL} (root=${ROOT_DEVICE}, max_disks=${SYNO_MAX_DISKS})
Kernel:       ${KERNEL_DEFCONFIG} -> ${DTB_NAME}
U-Boot mode:  ${UBOOT_MODE} (need_uboot=${NEED_UBOOT}, need_trust=${NEED_TRUST})
SATA mode:    ${SATA_SLOT_MODE} (max_disks=${SYNO_MAX_DISKS})
Boot anim:    ${ENABLE_BOOTANIM}
Boot image:   ${BOOT_IMG_SIZE} (raw=${raw_state})
Build dir:    ${BOARD_BUILD_DIR} (model=${MODEL_BUILD_DIR})
Output dir:   ${BOARD_OUT_DIR}
PAT cache:    ${DOWNLOAD_DIR}
EOF
}

target_status() {
  print_board_summary
  printf '\nArtifacts:\n'
  printf '  kernel Image:  '
  format_file_status "${KERNEL_BUILD}/arch/arm64/boot/Image"
  printf '  kernel DTB:    '
  format_file_status "${KERNEL_BUILD}/arch/arm64/boot/dts/rockchip/${DTB_NAME}"
  printf '  syno_hddmon:   '
  format_file_status "${KERNEL_BUILD}/drivers/hwmon/syno_hddmon.ko"
  printf '  uInitrd:       '
  format_file_status "${PATCHED_UINITRD}"
  if [ "${UBOOT_MODE}" = "vendor" ]; then
    printf '  vendor loader: '
    format_file_status "${VENDOR_LOADER_BIN}"
    printf '  raw loader:    '
    format_file_status "${RAW_BOOTLOADER_BIN}"
  else
    printf '  staged uboot:  '
    format_file_status "${BOARD_BUILD_DIR}/uboot/uboot.img"
    printf '  staged loader: '
    format_file_status "${BOARD_BUILD_DIR}/uboot/MiniLoaderAll.bin"
  fi
  printf '  boot.img:      '
  format_file_status "${BOARD_OUT_DIR}/boot.img"
  printf '  bootfiles:     '
  format_file_status "${BOARD_OUT_DIR}/bootfiles.tar.gz"
  printf '  update.img:    '
  format_file_status "${BOARD_OUT_DIR}/update.img"
  if [ -n "${RAW_BOOTLOADER_BIN}" ]; then
    printf '  raw.img:       '
    format_file_status "${BOARD_OUT_DIR}/raw.img"
  fi
}

target_uboot() {
  msg "building u-boot for ${BOARD_ID}"
  "${SCRIPT_DIR}/build-uboot.sh"
}

target_kernel() {
  msg "building kernel for ${BOARD_ID}"
  "${SCRIPT_DIR}/build-kernel.sh"
}

target_pat() {
  msg "patching official PAT for ${BOARD_ID}"
  "${SCRIPT_DIR}/download_and_patch_pat.sh" \
    "${PAT_URL:-${DSM_PAT_VERSION:-7.4.1}}" \
    "${PAT_FILE:-}" \
    "${FALLBACK_PAT_DIR:-}" \
    "${FALLBACK_RD_DIR:-}"
}

target_image() {
  local extra_args=()
  [ "${REPACK_INITRD}" -eq 1 ] && extra_args+=(--repack-initrd)
  msg "packing images for ${BOARD_ID}"
  "${SCRIPT_DIR}/pack-image.sh" "${extra_args[@]}"
}

target_clean() {
  msg "cleaning build directory: ${BOARD_BUILD_DIR}"
  rm -rf "${BOARD_BUILD_DIR}"
}

target_clean_all() {
  target_clean
  msg "cleaning output directory: ${OUTPUT_ROOT}/${BOARD_ID}"
  rm -rf "${OUTPUT_ROOT}/${BOARD_ID}"
}

OPT_BOARD=""
OPT_MODEL=""
OPT_JOBS=""
OPT_PAT_VERSION=""
REPACK_INITRD=0
DRY_RUN=0
POSITIONAL=()

while [ "$#" -gt 0 ]; do
  case "$1" in
    -b|--board)
      [ "$#" -ge 2 ] || board_die "$1 requires a board name"
      OPT_BOARD="$2"
      shift 2
      ;;
    -m|--model)
      [ "$#" -ge 2 ] || board_die "$1 requires a DSM model (DS423 or DS124)"
      OPT_MODEL="$2"
      shift 2
      ;;
    -j|--jobs)
      [ "$#" -ge 2 ] || board_die "$1 requires a number"
      OPT_JOBS="$2"
      shift 2
      ;;
    --pat-version)
      [ "$#" -ge 2 ] || board_die "$1 requires a version"
      OPT_PAT_VERSION="$2"
      shift 2
      ;;
    --repack-initrd)
      REPACK_INITRD=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    -h|--help|help)
      usage
      exit 0
      ;;
    --)
      shift
      while [ "$#" -gt 0 ]; do
        POSITIONAL+=("$1")
        shift
      done
      ;;
    -*)
      board_die "unknown option: $1 (run './build.sh --help')"
      ;;
    *)
      POSITIONAL+=("$1")
      shift
      ;;
  esac
done

TARGET="${POSITIONAL[0]:-all}"

case "${TARGET}" in
  boards|list)
    list_boards
    exit 0
    ;;
  select)
    [ "${#POSITIONAL[@]}" -ge 2 ] || board_die "usage: ./build.sh select <board|soc>"
    select_board "${POSITIONAL[1]}"
    exit 0
    ;;
esac

[ -n "${OPT_MODEL}" ] && export DSM_MODEL="${OPT_MODEL}"
[ -n "${OPT_JOBS}" ] && export JOBS="${OPT_JOBS}"
[ -n "${OPT_PAT_VERSION}" ] && export DSM_PAT_VERSION="${OPT_PAT_VERSION}"

load_board_profile "${OPT_BOARD}"

if [ "${DRY_RUN}" -eq 1 ]; then
  print_board_summary
  printf '\nPlanned target: %s\n' "${TARGET}"
  if [ "${TARGET}" = "all" ]; then
    if [ "${UBOOT_MODE}" = "vendor" ]; then
      printf 'Planned steps:  [skip uboot: vendor bootloader] -> kernel -> pat -> image\n'
    else
      printf 'Planned steps:  uboot -> kernel -> pat -> image\n'
    fi
  fi
  exit 0
fi

case "${TARGET}" in
  status)
    target_status
    ;;
  uboot)
    target_uboot
    ;;
  kernel)
    target_kernel
    ;;
  pat)
    target_pat
    ;;
  image|updateimg)
    target_image
    ;;
  all)
    if [ "${UBOOT_MODE}" = "vendor" ]; then
      ALLOW_SKIP_VENDOR_UBOOT=1 target_uboot
    else
      target_uboot
    fi
    target_kernel
    target_pat
    target_image
    ;;
  clean)
    target_clean
    ;;
  clean-all)
    target_clean_all
    ;;
  *)
    usage >&2
    exit 2
    ;;
esac
