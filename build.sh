#!/bin/bash

# Some logics of this script are copied from [scripts/build_kernel]. Thanks to UtsavBalar1231.

# Ensure the script exits on error
set -eo pipefail

TOOLCHAIN_PATH=$HOME/zyc-clang/bin
GIT_COMMIT_ID=$(git rev-parse --short=8 HEAD)
TARGET_DEVICE=$1
RESUKISU_COMMIT=83850e8e93c5f7cfaec69cf03707f13e799df36a
ANYKERNEL_COMMIT=1ae369a5004c1a577e9d1aa68f49d0c4f8627fc6

if [ -z "$1" ]; then
    echo "Error: No argument provided, please specific a target device." 
    echo "If you need KernelSU, please add [ksu] as the second arg."
    echo "Examples:"
    echo "Build for lmi(K30 Pro/POCO F2 Pro) without KernelSU:"
    echo "    bash build.sh lmi"
    echo "Build for umi(Mi10) with KernelSU:"
    echo "    bash build.sh umi ksu"
    exit 1
fi



# if [ ! -d $TOOLCHAIN_PATH ]; then
#     echo "TOOLCHAIN_PATH [$TOOLCHAIN_PATH] does not exist."
#     echo "Please ensure the toolchain is there, or change TOOLCHAIN_PATH in the script to your toolchain path."
#     exit 1
# fi

echo "TOOLCHAIN_PATH: [$TOOLCHAIN_PATH]"
export PATH="$TOOLCHAIN_PATH:$PATH"

if ! command -v aarch64-linux-gnu-ld >/dev/null 2>&1; then
    echo "[aarch64-linux-gnu-ld] does not exist, please check your environment."
    exit 1
fi

if ! command -v arm-linux-gnueabi-ld >/dev/null 2>&1; then
    echo "[arm-linux-gnueabi-ld] does not exist, please check your environment."
    exit 1
fi

if ! command -v clang >/dev/null 2>&1; then
    echo "[clang] does not exist, please check your environment."
    exit 1
fi


# Enable ccache for speed up compiling 
export CCACHE_DIR="$HOME/.cache/ccache_mikernel" 
export CC="ccache gcc"
export CXX="ccache g++"
export PATH="/usr/lib/ccache:$PATH"
echo "CCACHE_DIR: [$CCACHE_DIR]"


MAKE_ARGS="ARCH=arm64 SUBARCH=arm64 O=out CC=clang LLVM=1 LLVM_IAS=1 CROSS_COMPILE=aarch64-linux-gnu- CROSS_COMPILE_ARM32=arm-linux-gnueabi- CROSS_COMPILE_COMPAT=arm-linux-gnueabi- CLANG_TRIPLE=aarch64-linux-gnu-"


if [ "$1" == "j1" ]; then
    make $MAKE_ARGS -j1
    exit
fi

if [ "$1" == "continue" ]; then
    make $MAKE_ARGS -j$(nproc)
    exit
fi

if [[ "$TARGET_DEVICE" != "elish" ]]; then
    echo "This workflow is configured only for elish."
    exit 1
fi

if [ ! -f "config/rom-kernel.config" ]; then
    echo "config/rom-kernel.config is missing."
    exit 1
fi


# Check clang is existing.
echo "[clang --version]:"
clang --version



KSU_ZIP_STR=NoKernelSU
if [ "$2" == "ksu" ]; then
    KSU_ENABLE=1
    KSU_ZIP_STR=ReSukiSU-SUSFS
else
    KSU_ENABLE=0
fi


echo "TARGET_DEVICE: $TARGET_DEVICE"

if [ $KSU_ENABLE -eq 1 ]; then
    echo "KSU is enabled"
    curl -fLSs "https://raw.githubusercontent.com/ReSukiSU/ReSukiSU/${RESUKISU_COMMIT}/kernel/setup.sh" -o /tmp/elish-resukisu-setup.sh
    bash /tmp/elish-resukisu-setup.sh "$RESUKISU_COMMIT"
    test "$(git -C KernelSU rev-parse HEAD)" = "$RESUKISU_COMMIT"
    echo "Applying the reviewed elish SUSFS 2.3.0 integration patch"
    echo "40a6f6f3631c13863d7ef63eb896ef7915dd08964d79109e15b487d1ac8e2777  patches/elish-susfs-2.3.0.patch" | sha256sum -c -
    git apply --check patches/elish-susfs-2.3.0.patch
    git apply patches/elish-susfs-2.3.0.patch
else
    echo "KSU is disabled"
fi

echo "Skipping Baseband-guard to preserve the LineageOS kernel behavior."


echo "Cleaning..."

rm -rf out/
rm -rf anykernel/

echo "Clone AnyKernel3 for packing kernel (repo: https://github.com/liyafe1997/AnyKernel3)"
git init anykernel
git -C anykernel remote add origin https://github.com/liyafe1997/AnyKernel3
git -C anykernel fetch --depth=1 origin "$ANYKERNEL_COMMIT"
git -C anykernel checkout --detach FETCH_HEAD
test "$(git -C anykernel rev-parse HEAD)" = "$ANYKERNEL_COMMIT"

# ------------- Building for AOSP -------------

echo "Building for AOSP......"
mkdir -p out
cp config/rom-kernel.config out/.config
make $MAKE_ARGS olddefconfig

if [ $KSU_ENABLE -eq 1 ]; then
    scripts/config --file out/.config \
    -e KSU \
    -e THREAD_INFO_IN_TASK \
    -e REKERNEL \
    -d KSU_MANUAL_HOOK \
    -d KSU_TRACEPOINT_HOOK \
    -e KSU_SUSFS \
    -e KSU_SUSFS_SUS_PATH \
    -e KSU_SUSFS_SUS_MOUNT \
    -e KSU_SUSFS_SUS_KSTAT \
    -e KSU_SUSFS_SPOOF_UNAME \
    -e KSU_SUSFS_ENABLE_LOG \
    -e KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS \
    -e KSU_SUSFS_SPOOF_CMDLINE_OR_BOOTCONFIG \
    -e KSU_SUSFS_OPEN_REDIRECT \
    -e KSU_SUSFS_SUS_MAP
   
else
    scripts/config --file out/.config -d KSU
fi

# LineageOS 24.0 ships LTO/CFI/SCS with AOSP clang 22; ZyC-Clang 15 builds keep them off.
# elish loads no vendor kernel modules, so this does not affect module loading.
# MEMFD_ASHMEM_SHIM stays enabled: the Android 17 ROM kernel enables it.
scripts/config --file out/.config     -d LTO_CLANG     -d CFI_CLANG     -d SHADOW_CALL_STACK     -d KPROBES     -d KFENCE     -e MEMFD_ASHMEM_SHIM

make $MAKE_ARGS olddefconfig
grep -qx 'CONFIG_MEMFD_ASHMEM_SHIM=y' out/.config
if [ $KSU_ENABLE -eq 1 ]; then
    grep -qx 'CONFIG_KSU=y' out/.config
    grep -qx '# CONFIG_KSU_MANUAL_HOOK is not set' out/.config
    grep -qx 'CONFIG_KSU_SUSFS=y' out/.config
fi
make $MAKE_ARGS -j$(nproc) 


if [ -f "out/arch/arm64/boot/Image" ]; then
    echo "The file [out/arch/arm64/boot/Image] exists. AOSP Build successfully."
else
    echo "The file [out/arch/arm64/boot/Image] does not exist. Seems AOSP build failed."
    exit 1
fi

cp out/.config kernel.config
{
    echo "kernel_source_commit=$(git rev-parse HEAD)"
    echo "resukisu_commit=$RESUKISU_COMMIT"
    echo "anykernel_commit=$ANYKERNEL_COMMIT"
    echo "device=$TARGET_DEVICE"
    echo "rom=lineage-24.0-20261013-UNOFFICIAL-elish"
    echo "hook=susfs-inline"
    echo "susfs=v2.3.0"
    echo "susfs_backport_commit=0b8a115ddd4125dbda533a607f8de8ef2a08d56e"
    sha256sum patches/elish-susfs-2.3.0.patch
    echo "kpm=disabled"
    clang --version
    sha256sum config/rom-kernel.config kernel.config out/arch/arm64/boot/Image
} > build-info.txt

echo "Generating [out/arch/arm64/boot/dtb]......"
find out/arch/arm64/boot/dts -name '*.dtb' -exec cat {} + >out/arch/arm64/boot/dtb

rm -rf anykernel/kernels/

mkdir -p anykernel/kernels/

# Patch for SukiSU KPM support. 
#if [ $KSU_ENABLE -eq 1 ]; then
#    cd out/arch/arm64/boot/
#    wget https://github.com/SukiSU-Ultra/SukiSU_KernelPatch_patch/releases/download/0.12.2/patch_linux
#    chmod +x patch_linux
#    ./patch_linux
#    rm Image
#    mv oImage Image
#    cd -
#fi

cp out/arch/arm64/boot/Image anykernel/kernels/
#cp out/arch/arm64/boot/dtb anykernel/kernels/

cd anykernel 

ZIP_FILENAME=Kernel_AOSP_${TARGET_DEVICE}_${KSU_ZIP_STR}_$(date +'%Y%m%d_%H%M%S')_anykernel3_${GIT_COMMIT_ID}.zip

zip -r9 $ZIP_FILENAME ./* -x .git .gitignore out/ ./*.zip

mv $ZIP_FILENAME ../

cd ..


echo "Build for AOSP finished."


echo "Done. The flashable zip is: [./$ZIP_FILENAME]"
