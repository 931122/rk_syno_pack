# Synology DSM Rockchip 构建工具 (`rk_syno_pack`)

[![Telegram 交流群](https://img.shields.io/badge/Telegram-%E4%BA%A4%E6%B5%81%E7%BE%A4-26A5E4?logo=telegram&logoColor=white)](https://t.me/+VMPeOCvi7Q1hMTk1)

本项目用于构建 Rockchip 平台（RK3566 / RK3568 / RK3399）的 Synology DSM（支持 **DS423** 多盘位与 **DS124** 单盘位 `rtd1619b` 机型）内核、修补官方 PAT/initrd，并生成可启动的 `boot.img`、`bootfiles.tar.gz`、Rockchip `update.img` 和 raw eMMC 镜像，内置 GitHub Actions 自动编译与 Release 自动发布工作流。

## 核心特性

- **DSM 7.4-90080 内核基线**：内核子模块 [`linux-5.10.x`](https://github.com/931122/rk_syno_kernel) 默认跟踪 `rk-dsm-port-7.4-90080` 分支（基于 Synology 官方 `7.4-90080` GPL Linux 5.10.55 源码，保留旧分支 `rk-dsm-port-7.3-86009` 供回退）。
- **Rockchip 硬件完整适配（RK3566/RK3568 已实机验证）**：
  - ARM SCMI CPU 调频（默认 `schedutil`，最高 1.8 GHz）与温控；
  - Rockchip **MPP 硬件视频编解码**（`rkvdec2` / `rkvenc`，支持 H.264 / HEVC 硬解硬编）、**RGA 2D 加速**（官方 `multi_rga` `/dev/rga`，兼容 `librga 2.x` 与 Jellyfin `scale_rkrga`）与 **RKNPU**（IOMMU 模式）；
  - 内核提供完整的 Rockchip 标准 DMA-BUF Heap 节点（`/dev/dma_heap/system{,-uncached,-dma32,-uncached-dma32}` 与 `/dev/dma_heap/cma{,-uncached,-dma32,-uncached-dma32}`，RK3566/RK3568 默认 CMA 256 MiB、RK3399 默认 128 MiB），并修复了 Linux 5.10 `heap-helpers` 在 IOMMU 下的 `orig_nents` 缓存同步问题，上游原版 `librockchip_mpp` / `librga` 均可零 `rkvdec2 cru reset` 开箱即用；
  - 支持 SATA 直连与非 Synology PMP 多盘位扩展识别。
- **网络加速、USB 2.5G 网卡与旁路由支持（全板卡对齐）**：
  - 内置向后移植自 Linux 6.1 的 `r8152` 驱动（原生支持 **RTL8156 / 8156B / 8156BG / 8156S USB 2.5G 网卡**）及主流 USB 网卡（`ax88179_178a`、`aqc111`、`cdc_ncm`、`cdc_ether`、`rndis_host` 等），插上即用；
  - 内置 `TUN`、`MACVLAN`、`TCP BBR + FQ / CAKE` 队列调度与 ARM64 NEON `ChaCha20-Poly1305` 硬件加速；
  - 通过 `net_generic()` 零 ABI 漂移方案集成 **81 个扩展 Netfilter / `nftables` / `TPROXY` / `WireGuard` 模块**，随 `uInitrd` 自动同步至 DSM `/usr/lib/modules` 并重建 `kmod` 索引，支持 Docker / OpenWrt 旁路由透明代理且与 DSM 原厂 227 个 `.ko` 100% 兼容。
- **系统级性能与套件安装加速（开箱即用）**：
  - 内置多线程 `xz-mt`（XZ Utils 5.8.1 `-T0`）解压包装器，大幅提升套件中心安装与解包速度；
  - 内置 [98-syno-perf.sh](patches/overlay/usr/local/etc/rc.d/98-syno-perf.sh) 与 [99-syno-perf.conf](patches/overlay/etc/sysctl.d/99-syno-perf.conf)，开机自动完成多核 IRQ 中断均衡（自适应 4 核 RK3566/RK3568 与 6 核 RK3399 big.LITTLE）、动态 RPS/XPS 收发包分流、SSD/NVMe 无锁调度与全卷 512 KiB 预读及 BBR 缓冲优化。
- **双机型原生支持（DS423 & DS124）**：同一板卡编译一次内核即可分别构建 **DS423**（多盘位 `root=/dev/md0`、`maxdisks=6`）和 **DS124**（单盘位 `root=/dev/sata1p1`、`maxdisks=1`）两套完全隔离的引导镜像；
- **多板卡隔离构建 + GitHub Actions 自动发布**：板卡配置统一维护在 `boards/*.conf`，内核/U-Boot 按板卡共享，PAT/镜像按 `<board>/<model>` 隔离；发布 GitHub Release 后自动并发编译全部板卡的 DS423/DS124 引导并上传附件与 `SHA256SUMS.txt`。
- **配套媒体与 AI 生态**：
  - 内置 [61-rk-mpp-hwcodec.rules](patches/overlay/usr/lib/udev/rules.d/61-rk-mpp-hwcodec.rules) udev 权限规则，向多媒体服务与普通用户开放 `/dev/mpp_service`、`/dev/dri/*`、`/dev/dma_heap/*`、`/dev/rga`；
  - 内置 [tools/rk_ffmpeg_wrapper](tools/rk_ffmpeg_wrapper/)，可将系统级 FFmpeg 的 `libx264` / `libx265` 透明加速为零拷贝 MPP 硬件编解码，并在不兼容场景自动回退原版 `ffmpeg.syno`；
  - Surveillance Station 的 **MPP + RKNPU 动作检测引擎**已拆分为独立仓库 [`931122/rk_syno_npu_motion`](https://github.com/931122/rk_syno_npu_motion)，支持在 DSM 上一键安装。

---

## 支持的板卡

| `BOARD` | 别名 / `SOC` | 板卡 | 内核配置 | 默认 DTB | Bootloader |
| --- | --- | --- | --- | --- | --- |
| `rk3566-wxy-oect` | `rk3566` / `wxy-oect` / `oec-box` | WXY/OECT Box | `rk3566_dsm_defconfig` | `rk3566-oec-box-wxy4-dsm.dtb` | Vendor bootloader |
| `rk3568-evb1` | `rk3568` | RK3568 EVB1 DDR4 V10 | `rk3568_dsm_defconfig` | `rk3568-evb1-ddr4-v10.dtb` | 自编译 U-Boot |
| `rk3399-nanopc-t4` | `rk3399` | FriendlyElec NanoPC-T4 | `rk3399_dsm_defconfig` | `rk3399-nanopc-t4-dsm.dtb` | 自编译 U-Boot |

查看当前支持的板卡与默认选中项：

```bash
./build.sh boards
```

---

## 环境准备

### 1. 克隆仓库（含内核子模块）

```bash
git clone --recursive https://github.com/931122/rk_syno_pack.git
cd rk_syno_pack
```

如果已克隆主仓库但尚未拉取子模块：

```bash
git submodule update --init --recursive
```

### 2. 安装构建依赖（Debian / Ubuntu）

```bash
sudo apt-get update
sudo apt-get install -y \
  build-essential bc bison flex libssl-dev libelf-dev dwarves \
  cpio xz-utils patch curl e2fsprogs device-tree-compiler \
  dosfstools mtools gdisk gzip vim-common \
  libsodium-dev libmsgpack-dev
```

仓库已包含 AArch64 交叉工具链、`SynoXtract` 与 Rockchip 打包工具，通常无需手动配置 `CROSS_COMPILE`。

---

## 快速开始

### 方式一：先选中默认板卡（推荐）

选中一次即可（记录在 `build/.board`），后续命令无需反复传 `-b`：

```bash
./build.sh select rk3566
./build.sh status
./build.sh all
```

也可以分阶段执行：

```bash
./build.sh kernel
./build.sh pat
./build.sh image
```

### 方式二：命令行指定 `-b` 与 `-m`（或兼容旧的 `SOC=` 环境变量）

```bash
# RK3566 WXY/OECT：构建 DS423（多盘位）或 DS124（单盘位）
./build.sh -b rk3566 -m ds423 -j "$(nproc)" all
./build.sh -b rk3566 -m ds124 -j "$(nproc)" all

# 其他板卡同样支持 -m ds423 / -m ds124
./build.sh -b rk3568 -m ds423 all
./build.sh -b rk3399 -m ds423 --pat-version 7.4.1 all

# 兼容旧的环境变量写法：
SOC=rk3566 DSM_MODEL=DS124 JOBS="$(nproc)" ./build.sh all
SOC=rk3566 DSM_PAT_VERSION=7.4.1 ./build.sh pat
SOC=rk3566 ./build.sh updateimg
```

构建前可先预览生效的配置与执行步骤：

```bash
./build.sh -b rk3566 -m ds124 --dry-run all
```

---

## 构建命令与选项

```text
./build.sh [options] [command]
```

常用选项：

| 选项 | 说明 |
| --- | --- |
| `-b, --board <name>` | 指定板卡名或别名（`rk3566`、`rk3568`、`rk3399` 等） |
| `-m, --model <model>` | 指定 DSM 机型：`DS423`（默认，多盘位 `root=/dev/md0`）或 `DS124`（单盘位 `root=/dev/sata1p1`） |
| `-j, --jobs <N>` | 内核并行编译任务数，默认 `nproc` |
| `--pat-version <ver>` | 指定 PAT 版本（`7.4.1` 默认、`7.4`、`7.3.2`） |
| `--repack-initrd` | 打包 `image` 前从 `pat-rd-patched` 重打包 `uInitrd` |
| `--dry-run` | 仅打印生效的板卡配置与计划步骤，不实际构建 |

构建目标：

| command | 作用 |
| --- | --- |
| `boards` | 列出所有可用板卡配置 |
| `select <name>` | 设置默认板卡并保存到 `build/.board` |
| `status` | 查看当前板卡配置及各阶段产物是否就绪 |
| `uboot` | 编译当前板卡 U-Boot 并暂存到 `build/<board>/uboot/`；vendor 模式默认受保护 |
| `kernel` | 应用 defconfig，编译 `Image`、`Image.gz`、DTB 和全部内核模块 |
| `pat` | 下载/复用 DS423 PAT，解包修补 initrd，生成 `rd.bin` 和 `uInitrd` |
| `image` / `updateimg` | 校验板卡一致性与分区容量，生成 `boot.img`、`update.img` 及 raw 镜像 |
| `all` | 依次执行 `[uboot ->] kernel -> pat -> image`（RK3566 vendor 板自动跳过 `uboot`） |
| `clean` | 清理当前板卡的 `build/<board>/` 中间目录（保留 `build/downloads/` PAT 缓存） |
| `clean-all` | 同时清理当前板卡的 `build/<board>/` 和 `output/<board>/` |

---

## 目录与产物布局

```text
boards/                        板卡声明式配置文件 (*.conf)
linux-5.10.x/                  DSM Rockchip 内核子模块 (rk-dsm-port-7.4-90080)
scripts/
  lib/board.sh                 板卡解析、路径布局与工具链探测
  build-main.sh                顶层 CLI 调度
  build-uboot.sh               U-Boot 编译与板卡暂存
  build-kernel.sh              内核编译与失效模块清理
  common.sh                    PAT 解包与 initrd 修补库
  download_and_patch_pat.sh    PAT 下载与修补入口
  pack-image.sh                boot.img / update.img / raw.img 打包与校验
  pack-raw-disk-img.sh         raw eMMC 镜像生成（带分区越界校验）
  pack-updateimg.sh            兼容旧用法的包装脚本
patches/
  0000-rk-initrd-fixes.sh      initrd 修补与切根前运行时文件/额外内核模块自动同步脚本
  overlay/                     系统级覆盖文件（udev 权限、多线程 xz-mt、98-syno-perf 调优、RKNPUMotion 最小权限封装）
tools/
  rk_ffmpeg_wrapper/           DSM FFmpeg 零拷贝 MPP 硬件转码包装器源码
  linux_pack/                  Rockchip update.img 打包工具
  rkbin/                       Rockchip vendor loader / bootloader 二进制
  SynoXtract/                  官方 PAT 解包工具子模块

build/
  .board                       select 保存的默认板卡
  downloads/                   跨板卡共享的 PAT 缓存
  <board>/
    kernel/                    该板卡共享内核输出目录（DS423/DS124 复用）
    uboot/                     该板卡共享 U-Boot 暂存目录
    <model>/                   按机型隔离（ds423 / ds124）
      pat-extract/             PAT 解包目录
      pat-rd/                  原始 initrd rootfs
      pat-rd-patched/          修补后的 initrd rootfs
      rd.bin                   修补后的 rd.bin
      uInitrd                  打包镜像使用的 initrd
      boot-root/               FAT32 boot 组装目录
      firmware/                Rockchip 打包临时目录

output/
  <board>/
    <model>/                   按机型隔离（ds423 / ds124）
      boot.img
      bootfiles.tar.gz -> <board>-<model>-dsm-bootfiles_YYYYMMDD.tar.gz
      update.img -> <board>-<model>-dsm-update_YYYYMMDD.img
      <board>-<model>-dsm-update_YYYYMMDD.img
      raw.img -> <board>-<model>-dsm-raw_YYYYMMDD.img (仅配置了 RAW_BOOTLOADER_BIN 的板卡)
      <board>-<model>-dsm-raw_YYYYMMDD.img
      <board>-<model>-dsm-raw_YYYYMMDD.img.gz
```

---

## 修补 PAT 与 initrd

默认使用 DS423 DSM 7.4.1-90080：

| `DSM_PAT_VERSION` | PAT |
| --- | --- |
| `7.4.1` 或 `90080` | DSM 7.4.1-90080（默认） |
| `7.4` 或 `90075` | DSM 7.4-90075 |
| `7.3`、`7.3.2` 或 `86009` | DSM 7.3.2-86009 |

使用本地 PAT 或自定义下载地址：

```bash
PAT_FILE=/path/to/DSM_DS423_90080.pat ./build.sh -b rk3566 pat
```

直接修补已有 `rd.bin`（跳过 PAT 解包）：

```bash
BOARD=rk3566 scripts/patch-initrd-file.sh /path/to/rd.bin /path/to/rd.bin.patched
```

---

## GitHub Actions 自动编译与 Release 发布

工作流定义在 [`.github/workflows/build-release.yml`](.github/workflows/build-release.yml)：

1. **发布 Release 自动构建并上传资产**：在 GitHub 网页创建并发布一个 Release（或执行 `gh release create v7.4.1-20261221 --generate-notes`），Actions 会自动并发构建全部 3 块板卡（`rk3566-wxy-oect`、`rk3568-evb1`、`rk3399-nanopc-t4`）的 **DS423 + DS124** 两套引导镜像，校验通过后自动上传到该 Release 并生成 `SHA256SUMS.txt`：
   - `*-raw.img.gz`：整盘 Raw eMMC 镜像（适用于 RK3566 WXY/OECT）
   - `*-update.img.gz`：Rockchip `update.img` 刷机包
   - `*-bootfiles.tar.gz`：`extlinux` 引导文件包（含 `Image`、`*.dtb`、`uInitrd`、`extlinux.conf`）
2. **手动触发构建 (`workflow_dispatch`)**：可在 GitHub Actions 页面自定义 `pat_version`、`boards`、`models`，填写 `release_tag` 即可一键自动创建/更新 Release，留空则仅上传 Actions Artifacts。

---

## 烧录与远程升级建议

### 烧录 RK3566 Raw 镜像

RK3566 WXY/OECT 自动使用 `tools/rkbin/rk3566/wxy-oect/` 中的 vendor bootloader，`all` 流程会自动跳过 U-Boot 编译；手动运行 `./build.sh -b rk3566 uboot` 默认受保护（仅在确认需要覆盖且可 MaskROM 恢复时，通过 `FORCE_UBOOT=1` 强制编译）。

烧写 raw 镜像会覆盖目标 eMMC，请先确认设备已进入 MaskROM / Loader 模式：

```bash
sudo rkdeveloptool db tools/rkbin/rk3566/wxy-oect/MiniLoaderAll.bin
# DS423 多盘位镜像：
sudo rkdeveloptool wl 0x0 output/rk3566-wxy-oect/ds423/raw.img
# 或 DS124 单盘位镜像：
sudo rkdeveloptool wl 0x0 output/rk3566-wxy-oect/ds124/raw.img
sudo rkdeveloptool rd
```

### 双系统 / 远程更新内核防变砖实践

如果设备使用 `extlinux.conf` 引导（例如 eMMC 上共存 DSM 与 OpenWrt / ImmortalWrt 救援系统），远程替换内核时建议：

1. 先将原可正常启动的 `Image`、`*.dtb`、`uInitrd` 与 `extlinux.conf` 备份到数据分区；
2. 试跑新内核时临时将 `extlinux.conf` 的 `DEFAULT` 指向救援系统（如 `ImmortalWrt`），并在 DSM 启动项 `APPEND` 追加 `panic=5`；
3. 重启后通过串口仅单次选择 DSM 菜单项试跑：若新内核触发 panic，5 秒后自动复位并默认进入救援系统，无需人工断电；验收稳定后再将 `DEFAULT` 切回 DSM（保留 `panic=10`）。

---

## Rockchip 硬件编解码与 NPU 生态

### 1. MPP / DRM / DMA-Heap 权限规则

将 [patches/overlay/usr/lib/udev/rules.d/61-rk-mpp-hwcodec.rules](patches/overlay/usr/lib/udev/rules.d/61-rk-mpp-hwcodec.rules) 部署到 DSM 的 `/usr/lib/udev/rules.d/` 并重载 udev，即可让多媒体服务及普通用户直接访问 `/dev/mpp_service`、`/dev/dri/*`、`/dev/dma_heap/*` 与 `/dev/rga`。

### 2. FFmpeg MPP 零拷贝硬件转码包装器

[tools/rk_ffmpeg_wrapper](tools/rk_ffmpeg_wrapper/) 提供轻量级 C 包装器，用于搭配 `ffmpeg-rockchip`（支持 `hevc_rkmpp` / `h264_rkmpp`）替换 DSM `/usr/bin/ffmpeg`（原版备份为 `/usr/bin/ffmpeg.syno`）：

```bash
make -C tools/rk_ffmpeg_wrapper
```

当检测到兼容的 H.264 / HEVC 转码请求时自动启用零拷贝 MPP 硬件管线，其余场景透明回退至 `/usr/bin/ffmpeg.syno`。

### 3. Surveillance Station RKNPU 动作检测

基于 Rockchip MPP 硬解 + RKNPU YOLOv5s 推理的 Surveillance Station 原生配置动作检测引擎位于独立仓库：

- 仓库与一键安装说明：<https://github.com/931122/rk_syno_npu_motion>

---

## 常用环境变量覆盖

所有板卡配置均支持通过环境变量临时覆盖：

| 变量 | 说明 |
| --- | --- |
| `BOARD` / `SOC` | 选择板卡或 SoC（命令行 `-b` 优先级最高） |
| `DSM_MODEL` / `SYNO_HW_VERSION` | 选择 DSM 机型：`DS423`（默认）或 `DS124`（命令行 `-m` 优先级最高） |
| `ROOT_DEVICE` | 覆盖根分区参数（默认 `DS423` 为 `/dev/md0`，`DS124` 为 `/dev/sata1p1`） |
| `JOBS` | 内核并行编译任务数，默认 `nproc` |
| `DSM_PAT_VERSION` | PAT 版本选择，默认 `7.4.1` |
| `PAT_FILE` / `PAT_URL` | 本地 PAT 路径 / 自定义下载地址 |
| `KERNEL_SRC` / `KERNEL_BUILD` | 覆盖内核源码或输出目录 |
| `KERNEL_DEFCONFIG` / `DTB_NAME` | 覆盖内核配置或 DTB 文件名 |
| `CROSS_COMPILE` | 覆盖自动检测到的交叉工具链前缀 |
| `BOOT_IMG_SIZE` | FAT32 `boot.img` 与 raw `boot` 分区大小，默认 `32M`（自动校验不超分区表上限） |
| `RAW_IMAGE_SIZE` / `EXTRA_PARTS` | 覆盖 raw 镜像总大小和额外分区（如 `rdnew:16M,userdata:0`） |
| `SYNO_MAX_DISKS` | initrd 中的 DSM 内置盘位数量，默认 `6` |
| `SYNO_SATA_PCIE_ROOT` | PCIe SATA HBA 的 `pcie_root` |
| `SYNO_MAC1` / `SYNO_SN` / `SYNO_CUSTOM_SN` | 固定 LAN1 MAC（12 位无冒号）与序列号 |
| `SYNO_FW_VERSION` | DSM bootarg 版本标记，默认 `M.115` |
| `SWIOTLB` / `COHERENT_POOL` / `DEBUG_BOOTARGS` | 内核启动参数覆盖或调试参数追加 |

例如固定身份信息并重新打包：

```bash
SYNO_MAC1=021132423001 \
SYNO_SN=RKG3566DS42301 \
./build.sh -b rk3566 image
```

## 新增板卡

在 `boards/` 下新增一个 `<board-id>.conf`（可参考现有配置文件），即可直接通过 `./build.sh -b <board-id> all` 构建，无需修改任何核心脚本。

---

## 交流与反馈

- Telegram 交流群：<https://t.me/+VMPeOCvi7Q1hMTk1>
