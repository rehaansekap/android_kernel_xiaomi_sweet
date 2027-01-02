#!/system/bin/sh
# Sweet, Linux 6.18: ejecuta los drivers y ajustes que viajan en el boot. Lo
# lanza init (las líneas las añade early.sh al init.rc), como root en el dominio
# su, que el kernel abre solo para init (security/selinux/sweet_policy.c):
#   run.sh post-fs-data   scripts post-fs-data.sh, uno tras otro (bloquea)
#   run.sh services       scripts service.sh en segundo plano (una sola vez)
# Para saltar uno: touch /data/adb/vortex/desactivar/<id> (p. ej. vx_audio618).
# Si hay un módulo de root activo con el mismo id, gana el módulo.
# init mata el grupo de procesos (y su cgroup uid_0/pid_N) de lo que lanza con
# exec en cuanto termina: los service.sh y los bucles en segundo plano morirían.
# Por eso se sale a los cgroups raíz y a una sesión propia (setsid -w espera,
# así post-fs-data sigue bloqueando a init hasta acabar).
if [ -z "$VXRT_SESION" ]; then
  for g in /acct /dev/cg2_bpf /sys/fs/cgroup; do
    [ -f $g/cgroup.procs ] && echo $$ > $g/cgroup.procs 2>/dev/null
  done
  VXRT_SESION=1 exec setsid -w /system/bin/sh "$0" "$@"
fi
R=${0%/*}; E=$1; L=/data/local/tmp/vx-rt.log
log() { echo "$(date '+%T') $E: $*" >> $L; }
case "$E" in
  post-fs-data) [ -f $R/.pfd ] && exit 0; : > $R/.pfd ;;
  services) [ -f $R/.svc ] && exit 0; : > $R/.svc ;;
  *) exit 1 ;;
esac
log "inicio ($(cat $R/version 2>/dev/null))"
for d in $R/vx_*; do
  [ -d "$d" ] || continue
  id=${d##*/}
  if [ -d /data/adb/modules/$id ] && [ ! -f /data/adb/modules/$id/disable ]; then
    log "$id: hay un módulo de root activo; se usa ese"; continue
  fi
  [ -f /data/adb/vortex/desactivar/$id ] && { log "$id: desactivado"; continue; }
  case "$E" in
    post-fs-data)
      [ -f $d/post-fs-data.sh ] || continue
      ( cd $d && /system/bin/sh $d/post-fs-data.sh; rc=$?; log "$id post-fs-data rc=$rc" ) &
      ;;
    services)
      [ -f $d/service.sh ] || continue
      ( cd $d && setsid /system/bin/sh $d/service.sh </dev/null >/dev/null 2>&1 & ); log "$id service lanzado" ;;
  esac
done
[ "$E" = post-fs-data ] && wait
log "fin"
