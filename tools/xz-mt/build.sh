#!/usr/bin/env bash
# Reproducible cross-build script for multi-threaded XZ Utils (5.8.1) + C wrapper
# Installs into patches/overlay/usr/local/{bin/xz-mt,libexec/xz-mt-wrapper}.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"

XZ_VER="5.8.1"
XZ_URL="https://github.com/tukaani-project/xz/releases/download/v${XZ_VER}/xz-${XZ_VER}.tar.gz"
XZ_SHA256="507825b599356c10dca1cd720c9d0d0c9d5400b9de300af00e4d1ea150795543"

PREBUILT_GCC_DIR="${REPO_DIR}/tools/prebuilts/gcc/linux-x86/aarch64/gcc-arm-10.3-2021.07-x86_64-aarch64-none-linux-gnu/bin"
if [ -x "${PREBUILT_GCC_DIR}/aarch64-none-linux-gnu-gcc" ]; then
  export PATH="${PREBUILT_GCC_DIR}:${PATH}"
  HOST_TRIPLE="aarch64-none-linux-gnu"
else
  HOST_TRIPLE="${CROSS_HOST:-aarch64-linux-gnu}"
fi

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

echo "[xz-mt] downloading xz-${XZ_VER}.tar.gz"
curl -fL --retry 3 -o "${WORK}/xz-${XZ_VER}.tar.gz" "${XZ_URL}"
printf '%s  %s\n' "${XZ_SHA256}" "${WORK}/xz-${XZ_VER}.tar.gz" | sha256sum -c -

tar -xzf "${WORK}/xz-${XZ_VER}.tar.gz" -C "${WORK}"
cd "${WORK}/xz-${XZ_VER}"

echo "[xz-mt] configuring & building with ${HOST_TRIPLE}"
./configure \
  --host="${HOST_TRIPLE}" \
  --enable-threads=posix \
  --disable-shared \
  --enable-static \
  --disable-nls \
  --disable-doc \
  --disable-scripts \
  --disable-xzdec \
  --disable-lzmadec \
  --disable-lzmainfo \
  CFLAGS="-O3 -march=armv8-a+crc+crypto"

make -j"$(nproc)"

install -D -m 0755 src/xz/xz "${REPO_DIR}/patches/overlay/usr/local/bin/xz-mt"
"${HOST_TRIPLE}-strip" "${REPO_DIR}/patches/overlay/usr/local/bin/xz-mt"

"${HOST_TRIPLE}-gcc" -O2 -Wall -Wextra -Werror \
  "${SCRIPT_DIR}/xz_wrapper.c" -o "${WORK}/xz-mt-wrapper"
"${HOST_TRIPLE}-strip" "${WORK}/xz-mt-wrapper"
install -D -m 0755 "${WORK}/xz-mt-wrapper" "${REPO_DIR}/patches/overlay/usr/local/libexec/xz-mt-wrapper"

ls -lh \
  "${REPO_DIR}/patches/overlay/usr/local/bin/xz-mt" \
  "${REPO_DIR}/patches/overlay/usr/local/libexec/xz-mt-wrapper"
