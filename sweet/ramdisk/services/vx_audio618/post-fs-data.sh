#!/system/bin/sh
# Solo en el 6.18 y con la tarjeta del DT activada (dtb-audio).
case "$(uname -r)" in 6.18*) ;; *) exit 0 ;; esac
[ "$(tr -d '\0' < /proc/device-tree/sound/status 2>/dev/null)" = okay ] || exit 0
W=/dev/vxaudio
mkdir -p $W
exec >>/data/local/tmp/vx-audio.log 2>&1
echo "== $(date '+%F %T') post-fs-data $(uname -r)"
# Bluetooth A2DP: la ROM lo hace por el ADSP (offload, SLIM_7/split A2DP), ruta
# que el 6.18 no tiene: la salida no abría (-19) y los auriculares no sonaban.
# Sin offload, la pila BT codifica en la CPU (SBC/AAC/LDAC) y la ROM carga
# audio_policy_configuration_a2dp_offload_disabled.xml.
[ "$(getprop persist.bluetooth.a2dp_offload.disabled)" = true ] || {
  setprop persist.bluetooth.a2dp_offload.disabled true; echo "A2DP: offload desactivado"; }

# Tamaño de bloque de las salidas y entradas rápidas. El vendor pide 192 y 144
# muestras (4 y 3 ms), que en el 4.14 iban por la sesión de baja latencia del
# DSP. q6asm-dai solo abre sesiones normales y obliga a múltiplos de 480 (10
# ms): el núcleo redondeaba a 480 y la HAL seguía contando con 192, así que
# escribía a tirones, perdía la cuenta de lo sonado y llenaba el registro con
# 250 avisos «underrun» por segundo. Pidiendo 480 los dos coinciden.
setprop vendor.audio_hal.period_size 480
setprop vendor.audio_hal.in_period_size 480

# Calibración de audio de Xiaomi (ACDB). Con /dev/msm_audio_cal
# libacdbloader se la da al kernel y este al DSP. En un kernel sin él,
# la HAL se cae en acdb_loader_deallocate_ACDB: se oculta la librería y sigue sin
# calibración. Para volver a eso a mano: touch /data/adb/vortex/sin_acdb
# «service.sh vigila_acdb» lo hace solo si la HAL se cae al arrancar: escribe
# ahí la versión del kernel, para que el siguiente lo vuelva a intentar.
: > $W/empty.so; chcon u:object_r:vendor_file:s0 $W/empty.so
NO=$(cat /data/adb/vortex/sin_acdb 2>/dev/null)
if [ -e /dev/msm_audio_cal ] && { [ ! -e /data/adb/vortex/sin_acdb ] ||
     [ -n "$NO" -a "$NO" != "$(uname -r)" ]; }; then
  echo "calibración ACDB: sí"; : > $W/acdb
else
  for l in /vendor/lib/libacdbloader.so /vendor/lib64/libacdbloader.so; do
    [ -e $l ] && mount -o bind $W/empty.so $l && echo "oculto $l"
  done
fi

# Rutas del mixer para la tarjeta upstream:
# - reproducción hacia PRI_MI2S_RX (AW88263S), con un frontend por salida de la
#   HAL (dts/sweet-audio-fe.dtso): música MultiMedia1 = pcm 0, salida rápida
#   MultiMedia5 = pcm 5, ULL MultiMedia8 = pcm 6, VoIP MultiMedia3 = pcm 7 (o 3).
#   Antes iban todas al pcm 0: un juego abre dos a la vez (música y efectos),
#   la segunda daba EBUSY y la HAL, al fallar, apagaba la mezcla de la primera.
#   El DSP solo tiene 8 sesiones en este driver: MultiMedia10 y 16 de stock
#   pasan a 3 y 8; las de compress (sin dispositivo) a 7, que no está en uso;
#   "speaker" con el perfil Music;
# - auricular ("handset"): AW de arriba (Speaker, 0x34) con el perfil Receiver
#   y el de abajo atenuado, como aw_dev_0_prof=Receiver del overlay de stock;
# - captura: MultiMedia2 (pcm 2) desde TX_CODEC_DMA_TX_3, micro principal
#   (AMIC1 -> ADC1 -> SWR_ADC0 -> DEC0) para "handset-mic" y "speaker-mic"; la
#   de VoIP y la rápida, MultiMedia6 (pcm 8), para no pisar otra grabación;
# - auriculares con cable (solo con dts/sweet-jack.dtso): RX_CODEC_DMA_RX_0;
# - llamadas: VoiceMMode1 (pcm 4, q6voice) de TX_CODEC_DMA_TX_3 a PRI_MI2S_RX;
#   las de la SIM 2, VoiceMMode2 (pcm 13, solo con dts/sweet-voz-sim2.dtso);
# El overlay estático de stock (aplicado encima por la HAL) redefine esas rutas
# con los controles del kernel 4.14 (aw_dev_*, dos micros DEC0/DEC1 sin
# "ADCn Switch"); se adapta igual. audio_route lee el XML en una pasada: una
# subruta debe existir antes de usarse, así que cada ruta se sustituye en su
# sitio (no al final). Se conserva la ganancia que la ROM da al micro principal
# («ADC1 Volume»): la calibración del DSP cuenta con ella.
AMIC1='        <ctl name="TX DEC0 MUX" value="SWR_MIC" />
        <ctl name="TX SMIC MUX0" value="ADC0" />
        <ctl name="ADC1_MIXER Switch" value="1" />
        <ctl name="ADC1 Switch" value="1" />
        <ctl name="TX_AIF1_CAP Mixer DEC0" value="1" />'
ruta() {
  n=$1; shift
  { echo "    <path name=\"$n\">"; printf '%s\n' "$@"; echo '    </path>'; } > $W/ruta-$n
}
ruta handset '        <ctl name="Speaker Profile Set" value="Receiver" />' \
             '        <ctl name="Bottom PCM Playback Volume" value="720" />'
# Altavoz (sweet2): la ruta completa de stock funciona en 6.18, pero hay que
# abrir a mano los puertos SoundWire que el 4.14 abría solo:
#   - RX INT0/RX0 -> EAR (RDAC3_MUX=RX1) necesita HPHL Switch=1;
#   - RX INT2/RX1 -> AUX necesita LO Switch=1;
#   - EXT PA=enable enciende los FS1815 (el hook de DAPM también, pero así se
#     reproduce la ruta de fábrica tal cual).
# La ruta mínima de xun (solo AUX, RX INT2 desde RX0) deja el altavoz mudo en
# sweet2; la combinación stock + HPHL/LO es la verificada por el usuario.
ruta speaker '        <ctl name="RX_MACRO RX0 MUX" value="AIF1_PB" />' \
             '        <ctl name="RX_MACRO RX1 MUX" value="AIF1_PB" />' \
             '        <ctl name="RX INT0_1 MIX1 INP0" value="RX0" />' \
             '        <ctl name="RX INT0 DEM MUX" value="CLSH_DSM_OUT" />' \
             '        <ctl name="EAR_RDAC Switch" value="1" />' \
             '        <ctl name="RDAC3_MUX" value="RX1" />' \
             '        <ctl name="RX_EAR Mode" value="ON" />' \
             '        <ctl name="RX INT2_1 MIX1 INP0" value="RX1" />' \
             '        <ctl name="RX HPH Mode" value="CLS_AB" />' \
             '        <ctl name="AUX_RDAC Switch" value="1" />' \
             '        <ctl name="HPHL Switch" value="1" />' \
             '        <ctl name="LO Switch" value="1" />' \
             '        <ctl name="RX_RX2 Digital Volume" value="84" />' \
             '        <ctl name="RX_RX0 Digital Volume" value="84" />' \
             '        <ctl name="RX_RX1 Digital Volume" value="84" />' \
             '        <ctl name="EXT PA" value="enable" />'
MICS='handset-mic speaker-mic dmic-endfire handset-dmic-endfire speaker-dmic-endfire camcorder-dmic handset-dmic-music handset-dmic-voice handset-stereo-dmic-ef asr-mic'
for n in $MICS; do ruta $n "$AMIC1"; done
RUTAS="handset|speaker|$(echo $MICS | tr ' ' '|')"
DT=/proc/device-tree/sound
if [ -d $DT/mm5-dai-link ]; then
  FE=1 LL=5 ULL=6 VOIP=7 CAP=8
  # El device tree lo pone en el 3 para que lo vea la proximidad de algunas ROMs
  [ -e $DT/mm3-dai-link/vortex,pcm ] && VOIP=3
  cat > $W/mezcla.sed <<'FIN'
s/(WSA_CDC_DMA_RX_0|PRI_MI2S_RX|RX_CDC_DMA_RX_0) Audio Mixer MultiMedia1[1-5]"/\1 Audio Mixer MultiMedia7"/g
s/(WSA_CDC_DMA_RX_0|PRI_MI2S_RX|RX_CDC_DMA_RX_0) Audio Mixer MultiMedia10"/\1 Audio Mixer MultiMedia3"/g
s/(WSA_CDC_DMA_RX_0|PRI_MI2S_RX|RX_CDC_DMA_RX_0) Audio Mixer MultiMedia16"/\1 Audio Mixer MultiMedia8"/g
s/WSA_CDC_DMA_RX_0 Audio Mixer/PRI_MI2S_RX Audio Mixer/g
s/MultiMedia(8|10|16) Mixer TX_CDC_DMA_TX_3/MultiMedia6 Mixer TX_CODEC_DMA_TX_3/g
FIN
else
  # DTB antiguo, sin los frontends nuevos: todo por el pcm 0, como antes.
  FE= LL=0 ULL=0 VOIP=0 CAP=2
  echo 's/(WSA_CDC_DMA_RX_0|PRI_MI2S_RX) Audio Mixer MultiMedia[0-9]+/PRI_MI2S_RX Audio Mixer MultiMedia1/g' > $W/mezcla.sed
fi
if [ -d $DT/wcd-playback-dai-link ]; then
  # Conector de 3,5 mm: en los XML, RX_CDC_DMA_RX_0 solo lo usan las rutas
  # «headphones» (las de «handset» las redefine el overlay con PRI_MI2S_RX).
  # «HPHx Switch» abre los puertos SoundWire, que el 4.14 abría solo.
  JACK=1
  cat >> $W/mezcla.sed <<'FIN'
s/RX_CDC_DMA_RX_0_Voice Mixer VoiceMMode([12])/RX_CODEC_DMA_RX_0 Voice Mixer VoiceMMode\1/g
s/RX_CDC_DMA_RX_0 Audio Mixer/RX_CODEC_DMA_RX_0 Audio Mixer/g
s#<path name="headphones">#<path name="headphones">\n        <ctl name="HPHL Switch" value="1" />\n        <ctl name="HPHR Switch" value="1" />#
s#<path name="headset-mic">#<path name="headset-mic">\n        <ctl name="ADC2 Switch" value="1" />#
FIN
else
  JACK=
fi
# Proximidad por ultrasonido (solo con dts/sweet-mius.dtso): la HAL de stock ya
# trae las rutas «ultrasound-*»; solo hay que decirle qué PCM abrir. Los de
# fábrica (altavoz y micro sin datos) tienen otros números en el 4.14.
US='s/^$//'
if [ -d $DT/mius-tx-dai-link ]; then
  US='s#<pcm_ids>#<pcm_ids>\n        <usecase name="USECASE_AUDIO_ULTRASOUND_PROXIMITY_OUTPUT" type="out" id="9"/>\n        <usecase name="USECASE_AUDIO_ULTRASOUND_PROXIMITY_INPUT" type="in" id="10"/>#'
  MIUS=1
else
  MIUS=0
fi
# SIM 2: el módem le abre su propia sesión de voz. Sin este canal, la HAL busca el
# número de fábrica, no existe y la llamada queda muda en los dos lados.
SIM2='s/^$//' V2=0
if [ -d $DT/voicemmode2-dai-link ]; then
  V2=13
  SIM2='s#(USECASE_VOICEMMODE2_CALL" type="(in|out)" id=")[0-9-]+#\113#'
fi
echo "canales: rápida=$LL ull=$ULL voip=$VOIP captura2=$CAP conector=${JACK:-0} proximidad=$MIUS sim2=$V2"
# Referencia de eco de los micrófonos (videollamadas): altavoz y auricular salen
# los dos por PRI_MI2S_RX, que la ROM llama I2S_RX; los cascos, por el suyo.
adaptar() {
  sed -E -f $W/mezcla.sed "$1" |
  awk '
    /<path name="echo-reference/ { ec = !/headphones|headset|display|usb|bt-/ }
    ec && /AUDIO_REF_EC_UL/ { sub(/value="[^"]*"/, "value=\"I2S_RX\"") }
    /<\/path>/ { ec = 0 }
    { print }' |
  sed -E -e 's/(WSA_CDC_DMA_RX_0_|RX_CDC_DMA_RX_0_|PRI_MI2S_RX_)Voice Mixer VoiceMMode([12])/PRI_MI2S_RX Voice Mixer VoiceMMode\2/g' \
      -e 's/VoiceMMode([12])_Tx Mixer [A-Z0-9_]+_MMode[12]/VoiceMMode\1 Capture Mixer TX_CODEC_DMA_TX_3/g' \
      -e 's/MultiMedia[0-9]+ Mixer TX_CDC_DMA_TX_3/MultiMedia2 Mixer TX_CODEC_DMA_TX_3/g' \
      -e 's/"aw_dev_0_prof"/"Speaker Profile Set"/g; s/"aw_dev_1_prof"/"Bottom Profile Set"/g' \
      -e 's#<path name="speaker">#<path name="speaker">\n        <ctl name="Speaker Profile Set" value="Music" />#' |
  awk -v w=$W -v re="<path name=\"($RUTAS)\">" '
    match($0, re) {
      n = substr($0, RSTART + 12, RLENGTH - 14); f = w "/ruta-" n
      while ((getline l < f) > 0) if (l !~ /<\/path>/) print l
      close(f); salta = 1; next
    }
    salta { if (/<\/path>/) salta = 0; if (!salta || /"ADC1 Volume"/) print; next }
    { print }' > "$2"
}
adaptar /vendor/etc/mixer_paths_idp.xml $W/mixer_paths_idp.xml
adaptar /vendor/etc/mixer_paths_overlay_static.xml $W/mixer_paths_overlay_static.xml
P=/vendor/etc/audio_platform_info_intcodec.xml
# (sed de toybox: las alternativas solo con -E)
sed -E -e 's#(USECASE_AUDIO_PLAYBACK_LOW_LATENCY" type="out" id=")[0-9-]+#\1'$LL'#' \
    -e 's#(USECASE_AUDIO_PLAYBACK_ULL" type="out" id=")[0-9-]+#\1'$ULL'#' \
    -e 's#(USECASE_AUDIO_PLAYBACK_VOIP" type="out" id=")[0-9-]+#\1'$VOIP'#' \
    -e 's#(USECASE_VOICEMMODE1_CALL" type="(in|out)" id=")[0-9-]+#\14#' \
    -e 's#(USECASE_AUDIO_RECORD_(LOW_LATENCY|VOIP)" type="in" id=")[0-9-]+#\1'$CAP'#' \
    -e 's#<pcm_ids>#<pcm_ids>\n        <usecase name="USECASE_AUDIO_RECORD" type="in" id="2"/>#' \
    -e "$US" -e "$SIM2" \
    $P > $W/audio_platform_info_intcodec.xml
# Política de audio: fuera lo que este kernel no tiene y que, si se elige, deja
# la app en silencio:
# - compress/direct (no hay /dev/snd/comprC0D*): MP3/AAC de más de 40 s por
#   MediaPlayer y el sonido multicanal (5.1) de los vídeos se abrían por ahí;
#   sin esas salidas, Android decodifica en la CPU y mezcla como siempre;
# - MMAP (el vendor ya lo tiene en «nunca», aaudio.mmap_policy=1);
# - auriculares y DAC USB: la ROM los lleva por el ADSP (usb_offload, puerto
#   USB_RX y QMI con snd-usb-audio), que el 6.18 no tiene. Pasan a la HAL USB
#   de AOSP (audio.usb.default.so, que ya trae el vendor) sobre snd-usb-audio.
[ "$(getprop audio.offload.disable)" = 1 ] || setprop audio.offload.disable 1
setprop vendor.audio.feature.usb_offload.enable false
cat > $W/usb.xml <<'FIN'
        <module name="usb" halVersion="2.0">
            <mixPorts>
                <mixPort name="usb_accessory output" role="source">
                    <profile name="" format="AUDIO_FORMAT_PCM_16_BIT"
                             samplingRates="44100" channelMasks="AUDIO_CHANNEL_OUT_STEREO"/>
                </mixPort>
                <mixPort name="usb_device output" role="source"/>
                <mixPort name="usb_device input" role="sink"/>
            </mixPorts>
            <devicePorts>
                <devicePort tagName="USB Host Out" type="AUDIO_DEVICE_OUT_USB_ACCESSORY" role="sink">
                    <profile name="" format="AUDIO_FORMAT_PCM_16_BIT"
                             samplingRates="44100" channelMasks="AUDIO_CHANNEL_OUT_STEREO"/>
                </devicePort>
                <devicePort tagName="USB Device Out" type="AUDIO_DEVICE_OUT_USB_DEVICE" role="sink"/>
                <devicePort tagName="USB Headset Out" type="AUDIO_DEVICE_OUT_USB_HEADSET" role="sink"/>
                <devicePort tagName="USB Device In" type="AUDIO_DEVICE_IN_USB_DEVICE" role="source"/>
                <devicePort tagName="USB Headset In" type="AUDIO_DEVICE_IN_USB_HEADSET" role="source"/>
            </devicePorts>
            <routes>
                <route type="mix" sink="USB Host Out" sources="usb_accessory output"/>
                <route type="mix" sink="USB Device Out" sources="usb_device output"/>
                <route type="mix" sink="USB Headset Out" sources="usb_device output"/>
                <route type="mix" sink="usb_device input" sources="USB Device In,USB Headset In"/>
            </routes>
        </module>
FIN
FUERA='direct_pcm|compressed_offload|compress_passthrough|dsd_compress_passthrough|mmap_no_irq_out|mmap_no_irq_in'
FUERA="$FUERA|hifi_playback|hifi_input|usb_surround_sound|USB Device Out|USB Headset Out|USB Device In|USB Headset In"
# Vendor de MIUI/HyperOS: la política activa es /vendor/etc/audio/… y no trae la
# variante «a2dp_offload_disabled». Sin offload, las salidas A2DP del módulo
# primary quedarían mudas: se quitan y se pone el módulo por software, con los
# puertos que ya trae el vendor (bluetooth_qti_audio_policy_configuration.xml).
# El nombre depende de la pila Bluetooth de la ROM: la de Qualcomm habla con
# «bluetooth_qti»; la de AOSP (la de los ports), con «bluetooth».
BT=
BTQ=/vendor/etc/bluetooth_qti_audio_policy_configuration.xml
if [ ! -f /vendor/etc/audio_policy_configuration_a2dp_offload_disabled.xml ] &&
   [ ! -f /vendor/etc/audio/audio_policy_configuration_a2dp_offload_disabled.xml ] &&
   [ -f $BTQ ]; then
  m=bluetooth
  for l in /system/lib64 /system_ext/lib64 /system/system_ext/lib64; do
    [ -e $l/libbluetooth_qti.so ] && m=bluetooth_qti
  done
  sed -n '/<module /,/<\/module>/p' $BTQ | sed "s/<module name=\"[^\"]*\"/<module name=\"$m\"/" > $W/bt.xml
  if grep -q '</module>' $W/bt.xml; then
    BT=$W/bt.xml; FUERA="$FUERA|BT A2DP Out|BT A2DP Headphones|BT A2DP Speaker"
    echo "vendor sin variante A2DP: música Bluetooth por el módulo $m"
  fi
elif [ ! -f /vendor/etc/audio_policy_configuration_a2dp_offload_disabled.xml ] &&
     [ ! -f /vendor/etc/audio/audio_policy_configuration_a2dp_offload_disabled.xml ]; then
  # Some vendor ROMs ship neither the offload-disabled policy nor a
  # bluetooth audio_policy module.  The primary HAL has A2DP offload
  # disabled (persist.bluetooth.a2dp_offload.disabled=true) and the
  # 6.18 kernel has no SLIM_7/A2DP-offload route, so the A2DP device
  # must go through the AOSP BluetoothAudio HAL module ("bluetooth").
  cat > $W/bt.xml <<'FIN'
    <module name="bluetooth" halVersion="2.0">
        <mixPorts>
            <mixPort name="a2dp output" role="source">
                <profile name="" format="AUDIO_FORMAT_PCM_16_BIT"
                         samplingRates="44100 48000" channelMasks="AUDIO_CHANNEL_OUT_STEREO"/>
            </mixPort>
            <mixPort name="a2dp input" role="sink">
                <profile name="" format="AUDIO_FORMAT_PCM_16_BIT"
                         samplingRates="44100 48000" channelMasks="AUDIO_CHANNEL_IN_STEREO"/>
            </mixPort>
        </mixPorts>
        <devicePorts>
            <devicePort tagName="BT A2DP Out" type="AUDIO_DEVICE_OUT_BLUETOOTH_A2DP" role="sink">
                <profile name="" format="AUDIO_FORMAT_PCM_16_BIT"
                         samplingRates="44100 48000" channelMasks="AUDIO_CHANNEL_OUT_STEREO"/>
            </devicePort>
            <devicePort tagName="BT A2DP Headphones" type="AUDIO_DEVICE_OUT_BLUETOOTH_A2DP_HEADPHONES" role="sink">
                <profile name="" format="AUDIO_FORMAT_PCM_16_BIT"
                         samplingRates="44100 48000" channelMasks="AUDIO_CHANNEL_OUT_STEREO"/>
            </devicePort>
            <devicePort tagName="BT A2DP Speaker" type="AUDIO_DEVICE_OUT_BLUETOOTH_A2DP_SPEAKER" role="sink">
                <profile name="" format="AUDIO_FORMAT_PCM_16_BIT"
                         samplingRates="44100 48000" channelMasks="AUDIO_CHANNEL_OUT_STEREO"/>
            </devicePort>
            <devicePort tagName="BT A2DP In" type="AUDIO_DEVICE_IN_BLUETOOTH_A2DP" role="source">
                <profile name="" format="AUDIO_FORMAT_PCM_16_BIT"
                         samplingRates="44100 48000" channelMasks="AUDIO_CHANNEL_IN_STEREO"/>
            </devicePort>
        </devicePorts>
        <routes>
            <route type="mix" sink="BT A2DP Out" sources="a2dp output"/>
            <route type="mix" sink="BT A2DP Headphones" sources="a2dp output"/>
            <route type="mix" sink="BT A2DP Speaker" sources="a2dp output"/>
            <route type="mix" sink="a2dp input" sources="BT A2DP In"/>
        </routes>
    </module>
FIN
  BT=$W/bt.xml; FUERA="$FUERA|BT A2DP Out|BT A2DP Headphones|BT A2DP Speaker"
  echo "vendor sin política A2DP: módulo bluetooth por software"
fi
POL=
politica() {
  awk -v usb=$W/usb.xml -v bt="$BT" -v fuera="$FUERA" '
    function atributo(s, k) {
      if (!match(s, k "=\"[^\"]*\"")) return ""
      return substr(s, RSTART + length(k) + 2, RLENGTH - length(k) - 3)
    }
    function emite(    n, a, i, l, o) {
      if (tipo == "route") {
        if (atributo(t, "sink") in Q) return
        l = atributo(t, "sources"); n = split(l, a, ","); o = ""
        for (i = 1; i <= n; i++) if (!(a[i] in Q)) o = o (o == "" ? "" : ",") a[i]
        if (o == "") return
        match(t, /sources="[^"]*"/)
        t = substr(t, 1, RSTART + 8) o substr(t, RSTART + RLENGTH - 1)
      } else if (atributo(t, tipo == "mixPort" ? "name" : "tagName") in Q) return
      print t
    }
    BEGIN { n = split(fuera, f, "|"); for (i = 1; i <= n; i++) Q[f[i]] = 1 }
    /<module name="usb"/ { while ((getline l < usb) > 0) print l; salta = 1 }
    salta { if (/<\/module>/) salta = 0; next }
    bt != "" && /<xi:include .*bluetooth.*audio_policy_configuration/ { next }
    bt != "" && /<\/modules>/ { while ((getline l < bt) > 0) print l }
    !b && /<(mixPort|devicePort|route) / {
      b = 1; t = ""; ab = 0
      tipo = /<mixPort / ? "mixPort" : (/<devicePort / ? "devicePort" : "route")
    }
    b {
      t = t (t == "" ? "" : "\n") $0
      if (!ab && match(t, />/)) { ab = 1; fin = substr(t, RSTART - 1, 1) == "/" }
      if (ab && (fin || index($0, "</" tipo ">"))) { emite(); b = 0 }
      next
    }
    { print }' "/vendor/etc/$1" > $W/$1
  # Solo se monta si salió entero y con lo que tiene que llevar.
  if grep -q 'usb_device output' $W/$1 && grep -q 'name="deep_buffer"' $W/$1 &&
     tail -5 $W/$1 | grep -q '</audioPolicyConfiguration>'; then
    POL="$POL $1"
  else
    echo "política $1: no se pudo adaptar, se deja la original"
  fi
}
mkdir -p $W/audio
for p in audio_policy_configuration.xml audio_policy_configuration_a2dp_offload_disabled.xml \
         audio/audio_policy_configuration.xml audio/audio_policy_configuration_a2dp_offload_disabled.xml; do
  [ -f /vendor/etc/$p ] && politica $p
done
for f in mixer_paths_idp.xml mixer_paths_overlay_static.xml audio_platform_info_intcodec.xml $POL; do
  chmod 644 $W/$f; chcon u:object_r:vendor_configs_file:s0 $W/$f
  mount -o bind $W/$f /vendor/etc/$f && echo "montado $f"
done

# Tarjeta de sonido cuanto antes (ver service.sh «temprano»): en segundo plano
# para no retener el arranque.
setsid sh ${0%/*}/service.sh temprano </dev/null >/dev/null 2>&1 &
[ -e $W/acdb ] && setsid sh ${0%/*}/service.sh vigila_acdb </dev/null >/dev/null 2>&1 &
