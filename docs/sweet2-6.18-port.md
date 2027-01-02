# sweet2 (Redmi Note 12 Pro 4G) 6.18 port

Board reference: `~/CustomROM/shinkai/kernel/xiaomi/sm6150` (4.14 sweet2 tree).
Target: this tree, branch `sweet2-6.18`.

## Safety

sweet2 is not sweet (Redmi Note 10 Pro). Never flash sweet firmware/ROM/DTBO
onto sweet2 and never copy sweet PMIC/charger/thermal values. Keep boot/dtbo
backups. Boot first without a charger and with the charge pump disabled.

## Verified on sweet2 (Shinkai 1108)

- `ro.product.device=sweet2`, model `SWEET`.
- `qcom,board-id = 0x2e 0x00` (46), `qcom,msm-id = 0x16d 0x00` (365).
- Panel `dsi_k6_38_0e_0b_fhd_dsc_video_display`.
- Touch Goodix GT9896 (`goodix_gt9896_cfg_k6a.bin`), FPC1020 fingerprint.
- Haptic AW8622X variant `AW86224_5` at I2C bus 2 address `0x5a`; 4.14 loads
  `aw8622x_haptic.bin`.
- Charging BQ2597x master + slave; `ln8000` probes fail. PM6150 SMB5 works.
- Wi-Fi BDF candidates: `bd_k6gl.bin`, `bd_k6agl.bin`, `bd_k6ain.bin`,
  `bd_k6in.bin`, `bd_f4*`, `bd_f10*`. 6.18 uses `bd_k6agl.bin` as the first
  candidate for `sweet_k6a` global; verify on device.
- Camera sensor modules: S5KHM2 wide, GC02M1 macro, OV02B1B, OV16A1Q front,
  S5K4H7 ultra.

## Changes in this branch

- Ported the 4.14 `aw862xx_haptic` driver as `drivers/input/misc/aw862xx_vx`
  (`CONFIG_VORTEX_AW862XX=y`); detects AW8622X/AW8624.
- Replaced the sweet AW8624 haptic DTS node with the sweet2 AW8622X node
  (kept the node name/path `aw8624_haptic@5a` for the ramdisk service).
- Updated `vx_vibra618` to provide `aw8622x_haptic.bin`, `aw8622x_rtp.bin` and
  `aw8622x_osc_rtp_24K_5s.bin`.
- Disabled `CONFIG_VORTEX_LN8000` and removed the sweet `vx-ln8000` DTS node.
  BQ2597x charge-pump support is still TODO; first boot must be without a
  charger.
- Installer/build no longer packages or writes sweet's DTBO. Because the ROM's
  sweet2 DTBO overlays 4.14 labels that the 6.18 DTB no longer has (and ABL falls
  back to fastboot when `fdt_overlay_apply` fails), the build now creates a
  **neutral sweet2 DTBO** (`sweet/dtbo/sweet2-dtbo.dts`, marker
  `sweet2-neutral1`): only `qcom,msm-id`/`qcom,board-id`, model/compatible and a
  harmless `&soc` property. It contains no charger/thermal/regulator/PMIC
  values. The installer backs up boot and DTBO, verifies the neutral marker and
  rejects forbidden symbols, writes boot and then DTBO, and restores both on a
  write failure.
- The boot image header was verified: sweet2 uses a separate `dtb` section
  (`dtb_size` at offset 1648), not an appended kernel DTB. The 6.18 boot carries
  its own `dtb`; no `kernel_dtb` replacement is required.
- Changed the Wi-Fi BDF fallback to `bd_k6agl.bin`.
- Enlarged the RMTFS reserved memory from 2 MiB to 4 MiB. On 6.18
  `rmt_storage` asks for 3 MiB (`modem_fs1`), gets an error because only
  2 MiB is available, and the modem then dies with `fatal error without
  message` (three crashes at boot). The 4 MiB region still fits between
  `0xfde01000` and the `adsp-rpc-remote-heap` at `0xff400000`. This also
  matters for boot: the failing modem keeps a QRTR glink transmission
  blocked, and `qrtr_bcast_enqueue` holds the global `qrtr_node_lock`, so
  the sensor HAL hangs in `qrtr_bcast_enqueue` and eventually triggers a
  system_server watchdog.
- **Audio / smart PA:** sweet2 uses two FourSemi **FS1815** amplifiers on
  I2C4 (`0x34` speaker, `0x35` bottom), not the AW88263S of sweet. With
  the sweet DTS the `aw88261` driver read chip ID `0` and never registered
  a component, so `snd-sm8250` could not bind a sound card; without
  `/proc/asound/cards` the audio HAL blocked in
  `audio_extn_utils_open_snd_mixer` and AudioService waited on it.
  Temporarily the speaker DAI link has no codec node and
  `sound/soc/qcom/common.c` gives it the ASoC dummy codec as a backend
  (`no_pcm=1`), and both amp nodes are disabled; this lets the card bind
  and Android boot. Porting the 4.14 `techpack/audio/asoc/codecs/fs1815`
  `fsm`/`fs16xx` driver is still required for speaker sound.
- **Touch (Goodix GT9896):** the sweet DTS used PM6150L **L11** (3.3 V)
  as `avdd-supply`, but sweet2 uses PM6150L **L7** (3.0 V,
  `pm6150l_l7` in 4.14), and the 4.14 node requests a **falling-edge**
  interrupt. With L11 the chip powered from the wrong rail and never
  answered on I2C (`goodix-gtx8 7-005d: no contesta ... failed power
  on`, probe `-22`), so touch was dead. The DTS now points AVDD to L7
  and uses `IRQ_TYPE_EDGE_FALLING`; the reset/IRQ pinctrl states also
  declare `function = "gpio"` explicitly.
- **Touch coordinate range:** with the probe fixed the input device
  registered, but `/proc/bus/input/devices` showed raw coordinates
  outside the declared range (`ABS_X value 5611, max 1079`; `ABS_Y
  value 16540, max 2399`). The 4.14 node declares `panel-max-x = 8639`,
  `panel-max-y = 19199` and lets Android scale raw ABS coordinates to
  the 1080x2400 display. The 6.18 DTS had `touchscreen-size-x/y =
  1080/2400`, so `touchscreen_parse_properties()` exposed the wrong
  range and the events were discarded/clamped. Set them to 8640x19200.

- **Camera (front):** the 6.18 port had copied the sweet camera wiring
  for the front sensor: it sat on CCI0/master1 (the same bus and address
  as the macro sensor) and had no `cam_vdig` rail. sweet2 4.14 puts the
  front sensor and its EEPROM on CCI1/master0 and powers DVDD from a
  fixed 1.2 V regulator on TLMM GPIO3 (S5A input). Both are restored in
  the DTS. TLMM `gpio-reserved-ranges` has to leave GPIO3 available
  (reserve 0..2, not 0..3); otherwise `reg-fixed-voltage` fails to get
  the GPIO with `-EINVAL`.
- **Camera (power rails / color cameras):** the 6.18 camera power tree
  was also sweet wiring rather than sweet2: the shared camera VDDIO was
  on PM6150L GPIO4 instead of GPIO8, macro had no separate VDDIO on
  GPIO11, wide had no VDDA on TLMM GPIO30, and ultra was missing
  VDIG/VDDA. Boot logs showed four camera EEPROM reads timing out on
  CCI (`cam_cci_core_cfg ... slav 0xa2/0xa4/0xa0 ... err -110`), leaving
  only the depth sensor exposed to the camera HAL. The DTS now matches
  the 4.14 sweet2 rails: shared VDDIO on PM6150L GPIO8, macro VDDIO on
  GPIO11, wide VDDA on TLMM GPIO30, front/ultra VDIG on TLMM GPIO3 and
  VDDA on the shared other-rail; the duplicate depth VDDIO regulator is
  disabled. The wide S5KHM2 additionally needs PM6150 LDO6 around 1.05 V;
  that rail only accepts 8 mV steps, so keep a small min/max window
  (1048000..1096000 uV). An exact 1050000 uV constraint fails with
  `cam_vdig set voltage failed` and leaves the wide sensor out of the
  camera list. The wide sensor's S5KHM2 calibration EEPROM is read as an
  8542-byte block; the camera driver capped single CCI transfers at
  8192 bytes, so `cam_eeprom_read_memory()` returned `-14`, and CamX then
  crashed in `HwEnvironment::InitCaps()`. Raise `I2C_REG_DATA_MAX` and
  `CCI_I2C_MAX_READ` to 16 KiB.
- **Camera actuator / tap-to-focus:** the Android 17 CamX sends an
  actuator power-up sequence with `power_seq_type = 16`, outside the
  kernel's `msm_camera_power_seq_type` enum (max 16 when
  `CONFIG_LDO_WL2866D` is enabled), so `msm_camera_fill_vreg_params()`
  returned `-EINVAL` and the actuator never powered up. Tap-to-focus
  failed, and the failed actuator open also made CamX reject the ISP
  config for video and 108MP modes. `cam_actuator_power_up()` now falls
  back to the built-in single `SENSOR_VAF` power sequence when the
  user-supplied sequence is invalid.
- **Audio (FS1815):** the FS1815 smart PA driver from the 4.14 techpack
  was ported as `sound/soc/codecs/fs1815/` (`CONFIG_SND_SOC_FS1815=y`).
  It is an I2C smart-PA driver, not a normal ASoC codec: the primary MI2S
  link keeps the dummy codec, and `sm8250_snd_startup()` now calls
  `fsm_speaker_onn()` / `fsm_speaker_off()` for `PRIMARY_MI2S_RX`. The
  `i2c4` nodes at `0x34`/`0x35` are enabled again and use `fsm,rst-gpio`
  (TLMM 64/72). The driver uses the vendor firmware `fs1815.fsm`.
  The 6.18 port needed the newer I2C `probe`/`remove` signatures,
  `request_firmware_nowait(..., true, ...)` and the component control API.
  The flat boot DTS (`sm7150-xiaomi-sweet-android.dts`) has its own amp
  nodes; those are the ones that must be enabled, and the I2C bus is kept
  at 100 kHz like 4.14.
- **Camera VAF / autofocus power:** sweet2 repurposes the PM6150 vibrator
  LDO as the 2.8 V VAF rail (`pm6150_vib` in 4.14). The mainline
  `pm8xxx-vibrator` driver does not expose it as a regulator, so
  `cam_vaf-supply` was pointing at the wrong PM6150 LDO16 and the actuator
  (0x18) NACKed/timed out, blocking camera open. A small
  `qcom-vibrator-vaf` regulator driver now exposes the vibrator LDO
  (VSET_LB 0x40, EN_CTL 0x46) as `cam_vaf`; the DTS vibrator node uses
  `qcom,qpnp-vibrator-ldo` and both actuator nodes point to it.
  The LDO voltage register (VSET_LB at 0x40) expects mV/1000, i.e.
  `roundup(2800000, 8000) / 1000 = 2800` (`0x0af0`), not 350; writing 0
  left the rail at 0 V even though `cam_vaf` reported enabled.
- **Firmware loader:** this boot image has no `firmware_class.path` on the
  kernel command line, so `fs1815.fsm` failed with -ENOENT and the speaker
  amp never initialised. `/vendor/firmware` is now appended to the
  built-in firmware search path in `drivers/base/firmware_loader/main.c`.
  The speaker BE link is a DPCM link with `no_pcm`, so its
  `snd_soc_ops.startup` is not called; `fsm_speaker_onn()` is now also
  called from `sm8250_be_hw_params_fixup()` for `PRIMARY_MI2S_RX` (and
  off from `hw_free`).  sweet2's FS1815 expects 48 kHz/16-bit I2S
  (BCLK 1.536 MHz), so the machine driver overrides sweet's 96 kHz/24-bit
  setting when `of_machine_is_compatible("xiaomi,sweet2")`.
  The BE `hw_params_fixup` alone was still not enough (the DPCM backend has
  no PCM substream in this setup); `fsm_speaker_onn/off()` is now also
  hooked at the AFE DAI level (`q6afe_dai_prepare` on start and its stop
  callback when `dai->id == PRIMARY_MI2S_RX`) and at the WCD937x AUX/EAR PA
  DAPM events, matching the 4.14 `wcd937x.c` hooks.
  The same missing BE `.startup` also left the Q6AFE I2S port unconfigured:
  `fmt` was 0 (external WS/slave, no BCLK) because `q6i2s_set_fmt()` and
  `q6afe_mi2s_set_sysclk()` only ran from the machine `.startup`. For
  `PRIMARY_MI2S_RX`, `q6afe_dai_prepare()` now forces
  `SND_SOC_DAIFMT_BP_FP` and programs the LPASS bit clock from the port's
  sample rate/width. Without this the FS1815 was powered but received no
  valid I2S data (random crackle/pops instead of music).
  **Correction:** the sweet2 ROM's `audio_platform_info_intcodec.xml`
  routes speaker playback through `RX_CDC_DMA_RX_0` (WCD937x EAR/AUX
  analog outputs), not through `Primary Spkr Playback`; the MI2S clock
  fix is therefore not the speaker path.  The real missing piece was the
  FSM ASoC control set: 4.14's machine driver called
  `fsm_add_codec_controls()` on the WCD937x codec, exposing `EXT PA`
  (plus `FSM_Scene`/`FSM_Init`).  The ROM speaker mixer path ends with
  `EXT PA=enable` and resets it to `disable`, so without this control the
  HAL could never turn the FS1815 on/off at the correct route transition
  and only the watchdog/DAPM hooks toggled it (pops).  The controls are
  now added from `wcd937x_soc_codec_probe()`, and the AUX/EAR DAPM hooks
  were removed so the HAL owns `EXT PA`.  Also added the 4.14
  `RX_EAR Mode` (`OFF`/`ON`) alias in `lpass-rx-macro.c` (mainline
  renamed it `RX_EAR Mode Switch`), and restored the missing
  `IN3_AUX/AUX_OUT` route in the sound card DTS.  Do **not** copy
  4.14's `* /VA_MCLK` routes: mainline 6.18 has no `VA_MCLK` widget,
  so `snd_soc_dapm_add_routes()` fails the whole card probe with
  "Failed to add route VA_MCLK(*) -> ..." and the ALSA card never
  registers (no sound cards at all).
  After the card was fixed, wired headphones played only after changing
  the WCD937x headphone mode from the ROM's default `CLS_H_LOHIFI`
  (class-H) to `CLS_AB`; on 6.18 the class-H path stayed silent with
  every DAPM widget powered.  Speaker playback uses the ROM's
  `mixer_paths_overlay_static.xml` `speaker` route selected when no
  wired device is present.  The working 6.18 speaker route is the full
  stock path plus the SoundWire port switches that 4.14 opened
  implicitly:

  - `RX_MACRO RX0/RX1 MUX = AIF1_PB`
  - `RX INT0_1 MIX1 INP0 = RX0` + `RX INT0 DEM MUX = CLSH_DSM_OUT`
    (RX0 → EAR), `EAR_RDAC=1`, `RDAC3_MUX=RX1`, `RX_EAR Mode=ON`
  - `RX INT2_1 MIX1 INP0 = RX1` (RX1 → AUX), `AUX_RDAC=1`
  - `RX_RX0/RX_RX1/RX_RX2 Digital Volume=84`
  - `RX HPH Mode = CLS_AB`
  - **`HPHL Switch=1`** (opens the WCD937x HPH SoundWire port so WCD
    RX1/`RDAC3`/EAR receive samples) and **`LO Switch=1`** (opens the
    LO port so WCD RX3/`RDAC4`/AUX receive samples)
  - `EXT PA = enable` (FS1815 on; the WCD937x `AUX PGA`/`EAR PGA` DAPM
    hooks also call `fsm_speaker_onn/off()` and must stay in
    `wcd937x.c`)

  Do not use the shorter xun-style route (only `RX INT2` from `RX0`,
  `AUX_RDAC`, `LO Switch`): on sweet2 it leaves the speaker silent even
  though all DAPM widgets are `On`; the stock EAR+AUX path with both
  `HPHL Switch` and `LO Switch` is what actually produces sound.
  `HPHR Switch` is not required for the speaker path.  Without these
  switches the speaker DAPM path looks powered but stays silent and
  only the FS1815 power on/off pops are heard.  The final blocker for
  speaker playback was **AFE calibration for the speaker ACDB id
  10011**: with `q6cal.afe=1` the ADSP receives the speaker AFE
  topology/`AFE_COMMON_RX`/`AFE_HW_DELAY` and outputs silence even with
  every DAPM widget on; `q6cal.afe=0` makes the speaker play while ADM
  topology/calibration (`q6cal.rx=1`) still applies.  `q6afe_port_send_cal()`
  now returns early for `acdb_id == 10011`, so only the sweet2 speaker
  skips AFE calibration and headphones/voice/mics keep theirs.
  The vendor HAL also
  reads a **`Backend DAI Name Table`**
  mixer control (`init_be_dai_name_table` in `msm8974/platform.c`);
  without it `platform_get_snd_device_backend_index()` returns `-EFAULT`
  and `send_app_type_cfg_for_device()` logs `Couldn't get the backend
  index for snd device speaker ret=-14`, so the ADSP never receives the
  speaker backend id in `Audio Stream N App Type Cfg`.  `sm8250.c` now
  exposes the 4.14-format table (`"RX_CDC_DMA_RX_0"` → 170,
  `"TX_CDC_DMA_TX_3"` → 177, ...) after registering the card.  Even with
  the table, the AUX output stayed muted: the 6.18 WCD937x driver lacked
  the AUX DAC enable bit that newer upstream sets —
  `wcd937x_codec_aux_dac_event()` must set `WCD937X_AUX_AUXPA` BIT(4),
  and `wcd937x_codec_enable_aux_pa()` must set `WCD937X_ANA_RX_SUPPLIES`
  BIT(6)/BIT(7) (cleared on PMD).  Register 0x3128 read `0x80` (AUX PGA
  on, bit4 off); without bit4 the AUX RDAC/PGA are powered but the AUX
  DAC is muted, producing only the FS1815 on/off pops.  The MBHC
  impedance ramp can fail and report the plug as LINEOUT;
  `wcd_mbhc_report_plug_removal()` now clears all wired jack bits,
  otherwise `SND_JACK_HEADSET` stays stuck after unplug and the HAL
  keeps routing to the unplugged headphones instead of the speaker.
  Bluetooth A2DP: the vendor ROM has no offload-disabled policy and no
  `bluetooth_qti_audio_policy_configuration.xml`; with offload disabled
  and no `SLIM_7` route in 6.18 the primary HAL returned "A2DP profile
  is not ready".  The ramdisk now removes `BT A2DP *` from the primary
  module and adds a plain AOSP `bluetooth` module with PCM `a2dp output`
  routes when the vendor policy lacks one.
- **USB Settings greyed out:** the vendor USB HAL is the legacy
  `android.hardware.usb@1.3-service.dual_role_usb`, which enumerates
  `/sys/class/dual_role_usb`, not mainline `/sys/class/typec`.  The
  Type-C class now mirrors each port as a `dual_role_usb` device with
  `supported_modes`, `mode`, `power_role`, `data_role` and
  `usb_data_enabled`; that makes Settings see the port instead of
  disabling the USB options.
- **USB tethering:** the vendor property `vendor.usb.rndis.func.name` is
  `gsi`, but mainline 6.18 has `rndis.rndis` and no GSI gadget function.
  The gadget HAL therefore rejected the `rndis,adb` composition. A
  post-fs-data service overrides the property to `rndis`; `CONFIG_USB_CONFIGFS_RNDIS`
  provides the standard function.
- **Panel color at 120 Hz:** `vx_color_modo=5` deliberately left the
  60 Hz color table active after boot, causing dark-crush at 120 Hz / low
  brightness. The default is changed to mode 1 (the 4.14 behaviour: switch
  the panel table with the refresh rate).
- **USB:** `CONFIG_USB_CONFIGFS_RNDIS` was missing from the gadget
  configuration, so the standard RNDIS tethering function could not be
  composed. Enable it alongside the existing NCM/ECM/MTP/PTP/UVC/ADB
  functions.

- **Root / KernelSU / SUSFS / NoMount:** the 4.14 tree's root stack was
  ported over: `drivers/kernelsu` (KernelSU v3.3.1 fork with dynamic
  multi-manager support), SUSFS v2.4.0 (`fs/susfs.c`, `include/linux/susfs*`),
  and NoMount v24 (`fs/nomount/`). Because the 4.14 KSU fork uses the
  syscall-table/LSM hooks, the extra KSU sucompat hooks that the upstream
  6.12 SUSFS patch adds to `fs/exec.c`, `fs/open.c`, `fs/read_write.c`,
  `fs/stat.c`, `kernel/reboot.c`, `kernel/sys.c`, `drivers/input/input.c`
  and the SELinux selinux_hide hooks were removed; SUSFS hooks remain.
  Enabled in `sweet_defconfig` with `CONFIG_KSU_TAMPER_SYSCALL_TABLE`,
  all `CONFIG_KSU_SUSFS_*` features, and `CONFIG_NOMOUNT`. This is a
  source-level port and has not been built yet.
  Manager discovery follows the 4.14 `rehaansekap` fixes
  (`0ea00c4`, `3d60f3c`, `a5a436c`): signature-first `crown_manager`,
  package path parsing, and a second `/data/app` pass with
  `scan_all_packages` so spoofed/obfuscated manager package names are
  crowned as well as the known non-spoofed names. The defconfig also
  carries `3ff1d0b` (shadow call stack off for Zygisk hooking) and
  `a426b2d` (mmap_min_addr 4096 and no `cgroup_disable=pressure`).
  SUSFS struct layout already has the `hlist_node` first (the 6.18
  upstream layout equivalent to `3aa6c50`); `3f17b76`'s open-redirect
  bit stays on `i_mapping->flags` because 6.18's `i_state` is a 32-bit
  `enum inode_state_flags_t` and bit 36 would be out of bounds.

## TODO

- Port BQ2597x master/slave charger support from the sweet2 4.14 tree, then
  enable and test charging under supervision.
- Rebase PMIC/regulator/thermal DTS nodes from sweet2 4.14. The battery node
  now uses sweet2's 4.45 V design voltage and 210 mA termination, but keeps the
  conservative 3 A SMB5 charge current until BQ2597x is ported; do not copy
  sweet2's 12 A / 4.48 V values into the SMB5 path. Keep the charger
  disconnected during first boot.
- Verify Wi-Fi with `bd_k6agl.bin`; fall back to other `bd_k6*` files if needed.
- Test all camera sensors, audio routes, modem/data, NFC/IR, fingerprint.
