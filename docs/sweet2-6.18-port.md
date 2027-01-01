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
