# Synology DSM Rockchip 构建工具

本项目用于编译 Rockchip 平台的 DSM 内核、修补 DS423 PAT/initrd，并生成
可启动的 `boot.img`、Rockchip `update.img` 和 raw eMMC 镜像。

## 支持的板卡

每块板卡的配置统一维护在 `boards/*.conf` 中，各板卡的中间构建目录
（`build/<board>/`）和输出目录（`output/<board>/`）互相隔离，PAT 下载
缓存共享在 `build/downloads/`。

| `BOARD` | 别名 / `SOC` | 板卡 | 内核配置 | 默认 DTB | Bootloader |
| --- | --- | --- | --- | --- | --- |
| `rk3399-nanopc-t4` | `rk3399` | FriendlyElec NanoPC-T4 | `rk3399_dsm_defconfig` | `rk3399-nanopc-t4-dsm.dtb` | 自编译 U-Boot |
| `rk3566-wxy-oect` | `rk3566` | WXY/OECT Box | `rk3566_dsm_defconfig` | `rk3566-oec-box-wxy4-dsm.dtb` | Vendor bootloader |
| `rk3568-evb1` | `rk3568` | RK3568 EVB1 DDR4 V10 | `rk3568_dsm_defconfig` | `rk3568-evb1-ddr4-v10.dtb` | 自编译 U-Boot |

查看当前支持的板卡与默认选中项：

```bash
./build.sh boards
```

## 系统依赖

在 Debian/Ubuntu 主机上安装：

```bash
sudo apt-get update
sudo apt-get install -y \
  build-essential bc bison flex libssl-dev libelf-dev dwarves \
  cpio xz-utils patch curl e2fsprogs device-tree-compiler \
  dosfstools mtools gdisk gzip vim-common \
  libsodium-dev libmsgpack-dev
```

项目已包含 AArch64 交叉工具链、`SynoXtract` 和 Rockchip 打包工具，
通常不需要单独配置 `CROSS_COMPILE`。

## 快速开始

所有命令都在项目根目录执行：

```bash
cd /home/yxl/my_proj/syno
./build.sh --help
```

### 方式一：先选中默认板卡（推荐）

只需选中一次（保存在 `build/.board`），之后所有命令都无需重复传 `SOC=` 或 `-b`：

```bash
./build.sh select rk3566
./build.sh status
./build.sh all
```

也可以按步骤单独执行：

```bash
./build.sh kernel
./build.sh pat
./build.sh image
```

### 方式二：命令行指定 `-b`（或兼容旧的 `SOC=` 环境变量）

```bash
./build.sh -b rk3566 -j "$(nproc)" all
./build.sh -b rk3399 --pat-version 7.4.1 all
./build.sh -b rk3568 kernel

# 仍然完全兼容旧的环境变量写法：
SOC=rk3566 JOBS="$(nproc)" ./build.sh kernel
SOC=rk3566 DSM_PAT_VERSION=7.4.1 ./build.sh pat
SOC=rk3566 ./build.sh updateimg
```

构建前可以先预览生效的配置与执行步骤：

```bash
./build.sh -b rk3566 --dry-run all
```

## 构建命令与选项

```text
./build.sh [options] [command]
```

常用选项：

| 选项 | 说明 |
| --- | --- |
| `-b, --board <name>` | 指定板卡名或别名（`rk3399`、`rk3566`、`rk3568` 等） |
| `-j, --jobs <N>` | 内核并行编译任务数，默认 `nproc` |
| `--pat-version <ver>` | 指定 PAT 版本（`7.4.1` 默认、`7.4`、`7.3.2`） |
| `--repack-initrd` | 打包 `image` 前从 `pat-rd-patched` 重打包 `uInitrd` |
| `--dry-run` | 仅打印生效的板卡配置和计划步骤，不实际构建 |

构建目标：

| command | 作用 |
| --- | --- |
| `boards` | 列出所有可用板卡配置 |
| `select <name>` | 设置默认板卡并保存到 `build/.board` |
| `status` | 查看当前板卡配置及各阶段产物是否就绪 |
| `uboot` | 编译当前板卡 U-Boot 并暂存到 `build/<board>/uboot/`；vendor 模式默认受保护 |
| `kernel` | 应用 defconfig，编译 `Image`、`Image.gz`、DTB 和全部模块 |
| `pat` | 下载/复用 DS423 PAT，解包修补 initrd，生成 `rd.bin` 和 `uInitrd` |
| `image` / `updateimg` | 校验板卡一致性与分区容量，生成 `boot.img`、`update.img` 及 raw 镜像 |
| `all` | 依次执行 `[uboot ->] kernel -> pat -> image`（RK3566 vendor 板自动跳过 `uboot`） |
| `clean` | 清理当前板卡的 `build/<board>/` 中间目录（保留 `build/downloads/` PAT 缓存） |
| `clean-all` | 同时清理当前板卡的 `build/<board>/` 和 `output/<board>/` |

## 目录与产物布局

各板卡产物完全隔离，切换板卡不会互相覆盖或串包：

```text
boards/                        板卡声明式配置文件 (*.conf)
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
patches/                       initrd 补丁和 overlay

build/
  .board                       select 保存的默认板卡
  downloads/                   跨板卡共享的 PAT 缓存（自动兼容复用旧 build/DSM_*.pat）
  <board>/
    kernel/                    该板卡独立内核输出目录
    uboot/                     该板卡独立 U-Boot 暂存目录
    pat-extract/               PAT 解包目录
    pat-rd/                    原始 initrd rootfs
    pat-rd-patched/            修补后的 initrd rootfs
    rd.bin                     修补后的 rd.bin
    uInitrd                    打包镜像使用的 initrd
    boot-root/                 FAT32 boot 组装目录
    firmware/                  Rockchip 打包临时目录

output/
  <board>/
    boot.img
    update.img -> <board>-dsm-update_YYYYMMDD.img
    <board>-dsm-update_YYYYMMDD.img
    raw.img -> <board>-dsm-raw_YYYYMMDD.img         (仅配置了 RAW_BOOTLOADER_BIN 的板卡)
    <board>-dsm-raw_YYYYMMDD.img
    <board>-dsm-raw_YYYYMMDD.img.gz
```

## 修补 PAT 和 initrd

默认使用 DS423 DSM 7.4.1-90080：

| `DSM_PAT_VERSION` | PAT |
| --- | --- |
| `7.4.1` 或 `90080` | DSM 7.4.1-90080，默认 |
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

## 烧录 RK3566 Raw 镜像

RK3566 WXY/OECT 自动使用 `tools/rkbin/rk3566/wxy-oect/` 中的 vendor bootloader，
`all` 流程会自动跳过 U-Boot 编译；手动运行 `./build.sh -b rk3566 uboot` 会被拦截保护
（仅在确认需要覆盖且可 MaskROM 恢复时，通过 `FORCE_UBOOT=1` 强制编译）。

烧写 raw 镜像会覆盖目标 eMMC，请先确认设备：

```bash
sudo rkdeveloptool db tools/rkbin/rk3566/wxy-oect/MiniLoaderAll.bin
sudo rkdeveloptool wl 0x0 output/rk3566-wxy-oect/raw.img
sudo rkdeveloptool rd
```

## 常用环境变量覆盖

所有板卡配置均支持通过环境变量临时覆盖：

| 变量 | 说明 |
| --- | --- |
| `BOARD` / `SOC` | 选择板卡或 SoC（命令行 `-b` 优先级最高） |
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

在 `boards/` 下新增一个 `<board-id>.conf`（可参考现有配置文件），即可直接通过
`./build.sh -b <board-id> all` 构建，无需修改任何核心脚本。
