#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/board.sh
. "${SCRIPT_DIR}/lib/board.sh"

usage() {
  cat <<'EOF'
Usage:
  scripts/pack-image.sh [--repack-initrd]

Package boot.img, Rockchip update.img, and (when configured) raw eMMC disk image
from existing kernel, DTB, and uInitrd artifacts for the active board.

Options:
  --repack-initrd  repack PATCHED_RD_DIR into PATCHED_UINITRD before building boot.img
EOF
}

log() {
  printf '[pack:%s:%s] %s\n' "${BOARD_ID:-init}" "${DSM_MODEL_LOWER:-ds423}" "$*"
}

die() {
  printf '[pack:%s:%s] error: %s\n' "${BOARD_ID:-init}" "${DSM_MODEL_LOWER:-ds423}" "$*" >&2
  exit 1
}

REPACK_INITRD=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --repack-initrd) REPACK_INITRD=1 ;;
    -h|--help)       usage; exit 0 ;;
    *)               usage >&2; exit 2 ;;
  esac
  shift
done

load_board_profile

PACK_TOOL_DIR="${PROJECT_DIR}/tools/linux_pack"
RAW_PACK_SCRIPT="${PROJECT_DIR}/scripts/pack-raw-disk-img.sh"
UBOOT_STAGE_DIR="${BOARD_BUILD_DIR}/uboot"

SYNO_MAC1="${SYNO_MAC1:-}"
SYNO_SN="${SYNO_SN:-}"
SYNO_CUSTOM_SN="${SYNO_CUSTOM_SN:-${SYNO_SN}}"
SYNO_FW_VERSION="${SYNO_FW_VERSION:-M.115}"
SYNO_BOOT_LOGO="${SYNO_BOOT_LOGO:-${PROJECT_DIR}/assets/boot-logo/logo.bmp}"
SWIOTLB="${SWIOTLB:-32768}"
COHERENT_POOL="${COHERENT_POOL:-4M}"
OUTPUT_DATE="${OUTPUT_DATE:-$(date +%Y%m%d)}"

KERNEL_IMAGE="${KERNEL_BUILD}/arch/arm64/boot/Image"
KERNEL_DTB="${KERNEL_BUILD}/arch/arm64/boot/dts/rockchip/${DTB_NAME}"
BOOT_IMG="${BOARD_OUT_DIR}/boot.img"
UPDATE_OUT="${BOARD_OUT_DIR}/${UPDATE_BASENAME:-${BOARD_ID}-${DSM_MODEL_LOWER}-dsm-update_${OUTPUT_DATE}.img}"
RAW_UPDATE_OUT="${BOARD_OUT_DIR}/${RAW_UPDATE_BASENAME:-${BOARD_ID}-${DSM_MODEL_LOWER}-dsm-raw_${OUTPUT_DATE}.img}"
BOOTFILES_OUT="${BOARD_OUT_DIR}/${BOOTFILES_BASENAME:-${BOARD_ID}-${DSM_MODEL_LOWER}-dsm-bootfiles_${OUTPUT_DATE}.tar.gz}"

validate_syno_identity() {
  if [ -n "${SYNO_MAC1}" ]; then
    case "${SYNO_MAC1}" in
      *[!0-9a-fA-F]*) die "SYNO_MAC1 must be 12 hex chars without ':'" ;;
    esac
    [ "${#SYNO_MAC1}" -eq 12 ] || die "SYNO_MAC1 must be 12 hex chars without ':'"
  fi

  if [ -n "${SYNO_SN}" ] && { [ "${#SYNO_SN}" -gt 31 ] || [[ "${SYNO_SN}" =~ [[:space:]] ]]; }; then
    die "SYNO_SN must be 1-31 chars without whitespace"
  fi

  if [ -n "${SYNO_CUSTOM_SN}" ] && { [ "${#SYNO_CUSTOM_SN}" -gt 31 ] || [[ "${SYNO_CUSTOM_SN}" =~ [[:space:]] ]]; }; then
    die "SYNO_CUSTOM_SN must be 1-31 chars without whitespace"
  fi

  if [[ ! "${SYNO_FW_VERSION}" =~ ^M\.[0-9][0-9][0-9]$ ]]; then
    die "SYNO_FW_VERSION must match M.NNN"
  fi
}

check_artifact_meta() {
  local meta_file="$1"
  local label="$2"
  local meta_board="" meta_defconfig="" meta_model=""

  if [ -r "${meta_file}" ]; then
    meta_board="$(sed -n 's/^BOARD_ID=//p' "${meta_file}" | head -n 1)"
    if [ -n "${meta_board}" ] && [ "${meta_board}" != "${BOARD_ID}" ]; then
      die "${label} was built for '${meta_board}', not '${BOARD_ID}'; rebuild it for '${BOARD_ID}' first"
    fi

    if [ "${label}" = "kernel" ]; then
      meta_defconfig="$(sed -n 's/^KERNEL_DEFCONFIG=//p' "${meta_file}" | head -n 1)"
      if [ -n "${meta_defconfig}" ] && [ "${meta_defconfig}" != "${KERNEL_DEFCONFIG}" ]; then
        die "kernel config mismatch (${meta_defconfig} != ${KERNEL_DEFCONFIG}); run './build.sh -b ${BOARD_ID} kernel'"
      fi
    elif [ "${label}" = "initrd" ]; then
      meta_model="$(sed -n 's/^DSM_MODEL=//p' "${meta_file}" | head -n 1)"
      if [ -n "${meta_model}" ] && [ "${meta_model}" != "${DSM_MODEL}" ]; then
        die "initrd model mismatch (${meta_model} != ${DSM_MODEL}); run './build.sh -b ${BOARD_ID} -m ${DSM_MODEL_LOWER} pat'"
      fi
    fi
    return 0
  fi

  if [ "${label}" = "kernel" ] && [ -r "${KERNEL_BUILD}/.dsm-defconfig" ]; then
    read -r meta_defconfig < "${KERNEL_BUILD}/.dsm-defconfig" || true
    if [ -n "${meta_defconfig}" ] && [ "${meta_defconfig}" != "${KERNEL_DEFCONFIG}" ]; then
      die "kernel config mismatch (${meta_defconfig} != ${KERNEL_DEFCONFIG}); run './build.sh -b ${BOARD_ID} kernel'"
    fi
  fi
}

find_first_file() {
  local pattern="$1"
  local file
  for file in ${pattern}; do
    if [ -f "${file}" ]; then
      printf '%s\n' "${file}"
      return 0
    fi
  done
  return 1
}

resolve_bootloader_artifacts() {
  if [ -z "${LOADER_BIN}" ]; then
    if [ "${UBOOT_MODE}" = "vendor" ] && [ -n "${VENDOR_LOADER_BIN}" ] && [ -f "${VENDOR_LOADER_BIN}" ]; then
      LOADER_BIN="${VENDOR_LOADER_BIN}"
    elif [ -f "${UBOOT_STAGE_DIR}/MiniLoaderAll.bin" ]; then
      LOADER_BIN="${UBOOT_STAGE_DIR}/MiniLoaderAll.bin"
    else
      LOADER_BIN="$(find_first_file "${PROJECT_DIR}/u-boot/${UBOOT_LOADER_PATTERN}" || true)"
    fi
  fi

  UBOOT_IMG_SRC=""
  if [ "${NEED_UBOOT}" -eq 1 ]; then
    if [ -f "${UBOOT_STAGE_DIR}/uboot.img" ]; then
      UBOOT_IMG_SRC="${UBOOT_STAGE_DIR}/uboot.img"
    else
      UBOOT_IMG_SRC="${PROJECT_DIR}/u-boot/uboot.img"
    fi
  fi

  TRUST_IMG_SRC=""
  if [ "${NEED_TRUST}" -eq 1 ]; then
    if [ -f "${UBOOT_STAGE_DIR}/trust.img" ]; then
      TRUST_IMG_SRC="${UBOOT_STAGE_DIR}/trust.img"
    else
      TRUST_IMG_SRC="${PROJECT_DIR}/u-boot/trust.img"
    fi
  fi
}

check_parameter_boot_size() {
  local param_file="$1"
  local boot_img_bytes="$2"
  local size_hex part_bytes

  size_hex="$(sed -n 's/.*\(0x[0-9a-fA-F]\+\)@0x[0-9a-fA-F]\+(boot[:)].*/\1/p' "${param_file}" | head -n 1)"
  [ -n "${size_hex}" ] || return 0

  part_bytes="$((size_hex * 512))"
  if [ "${boot_img_bytes}" -gt "${part_bytes}" ]; then
    die "BOOT_IMG_SIZE (${BOOT_IMG_SIZE} = ${boot_img_bytes}B) exceeds boot partition in ${param_file} (${part_bytes}B)"
  fi
}

check_boot_root_fits() {
  local boot_img_bytes="$1"
  local payload_bytes fat_overhead_bytes

  payload_bytes="$(du -sb "${BOOT_ROOT}" | awk '{print $1}')"
  # Reserve 2 MiB for FAT32 structures and cluster slack.
  fat_overhead_bytes=$((2 * 1024 * 1024))
  if [ $((payload_bytes + fat_overhead_bytes)) -gt "${boot_img_bytes}" ]; then
    die "boot payload ($((payload_bytes / 1024 / 1024)) MiB + FAT32 overhead) exceeds BOOT_IMG_SIZE=${BOOT_IMG_SIZE}; increase BOOT_IMG_SIZE and partition size"
  fi
  log "boot payload size: $((payload_bytes / 1024)) KiB / $((boot_img_bytes / 1024)) KiB (${BOOT_IMG_SIZE})"
}

need_cmd mkfs.vfat
need_cmd mcopy
need_cmd dd
need_cmd truncate
need_cmd xxd

validate_syno_identity
resolve_bootloader_artifacts

if [ "${REPACK_INITRD}" -eq 1 ]; then
  need_cmd cpio
  need_cmd xz
  need_file "${PATCHED_RD_DIR}/linuxrc.syno" "run './build.sh -b ${BOARD_ID} pat' first"
  log "repacking uInitrd from ${PATCHED_RD_DIR}"
  mkdir -p "$(dirname "${PATCHED_UINITRD}")"
  rm -f "${PATCHED_UINITRD}"
  (
    cd "${PATCHED_RD_DIR}"
    find . -print | cpio -o -H newc -R 0:0 --quiet | xz --format=lzma -9 > "${PATCHED_UINITRD}"
  )
fi

check_artifact_meta "${KERNEL_BUILD}/.dsm-meta" "kernel"
if [ -r "$(dirname "${PATCHED_UINITRD}")/.initrd-meta" ]; then
  check_artifact_meta "$(dirname "${PATCHED_UINITRD}")/.initrd-meta" "initrd"
else
  check_artifact_meta "${MODEL_BUILD_DIR}/.initrd-meta" "initrd"
fi

need_file "${CHIP_DIR}/package-file-dsm"
if [ "${NEED_PARAMETER}" -eq 1 ]; then
  need_file "${CHIP_DIR}/parameter-dsm.txt"
fi
[ -n "${LOADER_BIN}" ] || die "MiniLoaderAll.bin not found; run './build.sh -b ${BOARD_ID} uboot' first or set LOADER_BIN"
need_file "${LOADER_BIN}" "run './build.sh -b ${BOARD_ID} uboot' first or set LOADER_BIN"
if [ "${NEED_UBOOT}" -eq 1 ]; then
  need_file "${UBOOT_IMG_SRC}" "run './build.sh -b ${BOARD_ID} uboot' first"
fi
if [ "${NEED_TRUST}" -eq 1 ]; then
  need_file "${TRUST_IMG_SRC}" "run './build.sh -b ${BOARD_ID} uboot' first"
fi
need_file "${PACK_TOOL_DIR}/afptool" "missing local Rockchip pack tool"
need_file "${PACK_TOOL_DIR}/rkImageMaker" "missing local Rockchip pack tool"
need_file "${KERNEL_IMAGE}" "run './build.sh -b ${BOARD_ID} kernel' first"
need_file "${KERNEL_DTB}" "run './build.sh -b ${BOARD_ID} kernel' first"
need_file "${PATCHED_UINITRD}" "run './build.sh -b ${BOARD_ID} pat' first"
if [ -n "${SYNO_BOOT_LOGO}" ]; then
  need_file "${SYNO_BOOT_LOGO}" "SYNO_BOOT_LOGO file not found"
fi

BOOT_IMG_BYTES="$(parse_size_bytes "${BOOT_IMG_SIZE}")"
if [ "${NEED_PARAMETER}" -eq 1 ]; then
  check_parameter_boot_size "${CHIP_DIR}/parameter-dsm.txt" "${BOOT_IMG_BYTES}"
fi

log "preparing DSM boot tree in ${BOOT_ROOT}"
rm -rf "${BOOT_ROOT}"
mkdir -p "${BOOT_ROOT}/boot/extlinux" "${BOOT_ROOT}/extlinux" "${BOARD_OUT_DIR}"
install -D -m 0644 "${PATCHED_UINITRD}" "${BOOT_ROOT}/boot/uInitrd"
install -D -m 0755 "${KERNEL_IMAGE}" "${BOOT_ROOT}/boot/Image"
install -D -m 0644 "${KERNEL_DTB}" "${BOOT_ROOT}/boot/${DTB_NAME}"
if [ -n "${SYNO_BOOT_LOGO}" ]; then
  install -D -m 0644 "${SYNO_BOOT_LOGO}" "${BOOT_ROOT}/logo.bmp"
fi

BOOTARGS=(
  root="${ROOT_DEVICE}"
  netif_num=1
  syno_hw_version="${SYNO_HW_VERSION}"
  syno_fw_version="${SYNO_FW_VERSION}"
  uio_pdrv_genirq.of_id=generic-uio
  vender_format_version=2
  vendor_format_version=2
  console="${CONSOLE}"
  earlycon="${EARLYCON}"
  fw_devlink=permissive
  swiotlb="${SWIOTLB}"
  coherent_pool="${COHERENT_POOL}"
)

if [ -n "${EXTRA_BOOTARGS:-}" ]; then
  # shellcheck disable=SC2206
  EXTRA_BOOTARGS_ARRAY=(${EXTRA_BOOTARGS})
  BOOTARGS+=("${EXTRA_BOOTARGS_ARRAY[@]}")
fi
if [ -n "${SYNO_MAC1}" ]; then
  BOOTARGS+=(mac1="${SYNO_MAC1}")
fi
if [ -n "${SYNO_SN}" ]; then
  BOOTARGS+=(sn="${SYNO_SN}")
fi
if [ -n "${SYNO_CUSTOM_SN}" ]; then
  BOOTARGS+=(custom_sn="${SYNO_CUSTOM_SN}")
fi
if [ -n "${DEBUG_BOOTARGS:-}" ]; then
  # shellcheck disable=SC2206
  DEBUG_BOOTARGS_ARRAY=(${DEBUG_BOOTARGS})
  BOOTARGS+=("${DEBUG_BOOTARGS_ARRAY[@]}")
fi

{
  cat <<EOF
label ${EXTLINUX_LABEL}
  kernel /boot/Image
  initrd /boot/uInitrd
  fdt /boot/${DTB_NAME}
EOF
  printf '  append'
  printf ' %s' "${BOOTARGS[@]}"
  printf '\n'
} > "${BOOT_ROOT}/boot/extlinux/extlinux.conf"
cp -f "${BOOT_ROOT}/boot/extlinux/extlinux.conf" "${BOOT_ROOT}/extlinux/extlinux.conf"

check_boot_root_fits "${BOOT_IMG_BYTES}"

log "packing extlinux bootfiles tarball"
tar -C "${BOOT_ROOT}" -czf "${BOOTFILES_OUT}" .
ln -sfn "$(basename "${BOOTFILES_OUT}")" "${BOARD_OUT_DIR}/bootfiles.tar.gz"
log "done: ${BOOTFILES_OUT}"

FAT_BITS=32
if [ "${BOOT_IMG_BYTES}" -lt $((64 * 1024 * 1024)) ]; then
  # FAT32 requires >= 65525 clusters (~33 MiB+); smaller images must use FAT16
  # so mkfs.vfat, mtools >= 4.0.33, and U-Boot all agree on the filesystem type.
  FAT_BITS=16
fi

log "building FAT${FAT_BITS} boot image (${BOOT_IMG_SIZE})"
rm -f "${BOOT_IMG}"
truncate -s "${BOOT_IMG_SIZE}" "${BOOT_IMG}"
mkfs.vfat -F "${FAT_BITS}" -n DSMBOOT "${BOOT_IMG}" >/dev/null
MTOOLS_SKIP_CHECK=1 mcopy -i "${BOOT_IMG}" -s "${BOOT_ROOT}"/* ::/

log "preparing Rockchip firmware staging dir"
rm -rf "${FIRMWARE_DIR}"
mkdir -p "${FIRMWARE_DIR}"
ln -rsf "${LOADER_BIN}" "${FIRMWARE_DIR}/MiniLoaderAll.bin"
if [ "${NEED_UBOOT}" -eq 1 ]; then
  ln -rsf "${UBOOT_IMG_SRC}" "${FIRMWARE_DIR}/uboot.img"
fi
if [ "${NEED_TRUST}" -eq 1 ]; then
  ln -rsf "${TRUST_IMG_SRC}" "${FIRMWARE_DIR}/trust.img"
fi
if [ "${NEED_PARAMETER}" -eq 1 ]; then
  ln -rsf "${CHIP_DIR}/parameter-dsm.txt" "${FIRMWARE_DIR}/parameter.txt"
fi
ln -rsf "${BOOT_IMG}" "${FIRMWARE_DIR}/boot.img"

log "packing Rockchip update.img"
(
  cd "${FIRMWARE_DIR}"
  ln -rsf "${CHIP_DIR}/package-file-dsm" package-file
  TAG="RK$(dd if=MiniLoaderAll.bin bs=1 skip=21 count=4 status=none | xxd -p -c 4 | xxd -r -p | rev)"
  "${PACK_TOOL_DIR}/afptool" -pack ./ update.raw.img
  "${PACK_TOOL_DIR}/rkImageMaker" -"${TAG}" MiniLoaderAll.bin update.raw.img update.img -os_type:androidos
)

need_file "${FIRMWARE_DIR}/update.img" "Rockchip update image pack failed"
cp -f "${FIRMWARE_DIR}/update.img" "${UPDATE_OUT}"
ln -sfn "$(basename "${UPDATE_OUT}")" "${BOARD_OUT_DIR}/update.img"
log "done: ${UPDATE_OUT}"

if [ -n "${RAW_BOOTLOADER_BIN:-}" ] && [ -r "${RAW_BOOTLOADER_BIN}" ]; then
  log "packing raw disk image"
  BOOT_START_SECTOR="${BOOT_START_SECTOR}" \
  BOOT_PART_SIZE="${BOOT_IMG_SIZE}" \
  RAW_IMAGE_SIZE="${RAW_IMAGE_SIZE}" \
  EXTRA_PARTS="${RAW_EXTRA_PARTS}" \
  "${RAW_PACK_SCRIPT}" "${RAW_BOOTLOADER_BIN}" "${BOOT_IMG}" "${RAW_UPDATE_OUT}" >/dev/null
  ln -sfn "$(basename "${RAW_UPDATE_OUT}")" "${BOARD_OUT_DIR}/raw.img"
  log "done: ${RAW_UPDATE_OUT}"
  log "gzip: ${RAW_UPDATE_OUT}.gz"
elif [ -n "${RAW_BOOTLOADER_BIN:-}" ]; then
  log "skip raw disk image: ${RAW_BOOTLOADER_BIN} is missing"
fi
