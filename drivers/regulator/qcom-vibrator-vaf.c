// SPDX-License-Identifier: GPL-2.0-only
/*
 * PM6150 vibrator-LDO repurposed as the camera VAF (autofocus) rail on
 * Xiaomi sweet2.  The same LDO block is used by the 4.14 BSP
 * (leds-qpnp-vibrator-ldo.c) but the mainline PMIC vibrator driver does
 * not expose it as a regulator.
 */

#include <linux/delay.h>
#include <linux/err.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/regmap.h>
#include <linux/regulator/driver.h>
#include <linux/regulator/of_regulator.h>

#define VIB_LDO_REG_VSET_LB	0x40
#define VIB_LDO_REG_EN_CTL	0x46
#define VIB_LDO_EN		BIT(7)
#define VIB_LDO_VOLT_UV		2800000
#define VIB_LDO_STEP_UV		8000

struct vaf_reg {
	struct regmap *regmap;
	u32 base;
};

static int vaf_set_voltage(struct vaf_reg *vaf)
{
	u32 vlevel = DIV_ROUND_UP(VIB_LDO_VOLT_UV, VIB_LDO_STEP_UV) *
		      VIB_LDO_STEP_UV / 1000;
	u8 reg[2] = { vlevel & 0xff, (vlevel >> 8) & 0xff };

	return regmap_bulk_write(vaf->regmap, vaf->base + VIB_LDO_REG_VSET_LB,
				 reg, sizeof(reg));
}

static int vaf_regulator_enable(struct regulator_dev *rdev)
{
	struct vaf_reg *vaf = rdev_get_drvdata(rdev);
	int ret;

	ret = vaf_set_voltage(vaf);
	if (ret)
		return ret;

	ret = regmap_update_bits(vaf->regmap, vaf->base + VIB_LDO_REG_EN_CTL,
				 VIB_LDO_EN, VIB_LDO_EN);
	if (!ret)
		usleep_range(1000, 2000);

	return ret;
}

static int vaf_regulator_disable(struct regulator_dev *rdev)
{
	struct vaf_reg *vaf = rdev_get_drvdata(rdev);

	return regmap_update_bits(vaf->regmap, vaf->base + VIB_LDO_REG_EN_CTL,
				  VIB_LDO_EN, 0);
}

static int vaf_regulator_is_enabled(struct regulator_dev *rdev)
{
	struct vaf_reg *vaf = rdev_get_drvdata(rdev);
	unsigned int val;
	int ret;

	ret = regmap_read(vaf->regmap, vaf->base + VIB_LDO_REG_EN_CTL, &val);
	if (ret)
		return ret;

	return !!(val & VIB_LDO_EN);
}

static const struct regulator_ops vaf_ops = {
	.enable = vaf_regulator_enable,
	.disable = vaf_regulator_disable,
	.is_enabled = vaf_regulator_is_enabled,
};

static const struct regulator_desc vaf_desc = {
	.name = "cam_vaf",
	.type = REGULATOR_VOLTAGE,
	.owner = THIS_MODULE,
	.n_voltages = 1,
	.fixed_uV = VIB_LDO_VOLT_UV,
	.ops = &vaf_ops,
};

static int vaf_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct regulator_config config = {};
	struct regulator_init_data *init_data;
	struct regulator_dev *rdev;
	struct vaf_reg *vaf;
	u32 base;
	int ret;

	ret = of_property_read_u32(dev->of_node, "reg", &base);
	if (ret)
		return dev_err_probe(dev, ret, "missing reg base\n");

	vaf = devm_kzalloc(dev, sizeof(*vaf), GFP_KERNEL);
	if (!vaf)
		return -ENOMEM;

	vaf->regmap = dev_get_regmap(dev->parent, NULL);
	if (!vaf->regmap)
		return dev_err_probe(dev, -ENODEV, "parent regmap unavailable\n");

	vaf->base = base;

	init_data = of_get_regulator_init_data(dev, dev->of_node, &vaf_desc);
	if (!init_data)
		return -ENOMEM;

	config.dev = dev;
	config.init_data = init_data;
	config.of_node = dev->of_node;
	config.regmap = vaf->regmap;
	config.driver_data = vaf;

	rdev = devm_regulator_register(dev, &vaf_desc, &config);
	if (IS_ERR(rdev))
		return dev_err_probe(dev, PTR_ERR(rdev),
				     "failed to register cam_vaf\n");

	dev_info(dev, "registered cam_vaf 2.8V LDO at 0x%x\n", base);
	return 0;
}

static const struct of_device_id vaf_of_match[] = {
	{ .compatible = "qcom,qpnp-vibrator-ldo" },
	{ }
};
MODULE_DEVICE_TABLE(of, vaf_of_match);

static struct platform_driver vaf_driver = {
	.driver = {
		.name = "qcom-vibrator-vaf-regulator",
		.of_match_table = vaf_of_match,
	},
	.probe = vaf_probe,
};
module_platform_driver(vaf_driver);

MODULE_DESCRIPTION("PM6150 vibrator-LDO camera VAF regulator");
MODULE_LICENSE("GPL");
