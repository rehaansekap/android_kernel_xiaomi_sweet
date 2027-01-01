#!/usr/bin/env bash
# Linux 6.18 for the Redmi Note 12 Pro 4G (sweet2): builds the kernel, the
# modules, the DTB and a device-specific neutral DTBO, and packs the
# recovery-flashable zip.
#
#   ./sweet/build.sh           everything -> out/linux-6.18-sweet-<name>.zip
#   ./sweet/build.sh kernel    only Image.gz, modules and DTB (no zip)
#
# Environment:
#   NAME       release name shown in uname -r (default: from git)
#   ROM        aosp (default) or miui, for ROMs with a MIUI/HyperOS vendor
#   TOOLCHAIN  AOSP prebuilts from sweet/toolchain.sh (~/.cache/sweet-toolchain)
#   FIRMWARE   folder with the GPU firmware (sweet/firmware, see firmware.sh)
#   OUT        output folder (out/)
#   JOBS       parallel jobs (nproc)
set -euo pipefail

SRC=$(cd "$(dirname "$0")/.." && pwd)
V=$SRC/sweet
OUT=${OUT:-$SRC/out}
K=$OUT/kernel
JOBS=${JOBS:-$(nproc)}
TC=${TOOLCHAIN:-$HOME/.cache/sweet-toolchain}
FW=${FIRMWARE:-$V/firmware}
MODE=${1:-all}
ROM=${ROM:-aosp}
NAME=${NAME:-$(git -C "$SRC" describe --tags --exact-match 2>/dev/null ||
	echo "dev-$(git -C "$SRC" rev-parse --short=8 HEAD)")}

die() { echo "ERROR: $*" >&2; exit 1; }
step() { echo; echo "==> $*"; }
case "$ROM" in aosp|miui) ;; *) die "ROM must be aosp or miui" ;; esac

# --- Toolchain --------------------------------------------------------------
CLANG=$TC/clang/clang-r596125
RUST=$TC/rust/1.91.1.p4
BT=$TC/build-tools/linux_musl-x86/bin
for d in "$CLANG/bin" "$RUST/bin" "$TC/clang-tools/linux-x86/bin" "$BT"; do
	[ -d "$d" ] || die "missing $d: run ./sweet/toolchain.sh first"
done
export PATH=$CLANG/bin:$RUST/bin:$TC/clang-tools/linux-x86/bin:$BT:/usr/bin:/bin
export LIBCLANG_PATH=$CLANG/lib
export KBUILD_BUILD_USER=${KBUILD_BUILD_USER:-sweet}
export KBUILD_BUILD_HOST=${KBUILD_BUILD_HOST:-linux}
CROSS=${CROSS_COMPILE_ARM64:-aarch64-linux-gnu-}
for t in ${CROSS}gcc zip cpio bc bison flex python3 dtc mkdtimg; do
	command -v "$t" >/dev/null || die "missing host tool $t (see README.md)"
done

KMAKE=(make -C "$SRC" O="$K" ARCH=arm64 LLVM=1 LOCALVERSION= -j"$JOBS")

# --- Kernel, in-tree modules and DTB ----------------------------------------
step "kernel $NAME"
mkdir -p "$K"
"${KMAKE[@]}" sweet_defconfig
"$SRC/scripts/config" --file "$K/.config" \
	--set-str LOCALVERSION "-android17-6-sweet-$NAME"
"${KMAKE[@]}" olddefconfig
"${KMAKE[@]}" Image.gz modules qcom/sm7150-xiaomi-sweet-android.dtb

# Out-of-tree style drivers (built with M= against the tree above).
ext() {
	local dir=$1; shift
	step "module $dir"
	"${KMAKE[@]}" M="$dir" MO="$K/ext/$dir" "$@" modules
}
ext drivers/gpu/msm_sde/msm VX_SWEET_DISP=y DISPLAY_ROOT="$SRC/drivers/gpu/msm_sde" \
	KERNEL_SRC="$SRC" KERNEL_ROOT="$SRC"
ext drivers/gpu/msm_kgsl
ext drivers/media/platform/msm/camera_vx
ext drivers/media/platform/msm/vidc_vx
ext drivers/misc/qseecom_dn
ext drivers/misc/vx_llcc
ext drivers/misc/vx_wlanctl
ext drivers/nfc/vx_nqnci
ext drivers/media/rc CONFIG_IR_SPI=m

[ "$MODE" = kernel ] && { echo; echo "kernel built in $K"; exit 0; }

# --- Helpers for the ramdisk ------------------------------------------------
TOOLS=$OUT/tools
mkdir -p "$TOOLS/src"

# fetch <url> <sha256> <file>
fetch() {
	[ -f "$3" ] && echo "$2  $3" | sha256sum -c --quiet 2>/dev/null && return
	curl -fsSL -o "$3.part" "$1"
	echo "$2  $3.part" | sha256sum -c --quiet || die "checksum mismatch: $1"
	mv "$3.part" "$3"
}

step "busybox 1.37.0"
if [ ! -x "$TOOLS/busybox" ]; then
	fetch https://busybox.net/downloads/busybox-1.37.0.tar.bz2 \
		3311dff32e746499f4df0d5df04d7eb396382d7e108bb9250e7b519b837043a4 \
		"$TOOLS/src/busybox-1.37.0.tar.bz2"
	rm -rf "$TOOLS/busybox-1.37.0"
	tar -xjf "$TOOLS/src/busybox-1.37.0.tar.bz2" -C "$TOOLS"
	make -C "$TOOLS/busybox-1.37.0" -s CROSS_COMPILE="$CROSS" defconfig
	# tc does not build against current kernel headers and the SHA hardware
	# acceleration is x86 only; the image is static.
	sed -i -e 's/^CONFIG_TC=y/# CONFIG_TC is not set/' \
		-e 's/^CONFIG_SHA1_HWACCEL=y/# CONFIG_SHA1_HWACCEL is not set/' \
		-e 's/^CONFIG_SHA256_HWACCEL=y/# CONFIG_SHA256_HWACCEL is not set/' \
		-e 's/^# CONFIG_STATIC is not set/CONFIG_STATIC=y/' "$TOOLS/busybox-1.37.0/.config"
	make -C "$TOOLS/busybox-1.37.0" -s CROSS_COMPILE="$CROSS" oldconfig </dev/null >/dev/null
	make -C "$TOOLS/busybox-1.37.0" -s CROSS_COMPILE="$CROSS" -j"$JOBS" busybox
	cp "$TOOLS/busybox-1.37.0/busybox" "$TOOLS/busybox"
fi

step "tinyalsa 2.0.0"
if [ ! -x "$TOOLS/tinymix" ]; then
	fetch https://github.com/tinyalsa/tinyalsa/archive/refs/tags/v2.0.0.tar.gz \
		573ae0b2d3480851c1d2a12503ead2beea27f92d44ed47b74b553ba947994ef1 \
		"$TOOLS/src/tinyalsa-2.0.0.tar.gz"
	rm -rf "$TOOLS/tinyalsa-2.0.0"
	tar -xzf "$TOOLS/src/tinyalsa-2.0.0.tar.gz" -C "$TOOLS"
	T=$TOOLS/tinyalsa-2.0.0
	for u in tinymix tinycap; do
		${CROSS}gcc -static -O2 -s -I"$T/include" -o "$TOOLS/$u" "$T/utils/$u.c" \
			"$T"/src/*.c -ldl 2>&1 | grep -v "dlopen' in statically linked" || true
		[ -x "$TOOLS/$u" ] || die "could not build $u"
	done
fi

step "magiskboot (Magisk v30.7)"
# magiskboot 31.x crashes on some ColorOS port boot images; 30.7 handles
# them and patches the RR boot images byte for byte the same.
if [ ! -x "$TOOLS/magiskboot" ]; then
	fetch https://github.com/topjohnwu/Magisk/releases/download/v30.7/Magisk-v30.7.apk \
		e0d32d2123532860f97123d927b1bb86c4e08e6fd8a48bfc6b5bee0afae9ebd5 \
		"$TOOLS/src/Magisk-v30.7.apk"
	unzip -p "$TOOLS/src/Magisk-v30.7.apk" lib/arm64-v8a/libmagiskboot.so > "$TOOLS/magiskboot"
	echo "d7440e2cd89899426e809554bf793baef9804ccbe5a52ce34a8b6242725d3c77  $TOOLS/magiskboot" |
		sha256sum -c --quiet || die "unexpected magiskboot"
	chmod 755 "$TOOLS/magiskboot"
fi

step "helpers"
for t in vxrmnet vx_nas vx_pais vx_prop vx_tapa; do
	${CROSS}gcc -static -O2 -s -Wall -o "$TOOLS/$t" "$V/tools/$t.c"
done

# --- GPU firmware -----------------------------------------------------------
GPU_FW="a615_zap.b00 a615_zap.b01 a615_zap.b02 a615_zap.elf a615_zap.mdt a618_gmu.bin a630_sqe.fw"
for f in $GPU_FW; do
	[ -f "$FW/$f" ] || die "missing $FW/$f: run ./sweet/firmware.sh or copy it from /vendor/firmware"
done

# --- Zip payload ------------------------------------------------------------
step "zip"
Z=$OUT/zip
rm -rf "$Z"
C=$Z/carga
R=$C/ramdisk
RT=$R/vortex/rt
mkdir -p "$R/lib/firmware" "$R/vortex/disp" "$R/vortex/dsp" "$Z/tools" "$Z/META-INF/com/google/android"

ko() { # ko <module.ko path relative to $K> <destination>
	[ -f "$K/$1" ] || die "module not built: $1"
	mkdir -p "$(dirname "$2")"
	"$CLANG/bin/llvm-strip" --strip-debug -o "$2" "$K/$1"
}

# Early modules, loaded by our init before Android's. The vortex folder keeps the
# layout of the VORTEX kernel: either can be installed on top of the other.
ko drivers/mailbox/qcom-apcs-ipc-mailbox.ko          "$R/vortex/apcs.ko"
ko drivers/soc/qcom/qcom_aoss.ko                     "$R/vortex/qcom_aoss.ko"
ko ext/drivers/gpu/msm_sde/msm/msm_drm.ko            "$R/vortex/msm_drm.ko"
ko ext/drivers/gpu/msm_kgsl/msm_kgsl.ko              "$R/vortex/msm_kgsl.ko"
ko ext/drivers/misc/qseecom_dn/qseecom_dn.ko         "$R/vortex/qseecom_dn.ko"
ko drivers/gpu/drm/display/drm_display_helper.ko     "$R/vortex/disp/drm_display_helper.ko"
ko drivers/gpu/drm/display/drm_dp_aux_bus.ko         "$R/vortex/disp/drm_dp_aux_bus.ko"
ko drivers/gpu/drm/drm_exec.ko                       "$R/vortex/disp/drm_exec.ko"
ko drivers/gpu/drm/drm_gpuvm.ko                      "$R/vortex/disp/drm_gpuvm.ko"
ko drivers/gpu/drm/scheduler/gpu-sched.ko            "$R/vortex/disp/gpu-sched.ko"
ko drivers/soc/qcom/ubwc_config.ko                   "$R/vortex/disp/ubwc_config.ko"
ko drivers/remoteproc/qcom_common.ko                 "$R/vortex/dsp/qcom_common.ko"
ko drivers/remoteproc/qcom_pil_info.ko               "$R/vortex/dsp/qcom_pil_info.ko"
ko drivers/remoteproc/qcom_q6v5.ko                   "$R/vortex/dsp/qcom_q6v5.ko"
ko drivers/remoteproc/qcom_q6v5_pas.ko               "$R/vortex/dsp/qcom_q6v5_pas.ko"
ko drivers/soc/qcom/rmtfs_mem.ko                     "$R/vortex/dsp/rmtfs_mem.ko"

# Services started by init (see ramdisk/early.sh).
mkdir -p "$RT"
cp -a "$V/ramdisk/services/." "$RT/"
ko ext/drivers/media/platform/msm/camera_vx/msm_cam_vx.ko "$RT/vx_camara618/msm_cam_vx.ko"
ko drivers/net/ipa/ipa.ko                            "$RT/vx_datos618/ko/ipa.ko"
ko drivers/net/ethernet/qualcomm/rmnet/rmnet.ko      "$RT/vx_datos618/ko/rmnet.ko"
ko drivers/soc/qcom/icc-bwmon.ko                     "$RT/vx_diario618/icc-bwmon.ko"
ko drivers/soc/qcom/qcom_stats.ko                    "$RT/vx_diario618/qcom_stats.ko"
ko ext/drivers/misc/vx_llcc/vx_llcc.ko               "$RT/vx_diario618/vx_llcc.ko"
ko drivers/block/zram/zram.ko                        "$RT/vx_diario618/zram.ko"
ko mm/zsmalloc.ko                                    "$RT/vx_diario618/zsmalloc.ko"
ko ext/drivers/media/rc/ir-spi.ko                    "$RT/vx_servicios618/ir-spi.ko"
ko ext/drivers/nfc/vx_nqnci/vx_nqnci.ko              "$RT/vx_servicios618/vx_nqnci.ko"
ko ext/drivers/media/platform/msm/vidc_vx/msm_vidc_vx.ko "$RT/vx_video618/msm_vidc_vx.ko"
ko drivers/net/wireless/ath/ath10k/ath10k_snoc.ko    "$RT/vx_wifi618/ko/ath10k_snoc.ko"
ko ext/drivers/misc/vx_wlanctl/wlan.ko               "$RT/vx_wifi618/ko/wlan.ko"
install -Dm755 "$TOOLS/tinymix" "$RT/vx_audio618/bin/tinymix"
install -Dm755 "$TOOLS/tinycap" "$RT/vx_audio618/bin/tinycap"
install -Dm755 "$TOOLS/vxrmnet" "$RT/vx_datos618/bin/vxrmnet"
install -Dm755 "$TOOLS/vx_nas"  "$RT/vx_red618/bin/vx_nas"
install -Dm755 "$TOOLS/vx_prop" "$RT/vx_red618/bin/vx_prop"
install -Dm755 "$TOOLS/vx_tapa" "$RT/vx_red618/bin/vx_tapa"
install -Dm755 "$TOOLS/vx_pais" "$RT/vx_wifi618/bin/vx_pais"
echo bd_k6agl.bin > "$RT/vx_wifi618/bdf"
# ath10k firmware descriptor for WCN3990 (linux-firmware
# ath10k/WCN3990/hw1.0/firmware-5.bin): only firmware features, no code.
mkdir -p "$RT/vx_wifi618/fw"
printf 'QCA-ATH10K\000w\001\000\000\000\004\000\000\000\244\344\276[\002\000\000\000\003\000\000\000@\000\014w\005\000\000\000\004\000\000\000\004\000\000\000\006\000\000\000\004\000\000\000\003\000\000\000' \
	> "$RT/vx_wifi618/fw/firmware-5.bin"
echo "$NAME" > "$RT/version"
chmod 755 "$RT"/run.sh "$RT"/*/*.sh

# Ramdisk root.
sed "s/SWEET_VERSION/$NAME/" "$V/ramdisk/init" > "$R/init"
chmod 755 "$R/init"
cp "$V/ramdisk/adb_debug.prop" "$R/"
: > "$R/force_debuggable"
install -m755 "$TOOLS/busybox" "$R/vortex/busybox"
install -m755 "$V/ramdisk/dsp/probe-modem.sh" "$R/vortex/dsp/probe-modem.sh"
install -m755 "$V/ramdisk/early.sh" "$R/vortex/early.sh"
echo "$NAME" > "$R/vortex/.vx618"
for f in $GPU_FW; do cp "$FW/$f" "$R/lib/firmware/"; done

# Boot image parts.
cp "$K/arch/arm64/boot/Image.gz" "$C/kernel"
cp "$K/arch/arm64/boot/dts/qcom/sm7150-xiaomi-sweet-android.dtb" "$C/dtb"
# sweet2: dtbo NEUTRO y propio de sweet2. Sustituye al dtbo de la ROM (que
# apunta a etiquetas de 4.14 que el DTB 6.18 ya no tiene y hace que ABL caiga a
# fastboot). No lleva valores de carga, térmicos, reguladores ni PMIC; no es el
# dtbo de sweet.
grep -qiE 'fcc|max-ua|fv-|thermal|regulator|pm6150|bq2597|ln8000|charger|battery|microvolt|microamp|L7C' \
	"$V/dtbo/sweet2-dtbo.dts" && die "sweet2-dtbo.dts no es neutro: contiene propiedades de carga/térmicas"
dtc -q -I dts -O dtb -o "$OUT/sweet2-dtbo.dtbo" "$V/dtbo/sweet2-dtbo.dts"
mkdtimg create "$C/dtbo.img" --page_size=4096 "$OUT/sweet2-dtbo.dtbo" >/dev/null
truncate -s 33554432 "$C/dtbo.img"
grep -aq 'sweet2-neutral1' "$C/dtbo.img" || die "el dtbo sweet2 no lleva la marca neutral"
for s in pm6150_charger pm6150_qg thermal_zones qcom,fcc qcom,fv L7C bq2597 ln8000 'Redmi Note 10' sweet-neutral; do
	grep -aq "$s" "$C/dtbo.img" && die "el dtbo sweet2 contiene un símbolo prohibido: $s"
done
cp "$V/config/cmdline" "$C/cmdline"
[ "$ROM" = aosp ] || sed -i 's/$/ vortex.miui=1/' "$C/cmdline"
echo "$ROM" > "$C/rom"

# Installer.
install -m755 "$TOOLS/magiskboot" "$Z/tools/magiskboot"
install -m755 "$V/installer/patch-boot.sh" "$Z/tools/patch-boot.sh"
sed "s/SWEET_VERSION/$NAME/g" "$V/installer/update-binary" > "$Z/META-INF/com/google/android/update-binary"
echo "#MAGISK" > "$Z/META-INF/com/google/android/updater-script"
(cd "$Z" && find carga tools -type f | LC_ALL=C sort | xargs sha256sum > SHA256SUMS)

ZIP=linux-6.18-sweet-$NAME.zip
[ "$ROM" = aosp ] || ZIP=linux-6.18-sweet-$NAME-$ROM.zip
rm -f "$OUT/$ZIP"
(cd "$Z" && zip -qr9X "$OUT/$ZIP" META-INF SHA256SUMS tools carga)

echo
(cd "$OUT" && sha256sum "$ZIP")
echo "done: $OUT/$ZIP"
