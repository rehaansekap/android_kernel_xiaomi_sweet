#!/system/bin/sh
# sweet 6.18: ajustes de GPU y composición tras el arranque.
#
# GPU (A618, speed-bin 167 => máximo 800 MHz):
#  - Al arrancar la GPU queda fija en el nivel por defecto (180 MHz), porque
#    algo del sistema escribe max_pwrlevel=7. Con 180 MHz la interfaz va a
#    tirones (26 % de fotogramas tarde, GPU al 90-100 %). Se abre el rango
#    hasta el nivel más alto que no pase de 800 MHz. 825 MHz cuelga la GPU
#    en este silicio; el kernel R273+ ya no lo ofrece.
#  - Los nodos de kgsl-3d0 cuelgan del dispositivo de plataforma en 6.18 y
#    quedan con la etiqueta genérica "sysfs". En 4.14 eran vendor_sysfs_kgsl
#    (genfscon /class/kgsl), y el power HAL no puede escribir min/max_freq:
#    se reetiquetan.
#
# Composición (SDE): con un msm_drm antiguo las capas que el HWC manda al
# hardware de pantalla salen deformadas (franjas, texto repetido) cuando el
# recorte tiene desplazamiento, porque se leía mal el DT 4.14 (versión UBWC
# cruda 0x200 y highest-bank-bit 2 en vez de 1). En ese caso se desactivan
# las capas por hardware (SurfaceFlinger 1008, «Desactivar superposiciones
# de HW») y se vuelve a aplicar si surfaceflinger se reinicia. El msm_drm
# corregido escribe «sweet sde: ubwc_rev=» al arrancar y entonces se dejan
# activas.
#
# Para no aplicar algo: touch /data/adb/vx_gpu_180 (GPU a 180 MHz) o
# touch /data/adb/vx_hwc_capas (capas por hardware).
case "$(uname -r)" in 6.18*) ;; *) exit 0 ;; esac
L=/data/local/tmp/vx-servicios.log
K=/sys/class/kgsl/kgsl-3d0
FMAX=800000000

SDE_OK=$(dmesg | grep -m1 'sweet sde: ubwc_rev=')
# Diagnóstico del táctil: este script corre con uid 0 desde init; el shell de
# adb (sin root) no puede leer dmesg. Se guarda el probe de Goodix en
# /data/local/tmp para poder leerlo desde el PC.
dmesg | grep -iE 'goodix|gtx8|7-005d|input: goodix' > /data/local/tmp/vx-touch.log 2>/dev/null
until [ "$(getprop sys.boot_completed)" = 1 ]; do sleep 2; done
[ -n "$SDE_OK" ] && echo "$(date '+%T') SDE: msm_drm corregido, capas por hardware activas" >> $L
sleep 5

nivel_max() {
  i=0
  for f in $(cat $K/gpu_available_frequencies); do
    [ "$f" -le $FMAX ] && { echo $i; return; }
    i=$((i + 1))
  done
  echo 0
}

gpu() {
  [ -e /data/adb/vx_gpu_180 ] && return
  n=$(nivel_max)
  [ "$(cat $K/max_pwrlevel)" = "$n" ] && return
  echo "$n" > $K/max_pwrlevel
  echo "$(date '+%T') GPU: max_pwrlevel=$n ($(cut -d' ' -f$((n + 1)) $K/gpu_available_frequencies) Hz)" >> $L
}

# init.qcom.post_boot.sh del vendor (pensado para 4.14/WALT) pone sched_energy_aware=0;
# en 6.18 eso deja a CFS sin EAS y reparte carga a los núcleos grandes. Se reactiva.
# touch /data/adb/vx_sin_eas para dejarlo como lo deja el vendor.
eas() {
  [ -e /data/adb/vx_sin_eas ] && return
  [ "$(cat /proc/sys/kernel/sched_energy_aware 2>/dev/null)" = 0 ] || return
  echo 1 > /proc/sys/kernel/sched_energy_aware &&
    echo "$(date '+%T') EAS: reactivado (el vendor lo apaga)" >> $L
}

hwc() {
  [ -e /data/adb/vx_hwc_capas ] && return
  [ -n "$SDE_OK" ] && return
  service call SurfaceFlinger 1008 i32 1 >/dev/null 2>&1 &&
    echo "$(date '+%T') SurfaceFlinger: capas por hardware desactivadas (pid $1)" >> $L
}

R=$(readlink -f $K)
chcon -R u:object_r:vendor_sysfs_kgsl:s0 "$R" "$(readlink -f $K/devfreq)" 2>/dev/null
chcon u:object_r:vendor_sysfs_kgsl_shell:s0 "$R/perfcounter" 2>/dev/null
# Las tres que pueden leer las aplicaciones (juegos y motores miran el modelo
# de GPU); con la etiqueta general salía «Failed to open gpu_model»
for i in gpu_model gpuclk max_gpuclk; do chcon u:object_r:vendor_sysfs_kgsl_$i:s0 "$R/$i" 2>/dev/null; done
echo "$(date '+%T') GPU: nodos reetiquetados ($(ls -Z $K/devfreq/max_freq | cut -d' ' -f1))" >> $L

# pausa N: espera N segundos sin lanzar /system/bin/sleep (read con plazo sobre
# una tubería sin datos). En un bucle continuo, cada programa lanzado se nota en
# el calor y la batería.
pausa_abre() { mkfifo /dev/.vxp_$1 2>/dev/null; exec 9<>/dev/.vxp_$1; rm -f /dev/.vxp_$1; }
pausa() { read -t $1 -u9 vx_nada; }
# El HAL NXP del NFC puede quedarse girando en vacío con el NFC apagado: si se
# abre y se cierra con la CPU ocupada (al arrancar), a veces su hilo sigue leyendo
# sin fin una cola que ya no existe («NFC client received bad message»). Un núcleo
# entero al 100 %, calor y batería. Si gastó más de 15 s de CPU desde la vuelta
# anterior sin tener abierto /dev/nq-nci, se reinicia el servicio.
# Solo órdenes internas del shell mientras va bien. touch /data/adb/vx_nfc_libre: no vigilar.
nfc_t() { # deja en nt los tics de CPU del proceso $np
  read -r l 2>/dev/null < /proc/$np/stat || return 1
  set -- ${l##*) }; nt=$((${12} + ${13}))
}
nfc_vacio() {
  [ -e /dev/nq-nci ] && [ ! -e /data/adb/vx_nfc_libre ] || return
  if [ -z "$np" ] || [ ! -d /proc/$np ]; then
    ns=$(getprop | sed -n 's/^\[init\.svc\.\([^]]*nfc[^]]*hal[^]]*\)\]: \[running\].*/\1/p' | head -1)
    np=""; [ -n "$ns" ] && np=$(getprop init.svc_debug_pid.$ns)
    [ -n "$np" ] && nfc_t && na=$nt
    return
  fi
  nfc_t || return
  d=$((nt - na)); na=$nt
  [ $d -gt 1500 ] || return
  ls -l /proc/$np/fd 2>/dev/null | grep -q /dev/nq-nci && return
  echo "$(date '+%T') NFC: $ns giraba en vacío ($((d / 100)) s de CPU), reiniciado" >> $L
  setprop ctl.restart $ns; np=""
}

# Servicios de otros teléfonos que los ports traen y aquí no pueden funcionar: salen
# nada más empezar e init los relanza cada 5 s para siempre. Si un minuto después
# del arranque siguen así, se paran. Una sola vez.
#  - oplusHmbirdBpfManager (ColorOS): busca una biblioteca del vendor de Oppo.
#  - iorapd (HyperOS): pide /dev/iorap_dev, que el sweet no tiene en ningún kernel.
#  - vendor.imsrcsservice (HyperOS sobre vendor de MIUI 14): termina sin hacer nada.
bucles() {
  [ "${hb:-0}" -ge 3 ] && return
  hb=$((${hb:-0} + 1)); [ $hb -eq 3 ] || return
  for s in oplusHmbirdBpfManager iorapd vendor.imsrcsservice; do
    [ "$(getprop init.svc.$s)" = restarting ] || continue
    setprop ctl.stop $s
    echo "$(date '+%T') $s parado (fallaba en bucle)" >> $L
  done
}

hb=""
np=""
sf=""
pausa_abre servicios
while true; do
  gpu
  eas
  nfc_vacio
  bucles
  # pidof recorre todo /proc: solo si el anterior ya no existe
  if [ -n "$sf" ] && kill -0 $sf 2>/dev/null; then p=$sf; else p=$(pidof surfaceflinger); fi
  if [ -n "$p" ] && [ "$p" != "$sf" ]; then
    sleep 2
    hwc "$p"
    sf=$p
  fi
  pausa 30
done
