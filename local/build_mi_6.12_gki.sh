#!/bin/bash
set -euo pipefail

# ==============================================================================
# 米系 6.12 GKI 内核本地快速编译脚本（适配 WSL2 Ubuntu 24.04 / 原生 Linux）
# 特性：
#   - 工具链（Clang 19 / Rust 1.82 / build-tools）、源码归档、AnyKernel3 与 ccache
#     均持久化在 Linux 原生 ext4（默认 ~/.cache/mi-gki-6.12），避免 /mnt/e 跨盘慢 IO；
#   - 二次编译命中 ccache 约 1.5~3 分钟出包；
#   - 支持交互式问答与命令行非交互参数（--yes）。
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

CACHE_ROOT="${CACHE_ROOT:-$HOME/.cache/mi-gki-6.12}"
WORK_ROOT="${WORK_ROOT:-$HOME/mi-kernel-work}"
OUT_DIR="${OUT_DIR:-$REPO_ROOT/out}"

# 默认配置（面向米系 SM8850 + MidoriSU + TaskPlacer-Mi）
KERNEL_TARGET="6.12.97-aosp"
KSU_TYPE="kowsu"
SUSFS_ENABLE="n"
KPM_ENABLE="n"
LZ4_ENABLE="y"
LZ4KD_ENABLE="n"
BBR_ENABLE="y"          # n=不改 / y=加入BBR但默认cubic / d=设BBR为默认
BETTER_NET="n"
DROIDSPACES_ENABLE="n"  # n=关闭 / s=标准 / e=扩展
ADIOS_ENABLE="n"
REKERNEL_ENABLE="n"
BBG_ENABLE="y"
CUSTOM_SUFFIX=""
NON_INTERACTIVE=0
REFRESH_SOURCE=0
SKIP_APT=0
CCACHE_MAXSIZE="${CCACHE_MAXSIZE:-6G}"

usage() {
  cat <<'EOF'
用法: bash local/build_mi_6.12_gki.sh [选项]

常用选项:
  --target <ver>      内核版本: 6.12.97-aosp (默认) | 6.12.92-aosp | 6.12.81-aosp | 6.12-lts-aosp | 6.12.69-cctv18
  --ksu <type>        KSU 分支: kowsu (默认) | xxksu | bakasu | ksunext | ksu | none
  --susfs <y|n>       是否开启 SUSFS (默认 n)
  --kpm <y|n>         是否开启 KPatch-Next KPM (默认 n)
  --lz4 <y|n>         是否应用 lz4 1.10.0 + zstd 1.5.7 补丁 (默认 y)
  --lz4kd <y|n>       是否应用 LZ4KD 补丁 (默认 n)
  --bbr <n|y|d>       拥塞控制: n=默认 / y=含BBR默认cubic (默认) / d=默认BBR
  --better-net <y|n>  是否开启 ipset + IPv6 NAT (默认 n)
  --droidspaces <n|s|e> Droidspaces 容器支持 (默认 n)
  --adios <y|n>       是否开启 ADIOS I/O 调度器 (默认 n)
  --rekernel <y|n>    是否开启 Re-Kernel (默认 n)
  --bbg <y|n>         是否开启内核基带保护 BBG (默认 y)
  --suffix <str>      自定义内核后缀（留空用各版本默认后缀）
  --refresh-source    强制重新下载目标内核源码归档
  --skip-apt          跳过 apt 依赖检查（已装好环境时可提速）
  -y, --yes           非交互模式，直接使用当前参数开始编译
  -h, --help          显示此帮助
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --target)      KERNEL_TARGET="$2"; shift 2 ;;
    --ksu)         KSU_TYPE="$2"; shift 2 ;;
    --susfs)       SUSFS_ENABLE="$2"; shift 2 ;;
    --kpm)         KPM_ENABLE="$2"; shift 2 ;;
    --lz4)         LZ4_ENABLE="$2"; shift 2 ;;
    --lz4kd)       LZ4KD_ENABLE="$2"; shift 2 ;;
    --bbr)         BBR_ENABLE="$2"; shift 2 ;;
    --better-net)  BETTER_NET="$2"; shift 2 ;;
    --droidspaces) DROIDSPACES_ENABLE="$2"; shift 2 ;;
    --adios)       ADIOS_ENABLE="$2"; shift 2 ;;
    --rekernel)    REKERNEL_ENABLE="$2"; shift 2 ;;
    --bbg)         BBG_ENABLE="$2"; shift 2 ;;
    --suffix)      CUSTOM_SUFFIX="$2"; shift 2 ;;
    --refresh-source) REFRESH_SOURCE=1; shift ;;
    --skip-apt)    SKIP_APT=1; shift ;;
    -y|--yes)      NON_INTERACTIVE=1; shift ;;
    -h|--help)     usage; exit 0 ;;
    *)             echo "未知参数: $1"; usage; exit 1 ;;
  esac
done

if [[ "$NON_INTERACTIVE" -eq 0 ]]; then
  echo "===== 米系 6.12 GKI 内核本地快速编译脚本 (WSL2 / Linux) ====="
  read -r -p "内核版本 [6.12.97-aosp / 6.12.92-aosp / 6.12.81-aosp / 6.12-lts-aosp / 6.12.69-cctv18] (默认: ${KERNEL_TARGET}): " v
  KERNEL_TARGET="${v:-$KERNEL_TARGET}"
  read -r -p "KSU 分支 [kowsu / xxksu / bakasu / ksunext / ksu / none] (默认: ${KSU_TYPE}): " v
  KSU_TYPE="${v:-$KSU_TYPE}"
  read -r -p "自定义内核后缀 (留空使用对应版本默认后缀): " v
  CUSTOM_SUFFIX="${v:-$CUSTOM_SUFFIX}"
  read -r -p "开启 SUSFS? [y/n] (默认: ${SUSFS_ENABLE}): " v
  SUSFS_ENABLE="${v:-$SUSFS_ENABLE}"
  read -r -p "开启 KPM (KPatch-Next)? [y/n] (默认: ${KPM_ENABLE}): " v
  KPM_ENABLE="${v:-$KPM_ENABLE}"
  read -r -p "应用 lz4 1.10.0 + zstd 1.5.7 补丁? [y/n] (默认: ${LZ4_ENABLE}): " v
  LZ4_ENABLE="${v:-$LZ4_ENABLE}"
  read -r -p "应用 LZ4KD 补丁? [y/n] (默认: ${LZ4KD_ENABLE}): " v
  LZ4KD_ENABLE="${v:-$LZ4KD_ENABLE}"
  read -r -p "拥塞控制 [n关闭 / y含BBR默认cubic / d默认BBR] (默认: ${BBR_ENABLE}): " v
  BBR_ENABLE="${v:-$BBR_ENABLE}"
  read -r -p "开启网络增强 (ipset + IPv6 NAT)? [y/n] (默认: ${BETTER_NET}): " v
  BETTER_NET="${v:-$BETTER_NET}"
  read -r -p "开启 Droidspaces 容器支持 [n关闭 / s标准 / e扩展] (默认: ${DROIDSPACES_ENABLE}): " v
  DROIDSPACES_ENABLE="${v:-$DROIDSPACES_ENABLE}"
  read -r -p "开启 ADIOS I/O 调度器? [y/n] (默认: ${ADIOS_ENABLE}): " v
  ADIOS_ENABLE="${v:-$ADIOS_ENABLE}"
  read -r -p "开启 Re-Kernel? [y/n] (默认: ${REKERNEL_ENABLE}): " v
  REKERNEL_ENABLE="${v:-$REKERNEL_ENABLE}"
  read -r -p "开启内核级基带保护 (BBG)? [y/n] (默认: ${BBG_ENABLE}): " v
  BBG_ENABLE="${v:-$BBG_ENABLE}"
fi

# ===== 解析目标内核元数据 =====
ANDROID_VERSION="android16"
KERNEL_VERSION="6.12"
case "$KERNEL_TARGET" in
  6.12.69-cctv18)
    SUB_VERSION="69_gki"
    DEFAULT_SUFFIX="android16-6-ga8f88ad96df3-ab13929693-4k"
    SOURCE_KIND="cctv18"
    SOURCE_BRANCH="android16-6.12-2026-03"
    ;;
  6.12.81-aosp)
    SUB_VERSION="81_gki"
    DEFAULT_SUFFIX="android16-6-g17a1cb22c3d4-ab16372235-4k"
    SOURCE_KIND="aosp"
    SOURCE_BRANCH="android16-6.12-2026-06"
    ;;
  6.12.92-aosp)
    SUB_VERSION="92_gki"
    DEFAULT_SUFFIX="android16-6-g84b18ee52e3b-4k"
    SOURCE_KIND="aosp"
    SOURCE_BRANCH="android16-6.12-2026-09"
    ;;
  6.12.97-aosp)
    SUB_VERSION="97_gki"
    DEFAULT_SUFFIX="android16-6-g2826177254b7-4k"
    SOURCE_KIND="aosp"
    SOURCE_BRANCH="android16-6.12-2026-12"
    ;;
  6.12-lts-aosp)
    SUB_VERSION="lts_gki"
    DEFAULT_SUFFIX="android16-6-gc3107f4a076a-4k"
    SOURCE_KIND="aosp"
    SOURCE_BRANCH="android16-6.12-lts"
    ;;
  *)
    echo "错误: 不支持的 --target '$KERNEL_TARGET' (可选: 6.12.97-aosp, 6.12.92-aosp, 6.12.81-aosp, 6.12-lts-aosp, 6.12.69-cctv18)"
    exit 1
    ;;
esac

FINAL_SUFFIX="${CUSTOM_SUFFIX:-$DEFAULT_SUFFIX}"
FINAL_SUFFIX="${FINAL_SUFFIX#-}"
FULL_VERSION="${KERNEL_VERSION}.${SUB_VERSION}-${FINAL_SUFFIX}"

echo
echo "========== 构建摘要 =========="
echo "内核目标   : $KERNEL_TARGET ($FULL_VERSION)"
echo "KSU 分支   : $KSU_TYPE"
echo "功能开关   : SUSFS=$SUSFS_ENABLE KPM=$KPM_ENABLE LZ4=$LZ4_ENABLE LZ4KD=$LZ4KD_ENABLE BBR=$BBR_ENABLE"
echo "             BetterNet=$BETTER_NET Droidspaces=$DROIDSPACES_ENABLE ADIOS=$ADIOS_ENABLE ReKernel=$REKERNEL_ENABLE BBG=$BBG_ENABLE"
echo "持久化缓存 : $CACHE_ROOT"
echo "编译工作区 : $WORK_ROOT/$KERNEL_TARGET"
echo "输出目录   : $OUT_DIR"
echo "=============================="
echo

SU() {
  if [[ "$(id -u)" -eq 0 ]]; then
    "$@"
  else
    sudo "$@"
  fi
}

# ===== 1. 检查系统构建依赖 =====
if [[ "$SKIP_APT" -eq 0 ]]; then
  MISSING_PKGS=()
  for cmd_pkg in \
    "curl:curl" "bison:bison" "flex:flex" "git:git" "zip:zip" "unzip:unzip" \
    "make:make" "bc:bc" "perl:perl" "python3:python3" "pahole:dwarves" \
    "aria2c:aria2" "zstd:zstd" "patch:patch"; do
    cmd="${cmd_pkg%%:*}"
    pkg="${cmd_pkg##*:}"
    command -v "$cmd" >/dev/null 2>&1 || MISSING_PKGS+=("$pkg")
  done
  for dev_pkg in libssl-dev libelf-dev libdw-dev binutils python-is-python3 cpio xz-utils; do
    dpkg -s "$dev_pkg" >/dev/null 2>&1 || MISSING_PKGS+=("$dev_pkg")
  done
  if [[ "${#MISSING_PKGS[@]}" -gt 0 ]]; then
    echo ">>> 安装缺失依赖: ${MISSING_PKGS[*]}"
    SU apt-get update
    SU apt-get install -y --no-install-recommends "${MISSING_PKGS[@]}"
  fi
fi

# ===== 2. 持久化工具链与 ccache（放在 Linux 原生 ext4 加速） =====
TOOLCHAIN_DIR="$CACHE_ROOT/toolchains"
SOURCES_DIR="$CACHE_ROOT/sources"
CCACHE_BIN="$CACHE_ROOT/bin/ccache"
CCACHE_DIR="$CACHE_ROOT/ccache/$KERNEL_TARGET"
mkdir -p "$TOOLCHAIN_DIR" "$SOURCES_DIR" "$CACHE_ROOT/bin" "$CCACHE_DIR" "$OUT_DIR"

if [[ ! -x "$CCACHE_BIN" ]]; then
  if [[ "$(uname -m)" == "x86_64" && -f "$REPO_ROOT/lib/ccache-x86-64" ]]; then
    cp -f "$REPO_ROOT/lib/ccache-x86-64" "$CCACHE_BIN"
    chmod +x "$CCACHE_BIN"
  elif [[ "$(uname -m)" == "aarch64" && -f "$REPO_ROOT/lib/ccache-arm64" ]]; then
    cp -f "$REPO_ROOT/lib/ccache-arm64" "$CCACHE_BIN"
    chmod +x "$CCACHE_BIN"
  else
    command -v ccache >/dev/null 2>&1 || { SU apt-get update && SU apt-get install -y ccache; }
    ln -sf "$(command -v ccache)" "$CCACHE_BIN"
  fi
fi

download_zip_once() {
  local name="$1" url="$2" dest="$3" marker="$4"
  if [[ -e "$dest/$marker" ]]; then
    echo ">>> 复用已缓存工具链: $name"
    return 0
  fi
  echo ">>> 首次下载工具链: $name ..."
  local tmpzip="$TOOLCHAIN_DIR/${name}.zip.tmp"
  rm -rf "$dest" "$tmpzip"
  mkdir -p "$dest"
  aria2c -s16 -x16 -k1M "$url" -o "$(basename "$tmpzip")" -d "$TOOLCHAIN_DIR"
  unzip -q "$tmpzip" -d "$dest"
  rm -f "$tmpzip"
}

download_zip_once "clang19" \
  "https://github.com/cctv18/oneplus_sm8650_toolchain/releases/download/LLVM-Clang19-r536225/clang-r536225.zip" \
  "$TOOLCHAIN_DIR/clang19" "bin/clang"
download_zip_once "rust" \
  "https://github.com/cctv18/oneplus_sm8650_toolchain/releases/download/LLVM-Clang19-r536225/rust.zip" \
  "$TOOLCHAIN_DIR/rust" "bin/rustc"
download_zip_once "build-tools" \
  "https://github.com/cctv18/oneplus_sm8650_toolchain/releases/download/LLVM-Clang19-r536225/build-tools.zip" \
  "$TOOLCHAIN_DIR/build-tools-root" "build-tools/bin/pahole"

# ===== 3. 缓存并解包内核源码（保持每次补丁从干净源码树开始） =====
if [[ "$SOURCE_KIND" == "cctv18" ]]; then
  SRC_ARCHIVE="$SOURCES_DIR/${KERNEL_TARGET}.zip"
  if [[ "$REFRESH_SOURCE" -eq 1 || ! -f "$SRC_ARCHIVE" ]]; then
    echo ">>> 下载内核源码归档 ($KERNEL_TARGET)..."
    rm -f "${SRC_ARCHIVE}.tmp"
    aria2c -s16 -x16 -k1M \
      "https://github.com/cctv18/android_gki_kernel_common/archive/refs/heads/${SOURCE_BRANCH}.zip" \
      -o "$(basename "${SRC_ARCHIVE}.tmp")" -d "$SOURCES_DIR"
    mv -f "${SRC_ARCHIVE}.tmp" "$SRC_ARCHIVE"
  else
    echo ">>> 复用已缓存源码归档: $SRC_ARCHIVE"
  fi
else
  SRC_ARCHIVE="$SOURCES_DIR/${KERNEL_TARGET}.tar.gz"
  if [[ "$REFRESH_SOURCE" -eq 1 || ! -f "$SRC_ARCHIVE" ]]; then
    echo ">>> 下载 AOSP 官方源码归档 ($SOURCE_BRANCH)..."
    rm -f "${SRC_ARCHIVE}.tmp"
    curl -fL --retry 5 --retry-delay 5 \
      "https://android.googlesource.com/kernel/common/+archive/refs/heads/${SOURCE_BRANCH}.tar.gz" \
      -o "${SRC_ARCHIVE}.tmp"
    mv -f "${SRC_ARCHIVE}.tmp" "$SRC_ARCHIVE"
  else
    echo ">>> 复用已缓存 AOSP 源码归档: $SRC_ARCHIVE"
  fi
fi

BUILD_DIR="$WORK_ROOT/$KERNEL_TARGET"
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"
cd "$BUILD_DIR"

echo ">>> 解压干净源码树到 $BUILD_DIR/common ..."
if [[ "$SOURCE_KIND" == "cctv18" ]]; then
  unzip -q "$SRC_ARCHIVE" -d "$BUILD_DIR"
  mv "$BUILD_DIR/android_gki_kernel_common-${SOURCE_BRANCH}" "$BUILD_DIR/common"
else
  mkdir -p "$BUILD_DIR/common"
  tar -xzf "$SRC_ARCHIVE" -C "$BUILD_DIR/common"
fi

if [[ -f common/Makefile ]]; then
  ACTUAL_SUB="$(awk -F= '/^SUBLEVEL[[:space:]]*=/{gsub(/[[:space:]]/,"",$2); print $2; exit}' common/Makefile)"
  if [[ -n "$ACTUAL_SUB" ]]; then
    FULL_VERSION="${KERNEL_VERSION}.${ACTUAL_SUB}_gki-${FINAL_SUFFIX}"
    echo ">>> 检测到源码实际内核版本: ${KERNEL_VERSION}.${ACTUAL_SUB} ($FULL_VERSION)"
  fi
fi

if [[ -f common/scripts/setlocalversion ]]; then
  sed -i 's/ -dirty//g' common/scripts/setlocalversion
  sed -i '$i res=$(echo "$res" | sed '\''s/-dirty//g'\'')' common/scripts/setlocalversion
fi

# ===== 4. 集成 KernelSU =====
KSU_VERSION="none"
case "$KSU_TYPE" in
  kowsu)
    echo ">>> 集成 KowSU (KOWX712/KernelSU master，适配 MidoriSU 管理器签名)..."
    git clone --branch master https://github.com/KOWX712/KernelSU.git KernelSU
    bash KernelSU/kernel/setup.sh master
    if [[ -d KernelSU ]]; then
      KSU_VERSION=$(expr $(git -C KernelSU rev-list --count HEAD 2>/dev/null || echo 5000) + 30000)
      sed -i '/^ccflags-y.*KSU_KERNEL_DIR/c\ccflags-y += -I$(srctree)/$(src) -I$(srctree)/$(src)/include -I$(src) -I$(src)/include' KernelSU/kernel/Kbuild || true
      sed -E -i 's|^[[:space:]]*KSU_PACKAGE_NAME[[:space:]]*[:?]*=.*|KSU_PACKAGE_NAME := com.midori.supermanager|g' KernelSU/kernel/Kbuild || true
      sed -E -i 's|^[[:space:]]*KSU_EXPECTED_SIZE[[:space:]]*[:?]*=.*|KSU_EXPECTED_SIZE := 0x368|g' KernelSU/kernel/Kbuild || true
      sed -E -i 's|^[[:space:]]*KSU_EXPECTED_HASH[[:space:]]*[:?]*=.*|KSU_EXPECTED_HASH := b9ee6759de4794f954883458b722b97ae6527cb7709a051db9a2348c0eea1e42|g' KernelSU/kernel/Kbuild || true
    fi
    ;;
  xxksu)
    echo ">>> 集成 xxKSU (RexxSU/KernelSU rebase，适配 MidoriSU 管理器签名)..."
    git clone --branch rebase https://github.com/RexxSU/KernelSU.git KernelSU
    bash KernelSU/kernel/setup.sh rebase
    if [[ -d KernelSU ]]; then
      KSU_VERSION=$(expr $(git -C KernelSU rev-list --count HEAD 2>/dev/null || echo 5000) + 30000)
      sed -i '/^ccflags-y.*KSU_KERNEL_DIR/c\ccflags-y += -I$(srctree)/$(src) -I$(srctree)/$(src)/include -I$(src) -I$(src)/include' KernelSU/kernel/Kbuild || true
      sed -E -i 's|^[[:space:]]*KSU_PACKAGE_NAME[[:space:]]*[:?]*=.*|KSU_PACKAGE_NAME := com.midori.supermanager|g' KernelSU/kernel/Kbuild || true
      sed -E -i 's|^[[:space:]]*KSU_EXPECTED_SIZE[[:space:]]*[:?]*=.*|KSU_EXPECTED_SIZE := 0x368|g' KernelSU/kernel/Kbuild || true
      sed -E -i 's|^[[:space:]]*KSU_EXPECTED_HASH[[:space:]]*[:?]*=.*|KSU_EXPECTED_HASH := b9ee6759de4794f954883458b722b97ae6527cb7709a051db9a2348c0eea1e42|g' KernelSU/kernel/Kbuild || true
    fi
    ;;
  bakasu)
    echo ">>> 集成 BakaSU (Baka-SU/BakaSU main)..."
    git clone --branch main https://github.com/Baka-SU/BakaSU.git KernelSU
    bash KernelSU/kernel/setup.sh main
    echo 'CONFIG_KSU_FULL_NAME_FORMAT="%TAG_NAME%-%COMMIT_SHA%@mi-gki"' >> ./common/arch/arm64/configs/gki_defconfig
    [[ -d KernelSU ]] && KSU_VERSION=$(expr $(git -C KernelSU rev-list --count HEAD 2>/dev/null || echo 5000) + 30700)
    ;;
  ksunext)
    echo ">>> 集成 KernelSU Next (pershoot dev-susfs)..."
    curl -4 --retry 5 --retry-delay 3 --connect-timeout 15 -LSs \
      "https://raw.githubusercontent.com/pershoot/KernelSU-Next/refs/heads/dev-susfs/kernel/setup.sh" | bash -s dev-susfs
    (
      cd KernelSU-Next
      rm -rf .git
      KSU_VERSION=$(expr $(curl -4 -sI "https://api.github.com/repos/pershoot/KernelSU-Next/commits?sha=dev&per_page=1" | grep -i "link:" | sed -n 's/.*page=\([0-9]*\)>; rel="last".*/\1/p') + 30000 2>/dev/null || echo 32000)
      sed -i "s/KSU_VERSION_FALLBACK := 1/KSU_VERSION_FALLBACK := ${KSU_VERSION}/g" kernel/Kbuild || true
    )
    KSU_VERSION="$(grep -oE 'KSU_VERSION_FALLBACK := [0-9]+' KernelSU-Next/kernel/Kbuild 2>/dev/null | awk '{print $3}' || echo 32000)"
    (cd common/drivers/kernelsu && patch -p2 -N -F 3 < "$REPO_ROOT/other_patch/apk_sign.patch" || true)
    ;;
  ksu)
    echo ">>> 集成官方 KernelSU (tiann/KernelSU main)..."
    git clone --branch main https://github.com/tiann/KernelSU.git KernelSU
    bash KernelSU/kernel/setup.sh main
    KSU_VERSION=$(expr $(git -C KernelSU rev-list --count HEAD 2>/dev/null || echo 5000) + 30000)
    sed -i "s/DKSU_VERSION=16/DKSU_VERSION=${KSU_VERSION}/" KernelSU/kernel/Kbuild || true
    ;;
  none)
    echo ">>> 跳过内置 KSU（LKM 模式）"
    ;;
  *)
    echo "错误: 不支持的 --ksu '$KSU_TYPE'"
    exit 1
    ;;
esac

# ===== 5. 可选补丁与 defconfig =====
DEFCONFIG="$BUILD_DIR/common/arch/arm64/configs/gki_defconfig"

if [[ "$SUSFS_ENABLE" == [yY] && "$KSU_TYPE" != "none" ]]; then
  echo ">>> 应用 SUSFS 补丁..."
  if [[ "$SOURCE_KIND" == "cctv18" ]]; then
    git clone --depth=1 https://github.com/cctv18/susfs4oki.git susfs4ksu -b "oki-${ANDROID_VERSION}-${KERNEL_VERSION}"
  else
    SUSFS_REPO="https://gitlab.com/simonpunk/susfs4ksu"
    git ls-remote "$SUSFS_REPO" >/dev/null 2>&1 || SUSFS_REPO="https://github.com/midori01/susfs4ksu"
    git clone --depth=1 "$SUSFS_REPO" susfs4ksu -b "gki-${ANDROID_VERSION}-${KERNEL_VERSION}"
  fi
  cp ./susfs4ksu/kernel_patches/fs/* ./common/fs/
  cp ./susfs4ksu/kernel_patches/include/linux/* ./common/include/linux/
  if [[ -f "./susfs4ksu/kernel_patches/50_add_susfs_in_gki-${ANDROID_VERSION}-${KERNEL_VERSION}.patch" ]]; then
    (cd ./common && patch -p1 --forward -F 3 < "../susfs4ksu/kernel_patches/50_add_susfs_in_gki-${ANDROID_VERSION}-${KERNEL_VERSION}.patch" || true)
  fi
  if [[ "$KSU_TYPE" == "ksu" && -f ./susfs4ksu/kernel_patches/KernelSU/10_enable_susfs_for_ksu.patch ]]; then
    (cd ./KernelSU && patch -p1 --forward -F 3 < ../susfs4ksu/kernel_patches/KernelSU/10_enable_susfs_for_ksu.patch || true)
  elif [[ "$KSU_TYPE" == "kowsu" && -d ./KernelSU ]]; then
    curl -sSfL "https://github.com/midori01/KernelSU/commit/kow.patch" -o kow_susfs.patch && \
      (cd ./KernelSU && patch -p1 --forward -F 3 < ../kow_susfs.patch || true) || true
  elif [[ "$KSU_TYPE" == "xxksu" && -d ./KernelSU ]]; then
    curl -sSfL "https://github.com/midori01/KernelSU/commit/xx.patch" -o xx_susfs.patch && \
      (cd ./KernelSU && patch -p1 --forward -F 3 < ../xx_susfs.patch || true) || true
  fi
  printf '%s\n' \
    'CONFIG_KSU_SUSFS=y' \
    'CONFIG_KSU_SUSFS_HAS_MAGIC_MOUNT=y' \
    'CONFIG_KSU_SUSFS_SUS_PATH=y' \
    'CONFIG_KSU_SUSFS_SUS_MOUNT=y' \
    'CONFIG_KSU_SUSFS_AUTO_ADD_SUS_KSU_DEFAULT_MOUNT=y' \
    'CONFIG_KSU_SUSFS_AUTO_ADD_SUS_BIND_MOUNT=y' \
    'CONFIG_KSU_SUSFS_SUS_KSTAT=y' \
    'CONFIG_KSU_SUSFS_TRY_UMOUNT=y' \
    'CONFIG_KSU_SUSFS_AUTO_ADD_TRY_UMOUNT_FOR_BIND_MOUNT=y' \
    'CONFIG_KSU_SUSFS_SPOOF_UNAME=y' \
    'CONFIG_KSU_SUSFS_ENABLE_LOG=y' \
    'CONFIG_KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS=y' \
    'CONFIG_KSU_SUSFS_SPOOF_CMDLINE_OR_BOOTCONFIG=y' \
    'CONFIG_KSU_SUSFS_OPEN_REDIRECT=y' \
    'CONFIG_KSU_SUSFS_SUS_MAP=y' >> "$DEFCONFIG"
else
  echo "CONFIG_KSU_SUSFS=n" >> "$DEFCONFIG"
fi

cd "$BUILD_DIR/common"

if [[ "$KSU_TYPE" != "none" ]]; then
  echo "CONFIG_KSU=y" >> "$DEFCONFIG"
else
  echo "CONFIG_KSU=n" >> "$DEFCONFIG"
fi

printf '%s\n' \
  'CONFIG_TMPFS_XATTR=y' \
  'CONFIG_TMPFS_POSIX_ACL=y' \
  'CONFIG_CC_OPTIMIZE_FOR_PERFORMANCE=y' \
  'CONFIG_HEADERS_INSTALL=n' \
  'CONFIG_RUST=y' \
  'CONFIG_ANDROID_BINDER_IPC_RUST=m' >> "$DEFCONFIG"
sed -i 's/check_defconfig//' ./build.config.gki || true

if [[ "$LZ4_ENABLE" == [yY] ]]; then
  echo ">>> 应用 lz4 1.10.0 & zstd 1.5.7 补丁..."
  patch -p1 --forward -F 3 < "$REPO_ROOT/zram_patch/001-lz4.patch" || true
  patch -p1 --forward -F 3 < "$REPO_ROOT/zram_patch/002-zstd.patch" || true
fi

if [[ "$LZ4KD_ENABLE" == [yY] ]]; then
  echo ">>> 应用 LZ4KD 补丁..."
  patch -p1 --forward -F 3 < "$REPO_ROOT/other_patch/lz4kd.patch" || true
  printf '%s\n' \
    'CONFIG_ZSMALLOC=y' \
    'CONFIG_CRYPTO_LZ4HC=y' \
    'CONFIG_CRYPTO_LZ4K=y' \
    'CONFIG_CRYPTO_LZ4KD=y' \
    'CONFIG_CRYPTO_842=y' \
    'CONFIG_ZRAM_BACKEND_LZ4HC=y' \
    'CONFIG_ZRAM_BACKEND_LZ4K=y' \
    'CONFIG_ZRAM_BACKEND_LZ4KD=y' \
    'CONFIG_ZRAM_BACKEND_842=y' >> "$DEFCONFIG"
fi

if [[ "$BETTER_NET" == [yY] ]]; then
  echo ">>> 启用网络增强 (ipset + IPv6 NAT)..."
  printf '%s\n' \
    'CONFIG_NETFILTER_XT_MATCH_ADDRTYPE=y' \
    'CONFIG_NETFILTER_XT_SET=y' \
    'CONFIG_IP_SET=y' \
    'CONFIG_IP_SET_MAX=65534' \
    'CONFIG_IP_SET_BITMAP_IP=y' \
    'CONFIG_IP_SET_BITMAP_IPMAC=y' \
    'CONFIG_IP_SET_BITMAP_PORT=y' \
    'CONFIG_IP_SET_HASH_IP=y' \
    'CONFIG_IP_SET_HASH_IPMARK=y' \
    'CONFIG_IP_SET_HASH_IPPORT=y' \
    'CONFIG_IP_SET_HASH_IPPORTIP=y' \
    'CONFIG_IP_SET_HASH_IPPORTNET=y' \
    'CONFIG_IP_SET_HASH_IPMAC=y' \
    'CONFIG_IP_SET_HASH_MAC=y' \
    'CONFIG_IP_SET_HASH_NETPORTNET=y' \
    'CONFIG_IP_SET_HASH_NET=y' \
    'CONFIG_IP_SET_HASH_NETNET=y' \
    'CONFIG_IP_SET_HASH_NETPORT=y' \
    'CONFIG_IP_SET_HASH_NETIFACE=y' \
    'CONFIG_IP_SET_LIST_SET=y' \
    'CONFIG_IP6_NF_NAT=y' \
    'CONFIG_IP6_NF_TARGET_MASQUERADE=y' >> "$DEFCONFIG"
  patch -p1 --forward -F 3 < "$REPO_ROOT/other_patch/config.patch" || true
fi

if [[ "$BBR_ENABLE" == [yYdD] ]]; then
  echo ">>> 启用扩展 TCP 拥塞控制..."
  printf '%s\n' \
    'CONFIG_TCP_CONG_ADVANCED=y' \
    'CONFIG_TCP_CONG_BBR=y' \
    'CONFIG_TCP_CONG_CUBIC=y' \
    'CONFIG_TCP_CONG_VEGAS=y' \
    'CONFIG_TCP_CONG_NV=y' \
    'CONFIG_TCP_CONG_WESTWOOD=y' \
    'CONFIG_TCP_CONG_HTCP=y' >> "$DEFCONFIG"
  if grep -q "TCP_CONG_BRUTAL" net/ipv4/Kconfig 2>/dev/null; then
    echo "CONFIG_TCP_CONG_BRUTAL=y" >> "$DEFCONFIG"
  fi
  if [[ "$BBR_ENABLE" == [dD] ]]; then
    echo 'CONFIG_DEFAULT_TCP_CONG="bbr"' >> "$DEFCONFIG"
  else
    echo 'CONFIG_DEFAULT_TCP_CONG="cubic"' >> "$DEFCONFIG"
  fi
fi

if [[ "$DROIDSPACES_ENABLE" == [sSeE] ]]; then
  echo ">>> 启用 Droidspaces 容器支持 (GKI/米系补丁)..."
  patch -p1 --forward -F 3 < "$REPO_ROOT/droidspaces_patch/fix_sysvipc_kabi_a16-6.12.patch" || true
  patch -p1 --forward -F 3 < "$REPO_ROOT/droidspaces_patch/ntsync_compat_android16-6.12.patch" || true
  printf '%s\n' \
    'CONFIG_PID_NS=y' \
    'CONFIG_IPC_NS=y' \
    'CONFIG_USER_NS=y' \
    'CONFIG_SYSVIPC=y' \
    'CONFIG_DEVTMPFS=y' \
    'CONFIG_NAMESPACES=y' \
    'CONFIG_POSIX_MQUEUE=y' \
    'CONFIG_NETFILTER_XT_MATCH_ADDRTYPE=y' \
    'CONFIG_NETFILTER_XT_TARGET_LOG=y' \
    'CONFIG_NETFILTER_XT_MATCH_RECENT=y' \
    'CONFIG_NTSYNC=y' >> "$DEFCONFIG"
  if [[ "$DROIDSPACES_ENABLE" == [eE] ]]; then
    echo "CONFIG_BT_HCIVHCI=y" >> "$DEFCONFIG"
    echo "CONFIG_STATIC_USERMODEHELPER=n" >> "$DEFCONFIG"
  fi
fi

if [[ "$ADIOS_ENABLE" == [yY] ]]; then
  echo ">>> 启用 ADIOS I/O 调度器..."
  if [[ ! -f block/adios.c ]]; then
    patch -p1 --forward -F 3 < "$REPO_ROOT/other_patch/adios-6.12.patch" || true
  fi
  echo "CONFIG_MQ_IOSCHED_ADIOS=y" >> "$DEFCONFIG"
  echo "CONFIG_MQ_IOSCHED_DEFAULT_ADIOS=y" >> "$DEFCONFIG"
fi

if [[ "$REKERNEL_ENABLE" == [yY] ]]; then
  echo ">>> 启用 Re-Kernel..."
  if [[ ! -d drivers/rekernel ]]; then
    git clone --depth=1 https://github.com/Sakion-Team/Re-Kernel.git "$BUILD_DIR/ReKernel"
    cp -r "$BUILD_DIR/ReKernel/LKM-Source" drivers/rekernel
    sed -i 's/obj-m := rekernel.o/obj-$(CONFIG_REKERNEL) += rekernel.o/' drivers/rekernel/Makefile
    grep -q "rekernel" drivers/Makefile || echo 'obj-$(CONFIG_REKERNEL) += rekernel/' >> drivers/Makefile
    grep -q "drivers/rekernel/Kconfig" drivers/Kconfig || sed -i '/endmenu/i source "drivers/rekernel/Kconfig"' drivers/Kconfig
  fi
  echo "CONFIG_REKERNEL=y" >> "$DEFCONFIG"
  echo "CONFIG_REKERNEL_NETWORK=y" >> "$DEFCONFIG"
fi

if [[ "$BBG_ENABLE" == [yY] ]]; then
  echo ">>> 启用内核级基带保护 (BBG)..."
  echo "CONFIG_BBG=y" >> "$DEFCONFIG"
  git clone --depth=1 https://github.com/cctv18/Baseband-guard.git "$BUILD_DIR/Baseband-guard"
  bash "$BUILD_DIR/Baseband-guard/setup.sh"
  sed -i '/^config LSM$/,/^help$/{ /^[[:space:]]*default/ { /baseband_guard/! s/selinux/selinux,baseband_guard/ } }' security/Kconfig
fi

# 替换内核版本后缀
sed -i "\$s|echo \"\\\$res\"|echo \"-${FINAL_SUFFIX}\"|" ./scripts/setlocalversion
sed -i "s/^CONFIG_LOCALVERSION=.*/CONFIG_LOCALVERSION=\"-${FINAL_SUFFIX}\"/" "$DEFCONFIG"
sed -i 's/${scm_version}//' ./scripts/setlocalversion
echo "CONFIG_LOCALVERSION_AUTO=n" >> "$DEFCONFIG"

# ===== 6. 配置持久化 ccache 并编译 Image =====
export PATH="$TOOLCHAIN_DIR/clang19/bin:$TOOLCHAIN_DIR/build-tools-root/build-tools/bin:$TOOLCHAIN_DIR/rust/bin:$PATH"
export CCACHE_DIR="$CCACHE_DIR"
export CCACHE_MAXSIZE="$CCACHE_MAXSIZE"
export CCACHE_COMPILERCHECK="none"
export CCACHE_BASEDIR="$BUILD_DIR"
export CCACHE_NOHASHDIR="true"
export CCACHE_NOHARDLINK="true"
export CCACHE_SLOPPINESS="file_stat_matches,include_file_ctime,include_file_mtime,pch_defines,file_macro,time_macros"
"$CCACHE_BIN" -M "$CCACHE_MAXSIZE" >/dev/null
"$CCACHE_BIN" -o compression=true >/dev/null

COMMON_REAL_PATH="$(pwd -P)"
ROOT_REAL_PATH="$(dirname "$COMMON_REAL_PATH")"
KCFLAGS="-fdebug-prefix-map=$ROOT_REAL_PATH=. -fmacro-prefix-map=$ROOT_REAL_PATH=. -ffile-prefix-map=$ROOT_REAL_PATH=."
KCFLAGS+=" -no-canonical-prefixes -O2 -pipe -Wno-error -fno-stack-protector -D__ANDROID_COMMON_KERNEL__"
export KCFLAGS
export RUSTC="rustc" BINDGEN="bindgen" HOSTCC="clang"
export LIBCLANG_PATH="$TOOLCHAIN_DIR/clang19/lib"
export LLVM=1 LLVM_IAS=1 ARCH=arm64 SUBARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-
export LD=ld.lld HOSTLD=ld.lld AR=llvm-ar NM=llvm-nm AS=clang READELF=llvm-readelf
export OBJCOPY=llvm-objcopy OBJDUMP=llvm-objdump OBJSIZE=llvm-size STRIP=llvm-strip

# 移除 Clang -Werror=unused-command-line-argument，避免 Rust/prefix-map 编译报错（同步 cctv18 修复）
sed -i 's/^CLANG_FLAGS[[:space:]]*+=[[:space:]]*-Werror=unused-command-line-argument/# &/' scripts/Makefile.clang || true

source "./_setup_env.sh" 2>/dev/null || true

JOBS="$(nproc --all)"
echo ">>> 开始编译内核 (jobs=$JOBS, ccache=$CCACHE_DIR)..."
START_TS="$(date +%s)"

make -j"$JOBS" LLVM=1 ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
  CC="clang" HOSTCC="clang" LD="ld.lld" OBJCOPY="llvm-objcopy" \
  O=out gki_defconfig

make -j"$JOBS" LLVM=1 ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
  CC="$CCACHE_BIN $TOOLCHAIN_DIR/clang19/bin/clang" \
  HOSTCC="clang" LD="ld.lld" OBJCOPY="llvm-objcopy" \
  O=out Image 2>&1 | tee "$BUILD_DIR/build.log"

END_TS="$(date +%s)"
echo ">>> 内核 Image 编译完成，耗时 $((END_TS - START_TS)) 秒"
"$CCACHE_BIN" -s

IMAGE_PATH="$BUILD_DIR/common/out/arch/arm64/boot/Image"
test -f "$IMAGE_PATH"

# ===== 7. 可选 KPatch-Next =====
if [[ "$KPM_ENABLE" == [yY] ]]; then
  echo ">>> 应用 KPatch-Next (KPM)..."
  KPM_DIR="$CACHE_ROOT/kpatch-next"
  mkdir -p "$KPM_DIR"
  [[ -x "$KPM_DIR/kptools-linux" ]] || {
    curl -fL "https://github.com/KernelSU-Next/KPatch-Next/releases/latest/download/kptools-linux" -o "$KPM_DIR/kptools-linux"
    chmod +x "$KPM_DIR/kptools-linux"
  }
  [[ -f "$KPM_DIR/kpimg-linux" ]] || \
    curl -fL "https://github.com/KernelSU-Next/KPatch-Next/releases/latest/download/kpimg-linux" -o "$KPM_DIR/kpimg-linux"
  "$KPM_DIR/kptools-linux" -p -i "$IMAGE_PATH" -k "$KPM_DIR/kpimg-linux" -o "${IMAGE_PATH}.kpm"
  mv -f "${IMAGE_PATH}.kpm" "$IMAGE_PATH"
fi

# ===== 8. 打包 AnyKernel3 ZIP =====
AK3_CACHE="$CACHE_ROOT/AnyKernel3"
if [[ ! -d "$AK3_CACHE" ]]; then
  echo ">>> 首次缓存 AnyKernel3..."
  git clone --depth=1 https://github.com/cctv18/AnyKernel3.git "$AK3_CACHE"
  rm -rf "$AK3_CACHE/.git"
fi

AK3_STAGE="$BUILD_DIR/AnyKernel3"
rm -rf "$AK3_STAGE"
cp -a "$AK3_CACHE" "$AK3_STAGE"
cp -f "$IMAGE_PATH" "$AK3_STAGE/Image"

[[ "$LZ4KD_ENABLE" == [yY] ]] && cp -f "$REPO_ROOT/zram.zip" "$AK3_STAGE/zram.zip"
if [[ "$KPM_ENABLE" == [yY] ]]; then
  [[ -f "$CACHE_ROOT/kpatch-next/kpn.zip" ]] || \
    curl -fL "https://github.com/cctv18/KPatch-Next/releases/latest/download/kpn.zip" -o "$CACHE_ROOT/kpatch-next/kpn.zip"
  cp -f "$CACHE_ROOT/kpatch-next/kpn.zip" "$AK3_STAGE/kpn.zip"
fi

case "$KSU_TYPE" in
  kowsu)   KSU_TAG="KowSU" ;;
  xxksu)   KSU_TAG="xxKSU" ;;
  bakasu)  KSU_TAG="BakaSU" ;;
  ksunext) KSU_TAG="KSUNext" ;;
  ksu)     KSU_TAG="KSU" ;;
  *)       KSU_TAG="NoKSU" ;;
esac

ZIP_NAME="AnyKernel3_Mi_${KSU_TAG}_${KSU_VERSION}_${FULL_VERSION}_$(date +%Y%m%d-%H%M).zip"
ZIP_PATH="$OUT_DIR/$ZIP_NAME"
(cd "$AK3_STAGE" && zip -qr "$ZIP_PATH" ./*)

echo
echo "========== 打包完成 =========="
ls -lh "$ZIP_PATH"
sha256sum "$ZIP_PATH"
echo "=============================="
