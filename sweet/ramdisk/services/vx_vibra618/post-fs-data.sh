#!/system/bin/sh
# sweet2 6.18: motor de vibración Awinic AW8622X (AW86224_5, I2C 9, 0x5a).
# Se carga en post-fs-data, antes de class_start hal: la HAL
# vendor.qti.hardware.vibrator busca un /dev/input con FF al arrancar.
# Solo si el DT trae el nodo.
case "$(uname -r)" in 6.18*) ;; *) exit 0 ;; esac
M=${0%/*}; L=/data/local/tmp/vx-vibra.log
if ! ls -d /proc/device-tree/soc/geniqup@ac0000/i2c@a8c000/aw8624_haptic@5a > /dev/null 2>&1; then
  echo "$(date '+%T') sin nodo haptic en el DT; no se carga" >> $L
  exit 0
fi
# El driver pide aw8622x_haptic.bin unos segundos después del probe, cuando
# firmware_class.path puede ser ya /dev/vxfw (lo cambian otros módulos).
mkdir -p /dev/vxfw
cp /vendor/firmware/aw8622x_haptic.bin /vendor/firmware/aw8622x_rtp.bin /vendor/firmware/aw8622x_osc_rtp_24K_5s.bin /dev/vxfw/ 2>> $L
chmod 755 /dev/vxfw; chmod 644 /dev/vxfw/aw8622x*
chcon u:object_r:vendor_firmware_file:s0 /dev/vxfw /dev/vxfw/aw8622x* 2>> $L
# Integrado en el kernel con CONFIG_VORTEX_AW862XX; si viene .ko se carga.
if grep -q '^aw862xx_vx ' /proc/modules; then r=ya; elif [ ! -f $M/aw862xx_vx.ko ]; then r=integrado; else insmod $M/aw862xx_vx.ko 2>> $L; r=$?; fi
echo "$(date '+%T') insmod=$r input=$(grep -l aw8622x_haptic /sys/class/input/event*/device/name 2>/dev/null | cut -d/ -f5)" >> $L
