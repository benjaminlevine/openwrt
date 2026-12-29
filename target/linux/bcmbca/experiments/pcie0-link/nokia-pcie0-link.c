// SPDX-License-Identifier: GPL-2.0-only
#include <linux/array_size.h>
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
#define PCIE0_SIZE		0x9004
#define PCIE_ID			0x0000
#define PCIE_COMMAND		0x0004
#define PCIE_BUS_NUMBERS	0x0018
#define PCIE_LINK_CONTROL	0x00bc
#define PCIE_DL_STATUS		0x1048
#define PCIE_MISC_CONTROL	0x4008
#define PCIE_OUTBOUND_LO	0x400c
#define PCIE_OUTBOUND_HI	0x4010
#define PCIE_INBOUND1_LO	0x402c
#define PCIE_INBOUND1_HI	0x4030
#define PCIE_INBOUND2_LO	0x4034
#define PCIE_INBOUND2_HI	0x4038
#define PCIE_RESET_CONTROL	0x4064
#define PCIE_STATUS		0x4068
#define PCIE_REVISION		0x406c
#define PCIE_OUTBOUND_LIMIT	0x4070
#define PCIE_UBUS_CONTROL	0x40a4
#define PCIE_REMAP1_LO		0x40ac
#define PCIE_REMAP1_HI		0x40b0
#define PCIE_REMAP2_LO		0x40b4
#define PCIE_REMAP2_HI		0x40b8
#define PCIE_EXT_CONFIG		0x8000
#define PCIE_EXT_INDEX		0x9000
#define PCIE_PERSTB		BIT(2)
#define PCIE_PHY_LINK_UP	BIT(13)
#define PCIE_LINK_READY		(BIT(4) | BIT(5))
#define PCIE_CFG_READ_UR	BIT(13)

#define ZONE_POWER_DOWN		BIT(9)
#define ZONE_POWER_UP		BIT(10)
#define ZONE_POWER_OFF		BIT(25)
#define ZONE_POWER_ON		BIT(26)

static bool release_reset;
module_param(release_reset, bool, 0400);
MODULE_PARM_DESC(release_reset, "Experimentally release PCIe 0 reset");

static bool identify_endpoint;
module_param(identify_endpoint, bool, 0400);
MODULE_PARM_DESC(identify_endpoint, "Read PCIe 0 endpoint identification");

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

static int pcie0_identify(void __iomem *base)
{
	static const struct {
		const char *name;
		unsigned int offset;
	} host_regs[] = {
		{ "root_command_status", PCIE_COMMAND },
		{ "outbound0_lo", PCIE_OUTBOUND_LO },
		{ "outbound0_hi", PCIE_OUTBOUND_HI },
		{ "outbound0_base_limit", PCIE_OUTBOUND_LIMIT },
		{ "inbound1_lo", PCIE_INBOUND1_LO },
		{ "inbound1_hi", PCIE_INBOUND1_HI },
		{ "inbound2_lo", PCIE_INBOUND2_LO },
		{ "inbound2_hi", PCIE_INBOUND2_HI },
		{ "ubus_control", PCIE_UBUS_CONTROL },
		{ "remap1_lo", PCIE_REMAP1_LO },
		{ "remap1_hi", PCIE_REMAP1_HI },
		{ "remap2_lo", PCIE_REMAP2_LO },
		{ "remap2_hi", PCIE_REMAP2_HI },
	};
	u32 buses, misc, value, id;
	bool changed_buses = false, changed_misc = false, selected = false;
	unsigned int i;
	int ret = 0;

	if (!(readl(base + PCIE_RESET_CONTROL) & PCIE_PERSTB) ||
	    !(readl(base + PCIE_DL_STATUS) & PCIE_PHY_LINK_UP) ||
	    (readl(base + PCIE_STATUS) & PCIE_LINK_READY) != PCIE_LINK_READY) {
		pr_err("nokia-pcie0-link: link not ready, endpoint read skipped\n");
		return -ENOLINK;
	}

	buses = readl(base + PCIE_BUS_NUMBERS);
	misc = readl(base + PCIE_MISC_CONTROL);
	pr_info("nokia-pcie0-link: initial buses=0x%08x misc=0x%08x\n", buses, misc);
	if ((buses & 0x00ffffff) &&
	    ((buses & 0x0000ffff) != 0x00000100 || !(buses & 0x00ff0000))) {
		pr_err("nokia-pcie0-link: unexpected bus routing, endpoint read skipped\n");
		return -EBUSY;
	}

	for (i = 0; i < ARRAY_SIZE(host_regs); i++) {
		pr_info("nokia-pcie0-link: reading %s\n", host_regs[i].name);
		value = readl(base + host_regs[i].offset);
		pr_info("nokia-pcie0-link: %s=0x%08x\n", host_regs[i].name, value);
	}

	if (!(misc & PCIE_CFG_READ_UR)) {
		changed_misc = true;
		pr_info("nokia-pcie0-link: enabling config unsupported-read handling\n");
		writel(misc | PCIE_CFG_READ_UR, base + PCIE_MISC_CONTROL);
		if (!(readl(base + PCIE_MISC_CONTROL) & PCIE_CFG_READ_UR)) {
			pr_err("nokia-pcie0-link: config handling did not read back\n");
			ret = -EIO;
			goto restore;
		}
	}
	if (!(buses & 0x00ffffff)) {
		changed_buses = true;
		pr_info("nokia-pcie0-link: temporarily routing bus 01\n");
		writel((buses & 0xff000000) | 0x00010100, base + PCIE_BUS_NUMBERS);
		value = readl(base + PCIE_BUS_NUMBERS);
		if ((value & 0x00ffffff) != 0x00010100) {
			pr_err("nokia-pcie0-link: bus routing did not read back\n");
			ret = -EIO;
			goto restore;
		}
	}
	if ((readl(base + PCIE_STATUS) & PCIE_LINK_READY) != PCIE_LINK_READY) {
		pr_err("nokia-pcie0-link: link dropped, endpoint read skipped\n");
		ret = -ENOLINK;
		goto restore;
	}
	pr_info("nokia-pcie0-link: selecting 01:00.0\n");
	writel(0x00100000, base + PCIE_EXT_INDEX);
	selected = true;
	pr_info("nokia-pcie0-link: reading endpoint vendor and device ID\n");
	id = readl(base + PCIE_EXT_CONFIG);
	pr_info("nokia-pcie0-link: endpoint vendor_device=0x%08x\n", id);
	if (!(id & 0xffff) || (id & 0xffff) == 0xffff) {
		ret = -ENODEV;
		goto restore;
	}
	if ((id & 0xffff) == 0x0001) {
		pr_warn("nokia-pcie0-link: endpoint returned configuration retry status\n");
		ret = -EAGAIN;
		goto restore;
	}
	pr_info("nokia-pcie0-link: reading endpoint command/status\n");
	value = readl(base + PCIE_EXT_CONFIG + 0x04);
	pr_info("nokia-pcie0-link: endpoint command_status=0x%08x\n", value);
	pr_info("nokia-pcie0-link: reading endpoint class\n");
	value = readl(base + PCIE_EXT_CONFIG + 0x08);
	pr_info("nokia-pcie0-link: endpoint class_revision=0x%08x\n", value);
	pr_info("nokia-pcie0-link: reading endpoint BAR0\n");
	value = readl(base + PCIE_EXT_CONFIG + 0x10);
	pr_info("nokia-pcie0-link: endpoint bar0=0x%08x\n", value);
	pr_info("nokia-pcie0-link: reading endpoint BAR1\n");
	value = readl(base + PCIE_EXT_CONFIG + 0x14);
	pr_info("nokia-pcie0-link: endpoint bar1=0x%08x\n", value);
	pr_info("nokia-pcie0-link: reading endpoint subsystem\n");
	value = readl(base + PCIE_EXT_CONFIG + 0x2c);
	pr_info("nokia-pcie0-link: endpoint subsystem=0x%08x\n", value);

restore:
	if (changed_buses) {
		writel(buses, base + PCIE_BUS_NUMBERS);
		value = readl(base + PCIE_BUS_NUMBERS);
		if (value != buses) {
			pr_err("nokia-pcie0-link: bus routing restore failed: 0x%08x\n", value);
			ret = -EIO;
		}
	}
	if (changed_misc) {
		writel(misc, base + PCIE_MISC_CONTROL);
		value = readl(base + PCIE_MISC_CONTROL);
		if (value != misc) {
			pr_err("nokia-pcie0-link: config handling restore failed: 0x%08x\n", value);
			ret = -EIO;
		}
	}
	pr_info("nokia-pcie0-link: endpoint probe finished: %d\n", ret);
	if (selected)
		pr_info("nokia-pcie0-link: config index remains at 01:00.0\n");
	return ret;
}

static int __init pcie0_link_init(void)
{
	struct device_node *chosen;
	void __iomem *base;
	bool enabled;
	int ret;

	if (release_reset && identify_endpoint) {
		pr_err("nokia-pcie0-link: select only one experiment per load\n");
		return -EINVAL;
	}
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
	if (!ret && identify_endpoint)
		ret = pcie0_identify(base);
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
