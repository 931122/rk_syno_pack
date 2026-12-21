#!/usr/bin/env bash
# Shared board profile loader, path layout, and toolchain helpers.

if [ -n "${SYNO_BOARD_LIB_LOADED:-}" ]; then
  return 0
fi
SYNO_BOARD_LIB_LOADED=1

BOARD_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="${PROJECT_DIR:-$(cd "${BOARD_LIB_DIR}/../.." && pwd)}"
BOARDS_DIR="${PROJECT_DIR}/boards"
BUILD_ROOT="${BUILD_ROOT:-${PROJECT_DIR}/build}"
OUTPUT_ROOT="${OUTPUT_ROOT:-${PROJECT_DIR}/output}"
DOWNLOAD_DIR="${DOWNLOAD_DIR:-${BUILD_ROOT}/downloads}"
SELECTED_BOARD_FILE="${BUILD_ROOT}/.board"
DEFAULT_BOARD_ID="rk3399-nanopc-t4"

board_die() {
  printf '[dsm-build] error: %s\n' "$*" >&2
  exit 1
}

board_msg() {
  printf '[dsm-build] %s\n' "$*"
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || board_die "missing command: $1"
}

need_file() {
  local file="$1"
  local hint="${2:-}"
  if [ -r "$file" ]; then
    return 0
  fi
  if [ -n "$hint" ]; then
    board_die "$file is missing; $hint"
  fi
  board_die "$file is missing"
}

resolve_project_path() {
  local p="$1"
  [ -n "$p" ] || return 0
  case "$p" in
    /*) printf '%s\n' "$p" ;;
    *)  printf '%s/%s\n' "${PROJECT_DIR}" "$p" ;;
  esac
}

# Parse size strings like 32M, 128MiB, 512K, 1G, or raw bytes into bytes.
parse_size_bytes() {
  local raw="$1"
  local num unit

  if [[ "$raw" =~ ^([0-9]+)$ ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
    return 0
  elif [[ "$raw" =~ ^([0-9]+)[Kk]([Ii]?[Bb])?$ ]]; then
    num="${BASH_REMATCH[1]}"
    printf '%s\n' "$((num * 1024))"
    return 0
  elif [[ "$raw" =~ ^([0-9]+)[Mm]([Ii]?[Bb])?$ ]]; then
    num="${BASH_REMATCH[1]}"
    printf '%s\n' "$((num * 1024 * 1024))"
    return 0
  elif [[ "$raw" =~ ^([0-9]+)[Gg]([Ii]?[Bb])?$ ]]; then
    num="${BASH_REMATCH[1]}"
    printf '%s\n' "$((num * 1024 * 1024 * 1024))"
    return 0
  fi

  board_die "invalid size format: ${raw}"
}

normalize_dsm_model() {
  local raw="${1:-DS423}"
  local upper
  upper="$(printf '%s' "$raw" | tr '[:lower:]' '[:upper:]')"
  case "$upper" in
    DS423|DS124)
      printf '%s\n' "$upper"
      ;;
    *)
      board_die "unsupported DSM model: ${raw} (supported: DS423, DS124)"
      ;;
  esac
}

find_board_conf() {
  local query="$1"
  local conf id aliases alias_item

  if [ -f "${BOARDS_DIR}/${query}.conf" ]; then
    printf '%s\n' "${BOARDS_DIR}/${query}.conf"
    return 0
  fi

  shopt -s nullglob
  for conf in "${BOARDS_DIR}"/*.conf; do
    id=""
    aliases=""
    # shellcheck disable=SC1090
    id="$( (source "$conf" && printf '%s' "${BOARD_ID:-}") )"
    aliases="$( (source "$conf" && printf '%s' "${BOARD_ALIASES:-}") )"
    if [ "$id" = "$query" ]; then
      shopt -u nullglob
      printf '%s\n' "$conf"
      return 0
    fi
    for alias_item in $aliases; do
      if [ "$alias_item" = "$query" ]; then
        shopt -u nullglob
        printf '%s\n' "$conf"
        return 0
      fi
    done
  done
  shopt -u nullglob

  return 1
}

list_boards() {
  local conf selected=""
  if [ -r "${SELECTED_BOARD_FILE}" ]; then
    read -r selected < "${SELECTED_BOARD_FILE}" || true
  fi

  printf '%-20s %-8s %-10s %-24s %s\n' "BOARD" "SOC" "UBOOT" "ALIASES" "DESCRIPTION"
  printf '%-20s %-8s %-10s %-24s %s\n' "-----" "---" "-----" "-------" "-----------"

  shopt -s nullglob
  for conf in "${BOARDS_DIR}"/*.conf; do
    (
      # shellcheck disable=SC1090
      source "$conf"
      local mark=" "
      if [ "${BOARD_ID}" = "${selected}" ]; then
        mark="*"
      fi
      printf '%s%-19s %-8s %-10s %-24s %s\n' \
        "$mark" "${BOARD_ID}" "${SOC}" "${UBOOT_MODE}" "${BOARD_ALIASES}" "${BOARD_DESC}"
    )
  done
  shopt -u nullglob

  if [ -n "${selected}" ]; then
    printf '\n(* = selected default in %s)\n' "${SELECTED_BOARD_FILE}"
  else
    printf '\n(no board selected yet; fallback default is %s; run "./build.sh select <board>" to persist)\n' "${DEFAULT_BOARD_ID}"
  fi
}

select_board() {
  local query="$1"
  local conf id

  conf="$(find_board_conf "$query")" || board_die "unknown board or SOC: ${query} (run './build.sh boards' to list)"
  id="$( (source "$conf" && printf '%s' "${BOARD_ID}") )"
  mkdir -p "${BUILD_ROOT}"
  printf '%s\n' "${id}" > "${SELECTED_BOARD_FILE}"
  board_msg "selected default board: ${id}"
}

detect_cross_compile() {
  local prefix gcc sdk_tc_dir
  sdk_tc_dir="${PROJECT_DIR}/tools/prebuilts/gcc/linux-x86/aarch64"

  for gcc in \
    "${sdk_tc_dir}"/gcc-*/bin/aarch64-rockchip*-gcc \
    "${sdk_tc_dir}"/gcc-*/bin/aarch64-none-linux-gnu-gcc \
    "${sdk_tc_dir}"/gcc-*/bin/aarch64-linux-gnu-gcc
  do
    if [ -x "$gcc" ]; then
      printf '%s\n' "${gcc%gcc}"
      return 0
    fi
  done

  for prefix in aarch64-rockchip1031-linux-gnu- aarch64-linux-gnu- aarch64-none-linux-gnu-; do
    if command -v "${prefix}gcc" >/dev/null 2>&1; then
      printf '%s\n' "${prefix}"
      return 0
    fi
  done

  return 1
}

ensure_cross_compile() {
  if [ -n "${CROSS_COMPILE:-}" ] && command -v "${CROSS_COMPILE}gcc" >/dev/null 2>&1; then
    export CROSS_COMPILE
    return 0
  fi

  CROSS_COMPILE="$(detect_cross_compile)" || \
    board_die "set CROSS_COMPILE to a working aarch64 toolchain prefix"
  export CROSS_COMPILE
}

# Load board profile with deterministic precedence:
#   explicit arg > BOARD env > SOC env > build/.board > DEFAULT_BOARD_ID
# User-supplied env vars (DTB_NAME, KERNEL_DEFCONFIG, KERNEL_BUILD, etc.) override profile defaults.
load_board_profile() {
  local requested="${1:-}"
  local query="" conf

  # Snapshot caller overrides before sourcing the board profile.
  local _ovr_dsm_model="${DSM_MODEL:-${SYNO_HW_VERSION:-}}"
  local _ovr_root_device="${ROOT_DEVICE:-}"
  local _ovr_kernel_defconfig="${KERNEL_DEFCONFIG:-}"
  local _ovr_dtb_name="${DTB_NAME:-}"
  local _ovr_uboot_defconfig="${UBOOT_DEFCONFIG:-}"
  local _ovr_uboot_loader_pattern="${UBOOT_LOADER_PATTERN:-}"
  local _ovr_console="${CONSOLE:-}"
  local _ovr_earlycon="${EARLYCON:-}"
  local _ovr_extlinux_label="${EXTLINUX_LABEL:-}"
  local _ovr_raw_bootloader_bin="${RAW_BOOTLOADER_BIN:-}"
  local _ovr_loader_bin="${LOADER_BIN:-}"
  local _ovr_boot_img_size="${BOOT_IMG_SIZE:-}"
  local _ovr_boot_start_sector="${BOOT_START_SECTOR:-}"
  local _ovr_raw_image_size="${RAW_IMAGE_SIZE:-}"
  local _ovr_raw_extra_parts="${EXTRA_PARTS:-}"
  local _ovr_max_disks="${SYNO_MAX_DISKS:-}"
  local _ovr_sata_pcie_root="${SYNO_SATA_PCIE_ROOT:-}"
  local _ovr_enable_bootanim="${ENABLE_BOOTANIM:-}"

  if [ -n "${requested}" ]; then
    query="${requested}"
  elif [ -n "${BOARD:-}" ]; then
    query="${BOARD}"
  elif [ -n "${SOC:-}" ]; then
    query="${SOC}"
  elif [ -r "${SELECTED_BOARD_FILE}" ]; then
    read -r query < "${SELECTED_BOARD_FILE}" || true
  fi
  query="${query:-${DEFAULT_BOARD_ID}}"

  conf="$(find_board_conf "${query}")" || \
    board_die "unknown board or SOC: ${query} (run './build.sh boards' to list)"

  # shellcheck disable=SC1090
  source "${conf}"
  BOARD_CONF="${conf}"

  # Re-apply caller overrides when explicitly provided.
  DSM_MODEL="$(normalize_dsm_model "${_ovr_dsm_model:-${DEFAULT_DSM_MODEL:-DS423}}")"
  DSM_MODEL_LOWER="$(printf '%s' "${DSM_MODEL}" | tr '[:upper:]' '[:lower:]')"
  SYNO_HW_VERSION="${DSM_MODEL}"

  if [ -n "${_ovr_root_device}" ]; then
    ROOT_DEVICE="${_ovr_root_device}"
  elif [ "${DSM_MODEL}" = "DS124" ]; then
    ROOT_DEVICE="/dev/sata1p1"
  else
    ROOT_DEVICE="/dev/md0"
  fi

  [ -n "${_ovr_kernel_defconfig}" ] && KERNEL_DEFCONFIG="${_ovr_kernel_defconfig}"
  [ -n "${_ovr_dtb_name}" ] && DTB_NAME="${_ovr_dtb_name}"
  [ -n "${_ovr_uboot_defconfig}" ] && UBOOT_DEFCONFIG="${_ovr_uboot_defconfig}"
  [ -n "${_ovr_uboot_loader_pattern}" ] && UBOOT_LOADER_PATTERN="${_ovr_uboot_loader_pattern}"
  [ -n "${_ovr_console}" ] && CONSOLE="${_ovr_console}"
  [ -n "${_ovr_earlycon}" ] && EARLYCON="${_ovr_earlycon}"
  if [ -n "${_ovr_extlinux_label}" ]; then
    EXTLINUX_LABEL="${_ovr_extlinux_label}"
  else
    EXTLINUX_LABEL="${EXTLINUX_LABEL}-${DSM_MODEL}"
  fi
  [ -n "${_ovr_boot_img_size}" ] && BOOT_IMG_SIZE="${_ovr_boot_img_size}"
  [ -n "${_ovr_boot_start_sector}" ] && BOOT_START_SECTOR="${_ovr_boot_start_sector}"
  [ -n "${_ovr_raw_image_size}" ] && RAW_IMAGE_SIZE="${_ovr_raw_image_size}"
  [ -n "${_ovr_raw_extra_parts}" ] && RAW_EXTRA_PARTS="${_ovr_raw_extra_parts}"
  if [ -n "${_ovr_max_disks}" ]; then
    SYNO_MAX_DISKS="${_ovr_max_disks}"
  elif [ "${DSM_MODEL}" = "DS124" ]; then
    SYNO_MAX_DISKS="1"
  else
    SYNO_MAX_DISKS="${DEFAULT_MAX_DISKS}"
  fi
  [ -n "${_ovr_sata_pcie_root}" ] && SYNO_SATA_PCIE_ROOT="${_ovr_sata_pcie_root}" || SYNO_SATA_PCIE_ROOT="${DEFAULT_SATA_PCIE_ROOT}"
  [ -n "${_ovr_enable_bootanim}" ] && ENABLE_BOOTANIM="${_ovr_enable_bootanim}"

  if [ -n "${_ovr_raw_bootloader_bin}" ]; then
    RAW_BOOTLOADER_BIN="${_ovr_raw_bootloader_bin}"
  elif [ -n "${RAW_BOOTLOADER_BIN:-}" ]; then
    RAW_BOOTLOADER_BIN="$(resolve_project_path "${RAW_BOOTLOADER_BIN}")"
  fi

  if [ -n "${VENDOR_LOADER_BIN:-}" ]; then
    VENDOR_LOADER_BIN="$(resolve_project_path "${VENDOR_LOADER_BIN}")"
  fi
  LOADER_BIN="${_ovr_loader_bin}"

  # Per-board shared kernel/uboot build dir, and per-model isolated PAT/image dirs.
  BOARD_BUILD_DIR="${BUILD_ROOT}/${BOARD_ID}"
  MODEL_BUILD_DIR="${BOARD_BUILD_DIR}/${DSM_MODEL_LOWER}"
  BOARD_OUT_DIR="${OUTPUT_ROOT}/${BOARD_ID}/${DSM_MODEL_LOWER}"

  KERNEL_SRC="${KERNEL_SRC:-${PROJECT_DIR}/linux-5.10.x}"
  KERNEL_BUILD="${KERNEL_BUILD:-${BOARD_BUILD_DIR}/kernel}"
  PAT_EXTRACT_DIR="${PAT_EXTRACT_DIR:-${MODEL_BUILD_DIR}/pat-extract}"
  PAT_RD_DIR="${PAT_RD_DIR:-${MODEL_BUILD_DIR}/pat-rd}"
  PATCHED_RD_DIR="${INITRD_ROOT:-${PATCHED_RD_DIR:-${MODEL_BUILD_DIR}/pat-rd-patched}}"
  PATCHED_RD_BIN="${PATCHED_RD_BIN:-${MODEL_BUILD_DIR}/rd.bin}"
  PATCHED_UINITRD="${PATCHED_UINITRD:-${MODEL_BUILD_DIR}/uInitrd}"
  BOOT_ROOT="${BOOT_ROOT:-${MODEL_BUILD_DIR}/boot-root}"
  FIRMWARE_DIR="${FIRMWARE_DIR:-${MODEL_BUILD_DIR}/firmware}"
  CHIP_DIR="${CHIP_DIR:-${PROJECT_DIR}/tools/rkbin/${SOC}}"
  JOBS="${JOBS:-$(nproc)}"

  export BOARD="${BOARD_ID}" BOARD_ID SOC BOARD_CONF
  export DSM_MODEL DSM_MODEL_LOWER SYNO_HW_VERSION ROOT_DEVICE
  export KERNEL_SRC KERNEL_BUILD KERNEL_DEFCONFIG DTB_NAME
  export UBOOT_MODE UBOOT_DEFCONFIG UBOOT_LOADER_PATTERN
  export NEED_UBOOT NEED_TRUST NEED_PARAMETER
  export VENDOR_LOADER_BIN RAW_BOOTLOADER_BIN LOADER_BIN
  export CONSOLE EARLYCON EXTRA_BOOTARGS EXTLINUX_LABEL
  export SATA_SLOT_MODE SYNO_MAX_DISKS SYNO_SATA_PCIE_ROOT ENABLE_BOOTANIM
  export BOOT_IMG_SIZE BOOT_START_SECTOR RAW_IMAGE_SIZE RAW_EXTRA_PARTS
  export BOARD_BUILD_DIR MODEL_BUILD_DIR BOARD_OUT_DIR DOWNLOAD_DIR
  export PAT_EXTRACT_DIR PAT_RD_DIR PATCHED_RD_DIR PATCHED_RD_BIN PATCHED_UINITRD
  export BOOT_ROOT FIRMWARE_DIR CHIP_DIR JOBS
}
