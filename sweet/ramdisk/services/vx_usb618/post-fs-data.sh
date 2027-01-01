#!/system/bin/sh
# sweet2: the vendor property asks the gadget HAL for gsi.rndis, but mainline
# 6.18 has the standard rndis function (rndis.rndis), not Qualcomm GSI.
# Override it before the USB HALs start so RNDIS tethering/Tethering works.
setprop vendor.usb.rndis.func.name rndis
