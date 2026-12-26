#!/bin/sh
# Persist Rockchip DSM IRQ affinity, dynamic multi-core RPS/XPS, USB3/2.5G NIC &
# TUN preloads, SSD/NVMe queue/readahead/LPM tuning, sysctl, SSH lastlog fix,
# and Surveillance Station HEVC snapshot symlink self-healing.
# NOTE:
#  - Do NOT run `ethtool -G` on RK3566/RK3568 5.10 stmmac (triggers kernel panic on live ring resize).
#  - Keep SATA LPM at `max_performance` to avoid DIPM link-down compatibility issues on SSDs.

set_irq_cpu() {
  pat="$1"
  cpu="$2"
  for irq in $(awk -v p="$pat" '$0 ~ p { sub(/:$/, "", $1); print $1 }' /proc/interrupts 2>/dev/null); do
    [ -w "/proc/irq/$irq/smp_affinity_list" ] && echo "$cpu" > "/proc/irq/$irq/smp_affinity_list" 2>/dev/null || true
  done
}

heal_hevc_snapshot_link() {
  # Only act when user has deployed HEVC-capable FFmpeg 3.4 under CodecPack/pack
  cp_target="$(readlink -f /var/packages/CodecPack/target 2>/dev/null || true)"
  [ -n "$cp_target" ] && [ -d "$cp_target/pack/lib/ffmpeg33-for-surveillance" ] || return 0
  cp_ff="$cp_target/pack/lib/ffmpeg33-for-surveillance"
  [ -f "$cp_ff/libavcodec.so.57" ] || return 0

  if [ ! -f "$cp_target/pack/HAS_HEVC" ]; then
    : > "$cp_target/pack/HAS_HEVC" 2>/dev/null || true
    chown CodecPack:CodecPack "$cp_target/pack/HAS_HEVC" 2>/dev/null || true
    chmod 0644 "$cp_target/pack/HAS_HEVC" 2>/dev/null || true
  fi

  sve_target="$(readlink -f /var/packages/SurveillanceVideoExtension/target 2>/dev/null || true)"
  [ -n "$sve_target" ] && [ -d "$sve_target/pack/lib" ] || return 0
  sve_ff="$sve_target/pack/lib/ffmpeg33-for-surveillance"

  if [ "$(readlink -f "$sve_ff" 2>/dev/null || true)" != "$cp_ff" ]; then
    rm -rf "${sve_ff}.sve-orig" 2>/dev/null || true
    [ -e "$sve_ff" ] && mv -f "$sve_ff" "${sve_ff}.sve-orig" 2>/dev/null || rm -f "$sve_ff" 2>/dev/null || true
    ln -s "$cp_ff" "$sve_ff" 2>/dev/null || true
    chown -h SurveillanceVideoExtension:SurveillanceVideoExtension "$sve_ff" 2>/dev/null || true
  fi
}

apply_perf() {
  # 0. Ensure USB 2.5G NIC & TUN are ready (no-op when built into kernel)
  modprobe tun >/dev/null 2>&1 || true
  modprobe r8152 >/dev/null 2>&1 || true

  # Silence sshd "lastlog_openseek: Couldn't stat /var/log/lastlog" log spam
  if [ -d /var/log ] && [ ! -e /var/log/lastlog ]; then
    : > /var/log/lastlog 2>/dev/null || true
    chmod 0644 /var/log/lastlog 2>/dev/null || true
  fi

  # 1. IRQ balance across cores (6-core RK3399 big.LITTLE vs 4-core RK3566/RK3568)
  ncpu="$(grep -c '^processor' /proc/cpuinfo 2>/dev/null || echo 4)"
  case "$ncpu" in ''|*[!0-9]*) ncpu=4 ;; esac
  [ "$ncpu" -ge 2 ] || ncpu=4

  if [ "$ncpu" -ge 6 ]; then
    # RK3399: CPU0-3 Cortex-A53, CPU4-5 Cortex-A72
    set_irq_cpu "eth0" 4
    set_irq_cpu "ahci|nvme" 5
    set_irq_cpu "xhci-hcd" 5
    set_irq_cpu "rkvdec|vpu|rga" 3
  else
    # RK3566/RK3568: 4x Cortex-A55 (CPU0=NPU/timer, CPU1=eth0, CPU2=SATA+USB3, CPU3=RKVDEC+RGA)
    set_irq_cpu "fde40000\.npu" 0
    set_irq_cpu "eth0" 1
    set_irq_cpu "ahci|nvme" 2
    set_irq_cpu "xhci-hcd" 2
    set_irq_cpu "rkvdec" 3
    set_irq_cpu "rga" 3
  fi

  # 2. Dynamic multi-core RPS / XPS / RFS for eth0 (exclude CPU0 from RPS)
  if [ "$ncpu" -le 16 ]; then
    xps_mask="$(printf '%x' $(( (1 << ncpu) - 1 )))"
    rps_mask="$(printf '%x' $(( (1 << ncpu) - 2 )))"
  else
    xps_mask="ffff"
    rps_mask="fffe"
  fi
  for q in /sys/class/net/eth*/queues/rx-*; do
    [ -w "$q/rps_cpus" ] && echo "$rps_mask" > "$q/rps_cpus" 2>/dev/null || true
    [ -w "$q/rps_flow_cnt" ] && echo 4096 > "$q/rps_flow_cnt" 2>/dev/null || true
  done
  for q in /sys/class/net/eth*/queues/tx-*; do
    [ -w "$q/xps_cpus" ] && echo "$xps_mask" > "$q/xps_cpus" 2>/dev/null || true
  done
  [ -w /proc/sys/net/core/rps_sock_flow_entries ] && echo 4096 > /proc/sys/net/core/rps_sock_flow_entries 2>/dev/null || true

  # 3. SSD/NVMe scheduler=none, SATA LPM=max_performance, read_ahead_kb=512 across all active volumes (incl. dm-1)
  for q in /sys/block/sata*/queue/scheduler /sys/block/nvme*/queue/scheduler; do
    [ -w "$q" ] && echo none > "$q" 2>/dev/null || true
  done
  for p in /sys/class/scsi_host/host*/link_power_management_policy; do
    [ -w "$p" ] && echo max_performance > "$p" 2>/dev/null || true
  done
  for q in /sys/block/sata*/queue/read_ahead_kb /sys/block/nvme*/queue/read_ahead_kb \
           /sys/block/md*/queue/read_ahead_kb /sys/block/dm-*/queue/read_ahead_kb; do
    [ -w "$q" ] && echo 512 > "$q" 2>/dev/null || true
  done

  # 4. Sysctl tuning (BBR + FQ, socket buffers, dirty page ratios)
  [ -f /etc/sysctl.d/99-syno-perf.conf ] && sysctl -p /etc/sysctl.d/99-syno-perf.conf >/dev/null 2>&1 || true

  # 5. Self-heal SurveillanceVideoExtension -> CodecPack HEVC snapshot symlink if overwritten by package update
  heal_hevc_snapshot_link
}

case "$1" in
  start|"")
    apply_perf
    # Re-apply after late boot services/volumes mount and lower idle ssrtmpserverd priority
    ( sleep 90; apply_perf; p=$(ps -ef | awk '/ssrtmpserverd/ && !/awk/ {print $2}' | head -n 1); [ -n "$p" ] && renice -n 15 -p "$p" >/dev/null 2>&1 ) &
    ;;
esac
exit 0
