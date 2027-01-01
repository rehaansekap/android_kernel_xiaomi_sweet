#!/bin/sh
# parchear.sh <boot-entrada.img> <carga> <boot-salida.img> <magiskboot>
# Convierte el boot de la ROM (kernel 4.14) en uno con este kernel 6.18:
#  - kernel y DTB de <carga>/kernel y <carga>/dtb;
#  - cmdline de <carga>/cmdline;
#  - ramdisk de la ROM + archivos de <carga>/ramdisk; el /init de la ROM pasa
#    a /init.vx-real y /init es el de este kernel (que lo ejecuta al final).
# Si el boot ya lleva este kernel o VORTEX (existe vortex/.vx618) solo se cambian los archivos.
# Se usa en recovery (update-binary) y en el PC para probar la imagen resultante.
set -e
IN=$1; CARGA=$2; OUT=$3; MB=$4
W=$(dirname "$OUT")/vx-parche.$$
rm -rf "$W"; mkdir -p "$W"
cp "$IN" "$W/boot.img"
cd "$W"
"$MB" unpack -h boot.img >unpack.log 2>&1 || { cat unpack.log; exit 10; }
[ -f ramdisk.cpio ] || { echo "el boot no tiene ramdisk"; exit 11; }

if "$MB" cpio ramdisk.cpio "exists vortex/.vx618" 2>/dev/null; then
  echo "boot ya con 6.18: se actualiza"
  # vortex/ entero viene de la carga: borrarlo para que no queden archivos de
  # la versión anterior (p. ej. .ko que ya van integrados en el kernel).
  "$MB" cpio ramdisk.cpio "rm -r vortex" >/dev/null
else
  "$MB" cpio ramdisk.cpio "exists init" || { echo "el ramdisk no tiene /init"; exit 12; }
  "$MB" cpio ramdisk.cpio "mv init init.vx-real"
  echo "init de la ROM -> /init.vx-real"
fi

# Directorios y archivos de la carga (rutas relativas a <carga>/ramdisk)
R="$CARGA/ramdisk"
( cd "$R" && find . -mindepth 1 -type d | sed 's|^\./||' | sort ) > dirs.txt
( cd "$R" && find . -type f | sed 's|^\./||' | sort ) > files.txt
while read -r d; do "$MB" cpio ramdisk.cpio "mkdir 0755 $d"; done < dirs.txt
while read -r f; do
  case "$f" in
    init|vortex/busybox|*.sh|vortex/rt/*/bin/*) m=0750 ;;
    *) m=0644 ;;
  esac
  "$MB" cpio ramdisk.cpio "add $m $f $R/$f"
done < files.txt
"$MB" cpio ramdisk.cpio "exists init.vx-real" || { echo "falta /init.vx-real"; exit 13; }

# Kernel, DTB y cmdline
cp "$CARGA/kernel" kernel
# Algunos boot (p. ej. sweet2) llevan el DTB pegado al kernel (header v2 con
# DTB_SZ=0). En ese caso hay que sustituir kernel_dtb; si se deja el original
# y ademas se escribe la seccion dtb, el bootloader puede arrancar con el DTB
# viejo de 4.14. Respetar el layout que ya traia el boot.
if [ -f kernel_dtb ]; then
  cp "$CARGA/dtb" kernel_dtb
  rm -f dtb
else
  cp "$CARGA/dtb" dtb
fi
CMD=$(cat "$CARGA/cmdline")
# El modo de SELinux lo decide la ROM: hay ports con archivos del vendor mal etiquetados
# que solo arrancan en permisivo (HyperOS 4.0.100.1: sin él no leen el manifiesto del
# composer y se quedan en el logo). Si su boot no lo pide, no se toca.
case " $(sed -n 's/^cmdline=//p' header) " in
  *" androidboot.selinux=permissive "*)
    CMD="$CMD androidboot.selinux=permissive"
    echo "la ROM pide SELinux permisivo: se respeta" ;;
esac
grep -v '^cmdline=' header > header.new
echo "cmdline=$CMD" >> header.new
mv header.new header

# El 6.18 no abre todos los formatos de ramdisk, y sin comprimir puede no caber:
# el bootloader le deja unos 30 MB y este kernel ocupa 22. Lo que no sea seguro, a gzip.
F=$(sed -nE 's/^RAMDISK_FMT *\[(.*)\]/\1/p' unpack.log | head -n 1)
case "$F" in
  gzip|lz4_legacy|zstd) ;;
  *) "$MB" compress=gzip ramdisk.cpio ramdisk.gz >/dev/null 2>&1 && [ -s ramdisk.gz ] ||
       { echo "no se pudo comprimir el ramdisk (${F:-?})"; exit 15; }
     mv ramdisk.gz ramdisk.cpio
     echo "ramdisk ${F:-?} -> gzip" ;;
esac

"$MB" repack boot.img nuevo.img >repack.log 2>&1 || { cat repack.log; exit 14; }
# Más grande no arranca: se queda en el logo sin dejar ningún registro
R=$(sed -nE 's/^RAMDISK_SZ *\[([0-9]+)\]/\1/p' repack.log | tail -n 1)
[ "${R:-0}" -le 31000000 ] || { echo "el ramdisk de esta ROM no cabe: $R bytes"; exit 16; }
mv nuevo.img "$OUT"
cd /; rm -rf "$W"
echo "boot listo: $OUT"
