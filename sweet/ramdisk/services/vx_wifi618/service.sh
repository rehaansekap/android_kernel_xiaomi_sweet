#!/system/bin/sh
# Solo en el 6.18: en el 4.14 el WiFi lo lleva qcacld y no hay que tocar nada.
case "$(uname -r)" in 6.18*) ;; *) exit 0 ;; esac
MODDIR=${0%/*}
exec >>/data/local/tmp/vx-wifi.log 2>&1
echo "== $(date '+%F %T') arranque $(uname -r)"
# cnss-daemon también habla QMI con el firmware WLAN; con ath10k estorba.
# En los vendors AOSP el servicio es vendor.cnss-daemon; en el de MIUI, cnss-daemon.
sin_cnss() {
  for s in vendor.cnss-daemon cnss-daemon; do
    case "$(getprop init.svc.$s)" in
      running|restarting) setprop ctl.stop $s; echo "$(date '+%T') $s detenido" ;;
    esac
  done
}
sin_cnss
F=/dev/vxfw/ath10k/WCN3990/hw1.0
mkdir -p $F
cp $MODDIR/fw/firmware-5.bin $F/
B=$(cat $MODDIR/bdf 2>/dev/null); [ -n "$B" ] || B=bd_k6agl.bin
cp /vendor/firmware_mnt/image/$B $F/board.bin && echo "BDF $B"
chmod -R 755 /dev/vxfw
chcon -R u:object_r:vendor_firmware_file:s0 /dev/vxfw
echo -n /dev/vxfw > /sys/module/firmware_class/parameters/path
# MAC de fábrica: la deja nv_mac (vendor) en /data. Sin ella ath10k inventa una
# en cada arranque y el router ve un teléfono nuevo cada vez. No se escribe en
# el registro.
AP=/sys/module/ath10k_core/parameters
if [ -e $AP/vx_mac ]; then
  H=
  for f in /data/vendor/mac_addr/wlan_mac.bin /mnt/vendor/persist/wlan_mac.bin; do
    [ -f $f ] || continue
    H=$(grep -aoE '=[0-9A-Fa-f]{12}' $f | head -n 1 | cut -c2-)
    [ -n "$H" ] && break
  done
  case "$H" in
    ''|000000000000|?[13579bdfBDF]*) echo "MAC de fábrica: no hay una válida" ;;
    *) echo "$H" | sed 's/../&:/g;s/:$//' > $AP/vx_mac && echo "MAC de fábrica: puesta" ;;
  esac
fi
# País: sin él solo valen los canales comunes a todo el mundo (5 GHz pasivo)
PAIS=/data/local/tmp/vx-wifi-pais
pais() {
  local n i
  for n in "$(getprop gsm.operator.iso-country)" "$(getprop gsm.sim.operator.iso-country)" "$(cat $PAIS 2>/dev/null)"; do
    for i in $(echo "$n" | tr ',' ' '); do
      case "$i" in [A-Za-z][A-Za-z]) echo "$i" | tr a-z A-Z; return ;; esac
    done
  done
}
pon_pais() {
  local c=$(pais)
  [ -n "$c" ] && [ -x $MODDIR/bin/vx_pais ] || return
  [ "$($MODDIR/bin/vx_pais 2>/dev/null)" = "$c" ] && return
  $MODDIR/bin/vx_pais "$c"; local r=$?
  [ $r = 0 ] && echo "$c" > $PAIS
  echo "$(date '+%T') país $c rc=$r"
}
pon_pais
insmod $MODDIR/ko/wlan.ko; echo "wlan.ko rc=$?"
insmod $MODDIR/ko/ath10k_snoc.ko; echo "ath10k_snoc.ko rc=$?"
until [ "$(getprop sys.boot_completed)" = 1 ]; do sleep 2; done
sin_cnss
for i in $(seq 1 30); do [ -e /sys/class/net/wlan0 ] && break; sleep 1; done
echo "wlan0: $(cat /sys/class/net/wlan0/address 2>/dev/null || echo no)"
if [ "$(settings get global wifi_on)" != 0 ]; then
  /system/bin/svc wifi disable; sleep 2; /system/bin/svc wifi enable; echo "wifi reactivado"
fi
# El operador puede tardar en salir, o cambiar al viajar. Casi siempre no hay
# nada que hacer y «sleep» no despierta al teléfono.
for i in 1 2 3 4 5; do sleep 60; pon_pais; done
while sleep 1800; do pon_pais; done
