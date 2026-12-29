// SPDX-License-Identifier: GPL-2.0-only
#include <linux/bits.h>
#include <linux/delay.h>
#include <linux/errno.h>
#include <linux/io.h>
#include <linux/ioport.h>
#include <linux/mfd/bcmbca-pmb.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/of_platform.h>
#include <linux/platform_device.h>
#include <linux/regmap.h>

#define PCIE0_BASE		0x80040000
#define PCIE0_SIZE		0x4070
#define PCIE_ID			0x0000
#define PCIE_LINK_CONTROL	0x00bc
#define PCIE_DL_STATUS		0x1048
#define PCIE_RESET_CONTROL	0x4064
#define PCIE_STATUS		0x4068
#define PCIE_REVISION		0x406c
#define PCIE_PERSTB		BIT(2)
#define PCIE_PHY_LINK_UP	BIT(13)

#define ZONE_POWER_DOWN		BIT(9)
#define ZONE_POWER_UP		BIT(10)
#define ZONE_POWER_OFF		BIT(25)
#define ZONE_POWER_ON		BIT(26)

static bool release_reset;
module_param(release_reset, bool, 0400);
MODULE_PARM_DESC(release_reset, "Experimentally release PCIe 0 reset");

static int pcie0_check_power(void)
{
	struct device_node *node;
	struct platform_device *pdev;
	struct regmap *map;
	unsigned int zone, sr, i;
	int ret;

	node = of_find_compatible_node(NULL, NULL, "brcm,bcm6846-pmb");
	if (!node)
		return -ENODEV;
	pdev = of_find_device_by_node(node);
	of_node_put(node);
	if (!pdev)
		return -ENODEV;
	map = dev_get_regmap(&pdev->dev, NULL);
	if (!map) {
		ret = -ENODEV;
		goto out_put;
	}

	for (i = 0; i < 2; i++) {
		ret = regmap_read(map, BCMBCA_PMB_REG(0, 18 + i, 32), &zone);
		if (ret)
			goto out_put;
		ret = regmap_read(map, BCMBCA_PMB_REG(0, 18 + i, 5), &sr);
		if (ret)
			goto out_put;
		pr_info("nokia-pcie0-link: pcie%u zone=0x%08x sr=0x%08x\n",
			i, zone, sr);
		if ((zone & (ZONE_POWER_DOWN | ZONE_POWER_UP)) || sr ||
		    (!i && (!(zone & ZONE_POWER_ON) || (zone & ZONE_POWER_OFF))) ||
		    (i && (!(zone & ZONE_POWER_OFF) || (zone & ZONE_POWER_ON)))) {
			ret = -EBUSY;
			goto out_put;
		}
	}
	ret = 0;
out_put:
	put_device(&pdev->dev);
	return ret;
}

static int pcie0_run(void __iomem *base, bool release)
{
	u32 id, rev, control, link, status;

	pr_info("nokia-pcie0-link: reading controller identity\n");
	id = readl(base + PCIE_ID);
	rev = readl(base + PCIE_REVISION);
	pr_info("nokia-pcie0-link: id=0x%08x rev=0x%08x\n", id, rev);
	if (id != 0x684614e4 || rev != 0x00000321) {
		pr_err("nokia-pcie0-link: unexpected controller identity\n");
		return -ENODEV;
	}

	control = readl(base + PCIE_RESET_CONTROL);
	link = readl(base + PCIE_DL_STATUS);
	status = readl(base + PCIE_STATUS);
	pr_info("nokia-pcie0-link: reset=0x%08x dl=0x%08x status=0x%08x\n",
		control, link, status);
	if (!release)
		return 0;
	if ((control & PCIE_PERSTB) || (link & PCIE_PHY_LINK_UP)) {
		pr_err("nokia-pcie0-link: reset or link is already active\n");
		return -EBUSY;
	}

	pr_warn("nokia-pcie0-link: releasing reset without vendor PHY setup\n");
	writel(control | PCIE_PERSTB, base + PCIE_RESET_CONTROL);
	control = readl(base + PCIE_RESET_CONTROL);
	pr_info("nokia-pcie0-link: reset write completed, control=0x%08x\n", control);
	if (!(control & PCIE_PERSTB)) {
		pr_err("nokia-pcie0-link: reset bit did not read back\n");
		return -EIO;
	}
	msleep(500);
	link = readl(base + PCIE_DL_STATUS);
	status = readl(base + PCIE_STATUS);
	control = readl(base + PCIE_LINK_CONTROL);
	pr_info("nokia-pcie0-link: after 500ms dl=0x%08x status=0x%08x link_control=0x%08x\n",
		link, status, control);
	return 0;
}

static int __init pcie0_link_init(void)
{
	struct device_node *chosen;
	void __iomem *base;
	bool enabled;
	int ret;

	if (!of_machine_is_compatible("nokia,ha140wb"))
		return -ENODEV;
	chosen = of_find_node_by_path("/chosen");
	if (!chosen)
		return -ENODEV;
	enabled = of_property_read_bool(chosen, "nokia,pcie0-power-on-diag") &&
		  of_property_read_bool(chosen, "nokia,pcie0-regs-diag");
	of_node_put(chosen);
	if (!enabled) {
		pr_err("nokia-pcie0-link: register diagnostic boot required\n");
		return -EPERM;
	}
	ret = pcie0_check_power();
	if (ret) {
		pr_err("nokia-pcie0-link: power preflight failed: %d\n", ret);
		return ret;
	}
	if (!request_mem_region(PCIE0_BASE, PCIE0_SIZE, "nokia-pcie0-link")) {
		pr_err("nokia-pcie0-link: controller region is busy\n");
		return -EBUSY;
	}
	base = ioremap(PCIE0_BASE, PCIE0_SIZE);
	if (!base) {
		ret = -ENOMEM;
		goto out_region;
	}
	ret = pcie0_run(base, release_reset);
	iounmap(base);
out_region:
	release_mem_region(PCIE0_BASE, PCIE0_SIZE);
	return ret;
}

static void __exit pcie0_link_exit(void)
{
	pr_info("nokia-pcie0-link: unloaded; hardware state unchanged\n");
}

module_init(pcie0_link_init);
module_exit(pcie0_link_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("Experimental Nokia HA-140W-B PCIe 0 link diagnostic");
