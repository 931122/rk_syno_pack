#!/usr/bin/env bash
set -euo pipefail

COMMON_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/board.sh
. "${COMMON_SCRIPT_DIR}/lib/board.sh"

# Load board profile when not already loaded by caller.
if [ -z "${BOARD_CONF:-}" ]; then
  load_board_profile
fi

WORK_DIR="${MODEL_BUILD_DIR}"
BIN_DIR="${PROJECT_DIR}/tools"
PATCH_ROOT_DIR="${PROJECT_DIR}/patches"
SYNOXTRACT_DIR="${PROJECT_DIR}/tools/SynoXtract"
SYNOXTRACT_BIN="${SYNOXTRACT_DIR}/synoxtract"
SYNO_HDDMON_KO="${SYNO_HDDMON_KO:-${KERNEL_BUILD}/drivers/hwmon/syno_hddmon.ko}"

pat_url_for() {
  local ver="${1:-7.4.1}"
  local model="${DSM_MODEL:-DS423}"
  case "${ver}" in
    7.3|7.3.2|86009)
      printf 'https://global.synologydownload.com/download/DSM/release/7.3.2/86009/DSM_%s_86009.pat\n' "${model}"
      ;;
    7.4|90075)
      printf 'https://global.synologydownload.com/download/DSM/release/7.4/90075/DSM_%s_90075.pat\n' "${model}"
      ;;
    7.4.1|90080)
      printf 'https://global.synologydownload.com/download/DSM/release/7.4.1/90080/DSM_%s_90080.pat\n' "${model}"
      ;;
    http://*|https://*)
      printf '%s\n' "${ver}"
      ;;
    *)
      printf '[pat] error: unknown DSM PAT version: %s\n' "${ver}" >&2
      exit 1
      ;;
  esac
}

# Prefer shared build/downloads/, while reusing legacy build/<name>.pat if present.
default_pat_file_for_url() {
  local url="$1"
  local base legacy_path shared_path

  base="$(basename "${url}")"
  legacy_path="${BUILD_ROOT}/${base}"
  shared_path="${DOWNLOAD_DIR}/${base}"

  if [ -f "${shared_path}" ]; then
    printf '%s\n' "${shared_path}"
  elif [ -f "${legacy_path}" ]; then
    printf '%s\n' "${legacy_path}"
  else
    printf '%s\n' "${shared_path}"
  fi
}

DSM_PAT_VERSION_DEFAULT="${DSM_PAT_VERSION:-7.4.1}"
PAT_URL_DEFAULT="$(pat_url_for "${DSM_PAT_VERSION_DEFAULT}")"
PAT_FILE_DEFAULT="$(default_pat_file_for_url "${PAT_URL_DEFAULT}")"
PATCHED_BOOT_DIR="${MODEL_BUILD_DIR}"

FALLBACK_PAT_DIR_DEFAULT=""
FALLBACK_RD_DIR_DEFAULT=""

msg() {
  printf '[pat:%s:%s] %s\n' "${BOARD_ID}" "${DSM_MODEL_LOWER}" "$*"
}

die() {
  printf '[pat:%s:%s] error: %s\n' "${BOARD_ID}" "${DSM_MODEL_LOWER}" "$*" >&2
  exit 1
}

ensure_synoxtract() {
  if [ -x "${SYNOXTRACT_BIN}" ]; then
    return 0
  fi
  need_file "${SYNOXTRACT_DIR}/main.cpp" "run 'git submodule update --init --recursive'"
  need_cmd g++
  msg "building SynoXtract CLI from ${SYNOXTRACT_DIR}/main.cpp"
  g++ -O2 -std=c++17 "${SYNOXTRACT_DIR}/main.cpp" -lsodium -o "${SYNOXTRACT_BIN}"
}

abs_path() {
  local path="$1"
  local dir base

  case "${path}" in
    /*) printf '%s\n' "${path}" ;;
    *)
      dir="$(dirname "${path}")"
      base="$(basename "${path}")"
      printf '%s/%s\n' "$(cd "${dir}" && pwd)" "${base}"
      ;;
  esac
}

decompress_lzma() {
  if command -v lzma >/dev/null 2>&1; then
    lzma -dc
  else
    xz --format=lzma -dc
  fi
}

compress_lzma() {
  if command -v xz >/dev/null 2>&1; then
    xz --format=lzma -9
  else
    lzma -9 -c
  fi
}

copy_initrd_root() {
  local src_dir="$1"
  local dst_dir="$2"

  [ -d "${src_dir}" ] || die "initrd source dir not found: ${src_dir}"

  if [ "$(cd "${src_dir}" && pwd)" = "$(mkdir -p "${dst_dir}" && cd "${dst_dir}" && pwd)" ]; then
    return 0
  fi

  rm -rf "${dst_dir}"
  mkdir -p "${dst_dir}"
  (
    cd "${src_dir}"
    tar -cf - .
  ) | (
    cd "${dst_dir}"
    tar -xf -
  )
}

unpack_initrd_file() {
  local initrd_file
  local dst_dir="$2"

  initrd_file="$(abs_path "$1")"

  need_file "${initrd_file}"
  rm -rf "${dst_dir}"
  mkdir -p "${dst_dir}"

  msg "unpacking initrd file: ${initrd_file}"
  (
    cd "${dst_dir}"
    decompress_lzma <"${initrd_file}" | cpio -idm --quiet
  )
  [ -f "${dst_dir}/linuxrc.syno.impl" ] || die "failed to unpack initrd file: ${initrd_file}"
  chmod u+r "${dst_dir}/etc/shadow" "${dst_dir}/etc.defaults/shadow" 2>/dev/null || true
}

repack_initrd_file() {
  local src_dir="$1"
  local initrd_file

  initrd_file="$(abs_path "$2")"

  [ -d "${src_dir}" ] || die "initrd root dir not found: ${src_dir}"
  mkdir -p "$(dirname "${initrd_file}")"

  msg "repacking initrd file: ${initrd_file}"
  rm -f "${initrd_file}"
  (
    cd "${src_dir}"
    find . -print | cpio -o -H newc -R root:root --quiet | compress_lzma >"${initrd_file}"
  )
}

prepare_dirs() {
  mkdir -p "${DOWNLOAD_DIR}" "${BOARD_BUILD_DIR}" "${MODEL_BUILD_DIR}" "${PAT_EXTRACT_DIR}" \
    "${PAT_RD_DIR}" "${PATCHED_RD_DIR}" "${PATCHED_BOOT_DIR}"
}

apply_patch_series() {
  local patch_file found=0

  shopt -s nullglob
  for patch_file in "${PATCH_ROOT_DIR}"/[0-9][0-9][0-9][0-9]-*.patch; do
    found=1
    msg "applying patch $(basename "${patch_file}")"
    patch -p0 <"${patch_file}"
  done
  shopt -u nullglob

  if [ "${found}" -eq 0 ]; then
    msg "no patch files found in ${PATCH_ROOT_DIR}, skipping patch series"
  fi
}

read_version_key() {
  local key="$1"
  local file="$2"

  sed -n "s/^${key}=\"\\([^\"]*\\)\".*/\\1/p" "${file}"
}

validate_max_disks() {
  local max_disks="$1"
  case "${max_disks}" in
    ''|*[!0-9]*) die "SYNO_MAX_DISKS must be a positive integer" ;;
  esac
  [ "${max_disks}" -gt 0 ] || die "SYNO_MAX_DISKS must be greater than zero"
}

patch_model_dtb_rk3566_sata_slots() {
  local max_disks="${SYNO_MAX_DISKS:-6}"
  local model_dtb slot port_hex slot_node ahci_node rtk_ahci_node actual

  validate_max_disks "${max_disks}"

  msg "patching initrd model.dtb direct SATA slots 1-${max_disks}"
  for model_dtb in \
    "${PATCHED_RD_DIR}/etc/model.dtb" \
    "${PATCHED_RD_DIR}/etc.defaults/model.dtb"; do
    need_file "${model_dtb}"

    for ((slot = 1; slot <= max_disks; slot++)); do
      printf -v port_hex '%x' "$((slot - 1))"
      slot_node="/internal_slot@${slot}"
      ahci_node="${slot_node}/ahci"
      rtk_ahci_node="${slot_node}/rtk_ahci"

      fdtput -cp "${model_dtb}" "${ahci_node}"
      fdtput -cp "${model_dtb}" "${rtk_ahci_node}"
      fdtput -t s "${model_dtb}" "${slot_node}" protocol_type sata
      # Ensure expanded slots (e.g. 5..6 on DS423) carry led_type so scemd does
      # not warn "Fail to get fdt property of led_type" on boot.
      if ! fdtget "${model_dtb}" "${slot_node}" led_type >/dev/null 2>&1; then
        fdtput -t s "${model_dtb}" "${slot_node}" led_type trig_disk_syno
      fi
      fdtput -t x "${model_dtb}" "${ahci_node}" ata_port "${port_hex}"
      fdtput -t x "${model_dtb}" "${rtk_ahci_node}" ata_port "${port_hex}"
      # Keep empty pcie_root property so userspace libsynosata matches platform
      # direct AHCI without spamming "Fail to get fdt property of pcie_root".
      fdtput -t s "${model_dtb}" "${ahci_node}" pcie_root ""

      actual="$(fdtget -t s "${model_dtb}" "${ahci_node}" pcie_root 2>/dev/null || echo "__MISSING__")"
      [ "${actual}" = "" ] || \
        die "failed to set empty ${ahci_node}/pcie_root in ${model_dtb}: got '${actual}'"
      actual="$(fdtget -t x "${model_dtb}" "${ahci_node}" ata_port)"
      [ "${actual}" = "${port_hex}" ] || \
        die "failed to patch ${ahci_node}/ata_port in ${model_dtb}: expected ${port_hex}, got ${actual}"
      actual="$(fdtget -t x "${model_dtb}" "${rtk_ahci_node}" ata_port)"
      [ "${actual}" = "${port_hex}" ] || \
        die "failed to patch ${rtk_ahci_node}/ata_port in ${model_dtb}: expected ${port_hex}, got ${actual}"
    done
  done
}

patch_model_dtb_sata_pcie_root() {
  local pcie_root="${SYNO_SATA_PCIE_ROOT:-0000:00:00.0,00.0}"
  local max_disks="${SYNO_MAX_DISKS:-6}"
  local model_dtb slot port_hex slot_node ahci_node actual

  [ -n "${pcie_root}" ] || die "SYNO_SATA_PCIE_ROOT must not be empty"
  case "${pcie_root}" in
    *[[:space:]]*) die "SYNO_SATA_PCIE_ROOT must not contain whitespace" ;;
  esac
  validate_max_disks "${max_disks}"

  msg "patching initrd model.dtb PCIe SATA slots 1-${max_disks} to ${pcie_root}"
  for model_dtb in \
    "${PATCHED_RD_DIR}/etc/model.dtb" \
    "${PATCHED_RD_DIR}/etc.defaults/model.dtb"; do
    need_file "${model_dtb}"

    for ((slot = 1; slot <= max_disks; slot++)); do
      printf -v port_hex '%x' "$((slot - 1))"
      slot_node="/internal_slot@${slot}"
      ahci_node="${slot_node}/ahci"

      fdtput -cp "${model_dtb}" "${ahci_node}"
      fdtput -t s "${model_dtb}" "${slot_node}" protocol_type sata
      fdtput -t s "${model_dtb}" "${ahci_node}" pcie_root "${pcie_root}"
      fdtput -t x "${model_dtb}" "${ahci_node}" ata_port "${port_hex}"

      actual="$(fdtget -t s "${model_dtb}" "${ahci_node}" pcie_root)"
      [ "${actual}" = "${pcie_root}" ] || \
        die "failed to patch ${ahci_node}/pcie_root in ${model_dtb}: got ${actual}"
      actual="$(fdtget -t x "${model_dtb}" "${ahci_node}" ata_port)"
      [ "${actual}" = "${port_hex}" ] || \
        die "failed to patch ${ahci_node}/ata_port in ${model_dtb}: expected ${port_hex}, got ${actual}"
    done
  done
}

patch_model_dtb_sata_slots() {
  case "${SATA_SLOT_MODE:-pcie}" in
    rk3566_direct)
      patch_model_dtb_rk3566_sata_slots
      ;;
    pcie)
      patch_model_dtb_sata_pcie_root
      ;;
    *)
      die "unsupported SATA_SLOT_MODE: ${SATA_SLOT_MODE}"
      ;;
  esac
}

set_synoinfo_kv() {
  local synoinfo="$1"
  local key="$2"
  local value="$3"

  if grep -q "^${key}=" "${synoinfo}"; then
    sed -i "s|^${key}=.*|${key}=\"${value}\"|" "${synoinfo}"
  else
    printf '%s="%s"\n' "${key}" "${value}" >>"${synoinfo}"
  fi
}

patch_synoinfo_disk_count() {
  local max_disks="${SYNO_MAX_DISKS:-6}"
  local synoinfo

  validate_max_disks "${max_disks}"

  msg "patching initrd synoinfo disk count to ${max_disks}"
  for synoinfo in \
    "${PATCHED_RD_DIR}/etc/synoinfo.conf" \
    "${PATCHED_RD_DIR}/etc.defaults/synoinfo.conf"; do
    need_file "${synoinfo}"
    set_synoinfo_kv "${synoinfo}" maxdisks "${max_disks}"
    if grep -q '^max_sys_raid_disks=' "${synoinfo}" || grep -q '^supportraid="yes"' "${synoinfo}"; then
      set_synoinfo_kv "${synoinfo}" max_sys_raid_disks "${max_disks}"
    fi
  done
}

extract_pat() {
  local pat_file="$1"
  local fallback_pat_dir="${2:-${FALLBACK_PAT_DIR_DEFAULT}}"
  local fallback_rd_dir="${3:-${FALLBACK_RD_DIR_DEFAULT}}"

  rm -rf "${PAT_EXTRACT_DIR}" "${PAT_RD_DIR}"
  mkdir -p "${PAT_EXTRACT_DIR}" "${PAT_RD_DIR}"

  ensure_synoxtract
  msg "extracting pat: ${pat_file}"
  [ -x "${SYNOXTRACT_BIN}" ] || die "missing SynoXtract binary: ${SYNOXTRACT_BIN}"
  if ! "${SYNOXTRACT_BIN}" -i "${pat_file}" -d "${PAT_EXTRACT_DIR}"; then
    msg "SynoXtract returned non-zero, trying fallback pat directory"
  fi

  if [ ! -f "${PAT_EXTRACT_DIR}/rd.bin" ] || [ ! -f "${PAT_EXTRACT_DIR}/zImage" ]; then
    [ -n "${fallback_pat_dir}" ] || die "extractor did not produce rd.bin/zImage; set FALLBACK_PAT_DIR or pass fallback pat dir"
    [ -d "${fallback_pat_dir}" ] || die "fallback pat dir not found: ${fallback_pat_dir}"
    [ -f "${fallback_pat_dir}/rd.bin" ] || die "fallback rd.bin not found: ${fallback_pat_dir}/rd.bin"
    [ -f "${fallback_pat_dir}/zImage" ] || die "fallback zImage not found: ${fallback_pat_dir}/zImage"
    msg "using fallback extracted pat dir: ${fallback_pat_dir}"
    cp -r "${fallback_pat_dir}/." "${PAT_EXTRACT_DIR}/"
  fi

  if [ -n "${fallback_rd_dir}" ] && [ -d "${fallback_rd_dir}" ] && [ -f "${fallback_rd_dir}/linuxrc.syno.impl" ]; then
    msg "using fallback extracted rd root: ${fallback_rd_dir}"
    copy_initrd_root "${fallback_rd_dir}" "${PAT_RD_DIR}"
  else
    msg "extracting rd.bin"
    (
      cd "${PAT_RD_DIR}"
      decompress_lzma <"${PAT_EXTRACT_DIR}/rd.bin" 2>/dev/null | cpio -idm --quiet 2>/dev/null || true
    )
    [ -f "${PAT_RD_DIR}/linuxrc.syno.impl" ] || die "failed to unpack rd.bin"
  fi

  chmod u+r "${PAT_RD_DIR}/etc/shadow" "${PAT_RD_DIR}/etc.defaults/shadow" 2>/dev/null || true
}

write_initrd_meta() {
  local meta_file="$1"
  cat > "${meta_file}" <<EOF
BOARD_ID=${BOARD_ID}
SOC=${SOC}
DSM_MODEL=${DSM_MODEL}
ROOT_DEVICE=${ROOT_DEVICE}
SATA_SLOT_MODE=${SATA_SLOT_MODE}
SYNO_MAX_DISKS=${SYNO_MAX_DISKS}
ENABLE_BOOTANIM=${ENABLE_BOOTANIM}
DSM_PAT_VERSION=${DSM_PAT_VERSION_DEFAULT}
EOF
}

stage_rk_extra_modules() {
  local install_extra="${INSTALL_RK_EXTRA_MODULES:-1}"
  local out_dir="${PATCHED_RD_DIR}/usr/lib/rk-extra-modules"
  local tmp_dir="${WORK_DIR}/rk-extra-modules-stage"
  local strip_bin=""
  local count=0
  local rel src base

  [ "${install_extra}" = "1" ] || {
    msg "skipping Rockchip extra kernel modules staging"
    return 0
  }

  if [ ! -f "${KERNEL_BUILD}/modules.builtin" ] && [ ! -f "${KERNEL_BUILD}/modules.order" ]; then
    msg "kernel modules metadata not found in ${KERNEL_BUILD}, skipping extra modules"
    return 0
  fi

  if [ -n "${CROSS_COMPILE:-}" ] && command -v "${CROSS_COMPILE}strip" >/dev/null 2>&1; then
    strip_bin="${CROSS_COMPILE}strip"
  elif command -v aarch64-linux-gnu-strip >/dev/null 2>&1; then
    strip_bin="aarch64-linux-gnu-strip"
  fi

  rm -rf "${tmp_dir}" "${out_dir}"
  mkdir -p "${tmp_dir}" "${out_dir}"

  if [ -f "${KERNEL_BUILD}/modules.order" ]; then
    while IFS= read -r rel; do
      [ -n "${rel}" ] || continue
      base="$(basename "${rel}")"
      case "${base}" in
        wireguard.ko|\
        nf_tables.ko|nft_*.ko|nf_flow_table*.ko|nf_tproxy_*.ko|nf_socket_*.ko|\
        nf_reject_*.ko|nf_conncount.ko|nf_synproxy_core.ko|nf_dup_netdev.ko|\
        nf_log_*.ko|nfnetlink_log.ko|\
        xt_TPROXY.ko|xt_socket.ko|xt_comment.ko|xt_connmark.ko|xt_connbytes.ko|\
        xt_connlimit.ko|xt_dscp.ko|xt_DSCP.ko|xt_hashlimit.ko|xt_length.ko|\
        xt_owner.ko|xt_pkttype.ko|xt_statistic.ko|xt_tcpmss.ko|xt_time.ko|\
        xt_CHECKSUM.ko|xt_NFLOG.ko|\
        ipt_REJECT.ko|iptable_raw.ko|ip6table_nat.ko|ip6table_raw.ko|ip6t_REJECT.ko|\
        ip_set_*.ko)
          src="${KERNEL_BUILD}/${rel}"
          if [ -f "${src}" ]; then
            cp -f "${src}" "${tmp_dir}/${base}"
            if [ -n "${strip_bin}" ]; then
              "${strip_bin}" --strip-unneeded "${tmp_dir}/${base}" 2>/dev/null || true
            fi
            chmod 0644 "${tmp_dir}/${base}"
            count=$((count + 1))
          fi
          ;;
      esac
    done < "${KERNEL_BUILD}/modules.order"
  fi

  if [ -f "${KERNEL_BUILD}/modules.builtin" ]; then
    install -m 0644 "${KERNEL_BUILD}/modules.builtin" "${out_dir}/modules.builtin"
  fi

  if [ "${count}" -gt 0 ]; then
    tar -C "${tmp_dir}" --owner=0 --group=0 -czf "${out_dir}/modules.tar.gz" .
    msg "staged ${count} extra kernel modules into initrd ($(du -h "${out_dir}/modules.tar.gz" | awk '{print $1}'))"
  else
    msg "no extra Netfilter/WireGuard .ko modules matched in ${KERNEL_BUILD}"
  fi

  if [ -f "${out_dir}/modules.tar.gz" ] || [ -f "${out_dir}/modules.builtin" ]; then
    {
      [ -f "${out_dir}/modules.tar.gz" ] && sha256sum "${out_dir}/modules.tar.gz" | awk '{print $1}'
      [ -f "${out_dir}/modules.builtin" ] && sha256sum "${out_dir}/modules.builtin" | awk '{print $1}'
    } | sha256sum | awk '{print $1}' > "${out_dir}/stamp"
    chmod 0644 "${out_dir}/stamp"
  fi

  rm -rf "${tmp_dir}"
}

patch_initrd_root() {
  local src_dir="${1:-${PAT_RD_DIR}}"
  local dst_dir="${2:-${PATCHED_RD_DIR}}"
  local install_syno_hddmon="${INSTALL_SYNO_HDDMON:-1}"

  copy_initrd_root "${src_dir}" "${dst_dir}"
  PATCHED_RD_DIR="${dst_dir}"
  chmod u+r "${PATCHED_RD_DIR}/etc/shadow" "${PATCHED_RD_DIR}/etc.defaults/shadow" 2>/dev/null || true

  (
    cd "${PATCHED_RD_DIR}"
    apply_patch_series
  )

  patch_model_dtb_sata_slots
  patch_synoinfo_disk_count
  ENABLE_BOOTANIM="${ENABLE_BOOTANIM}" SOC="${SOC}" \
    "${PATCH_ROOT_DIR}/0000-rk-initrd-fixes.sh" "${PATCHED_RD_DIR}"

  if [ "${install_syno_hddmon}" = 1 ]; then
    need_file "${SYNO_HDDMON_KO}" "run './build.sh -b ${BOARD_ID} kernel' first or set INSTALL_SYNO_HDDMON=0"
    msg "replacing syno_hddmon.ko from ${SYNO_HDDMON_KO}"
    install -m 0644 "${SYNO_HDDMON_KO}" \
      "${PATCHED_RD_DIR}/usr/lib/modules/syno_hddmon.ko"
  else
    msg "skipping syno_hddmon.ko replacement"
  fi
  stage_rk_extra_modules
  msg "keeping factory synobios.ko"
}

apply_patches() {
  patch_initrd_root "${PAT_RD_DIR}" "${PATCHED_RD_DIR}"
}

repack_rd() {
  repack_initrd_file "${PATCHED_RD_DIR}" "${PATCHED_RD_BIN}"
}
