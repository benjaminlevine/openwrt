#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
set -eu

if [ "$#" -ne 1 ]; then
	echo "Usage: sh $0 <prepared-linux-source-directory>" >&2
	exit 2
fi

driver=$1/drivers/pmdomain/bcm/bcmbca-pmb.c
if [ ! -f "$driver" ]; then
	echo "Prepared PMB power driver not found under: $1" >&2
	exit 2
fi

workdir=$(mktemp -d)
trap 'rm -f "$workdir/probe.h" "$workdir/test.c" "$workdir/test"; rmdir "$workdir"' 0
trap 'exit 1' HUP INT TERM

awk '
	/^static int bcmbca_pmb_power_probe\(/ { found++; copy = 1 }
	copy { print }
	copy && /^}$/ { copy = 0; closed++ }
	END {
		if (found != 1 || closed != 1) {
			print "Expected exactly one PMB power probe" > "/dev/stderr"
			exit 1
		}
	}
' "$driver" > "$workdir/probe.h"

cat > "$workdir/test.c" <<'EOF'
#include <stdbool.h>
#include <errno.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define BCM6846_PD_PCIE0 4
#define GENPD_FLAG_ALWAYS_ON (1U << 2)
#define GFP_KERNEL 0

struct device { struct device *parent; void *of_node; };
struct platform_device { struct device dev; };
struct regmap { int unused; };
struct generic_pm_domain {
	const char *name;
	unsigned int flags;
	int (*power_on)(struct generic_pm_domain *);
	int (*power_off)(struct generic_pm_domain *);
};
struct bcmbca_pmb_power_data { const char *name; unsigned int flags, id; };
struct bcmbca_pmb_power_variant {
	const struct bcmbca_pmb_power_data *domains;
	unsigned int num_domains;
};
struct bcmbca_pmb_power_domain {
	struct generic_pm_domain genpd;
	struct device *dev;
	struct regmap *regmap;
	const struct bcmbca_pmb_power_data *data;
	bool pcie0_diag_hold;
};
struct genpd_onecell_data {
	struct generic_pm_domain **domains;
	unsigned int num_domains;
};

static const struct bcmbca_pmb_power_data data[] = {
	{ "always-on", GENPD_FLAG_ALWAYS_ON, 0 },
	{ "one", 0, 1 },
	{ "two", 0, 2 },
	{ "three", 0, 3 },
	{ "pcie0", 0, 4 },
	{ "pcie1", 0, 5 },
};
static const struct bcmbca_pmb_power_variant variant = { data, 6 };
static struct regmap map;
static bool requested, pcie_initially_on, pcie_held;
static int preflight_result, power_result;
static unsigned int power_calls[6], inspect_calls, provider_calls, removed;
static bool inspected_after_power, pcie_init_off;

static struct bcmbca_pmb_power_domain *to_pd(struct generic_pm_domain *genpd)
{
	return (struct bcmbca_pmb_power_domain *)
		((char *)genpd - offsetof(struct bcmbca_pmb_power_domain, genpd));
}

static struct regmap *dev_get_regmap(struct device *dev, const char *name)
{
	(void)dev;
	(void)name;
	return &map;
}

static const void *device_get_match_data(struct device *dev)
{
	(void)dev;
	return &variant;
}

static void *devm_kzalloc(struct device *dev, size_t size, int flags)
{
	(void)dev;
	(void)flags;
	return calloc(1, size);
}

static void *devm_kcalloc(struct device *dev, size_t count, size_t size, int flags)
{
	(void)dev;
	(void)flags;
	return calloc(count, size);
}

static void dev_warn(struct device *dev, const char *fmt, ...)
{
	(void)dev;
	(void)fmt;
}

static void dev_info(struct device *dev, const char *fmt, ...)
{
	(void)dev;
	(void)fmt;
}

static int dev_err_probe(struct device *dev, int error, const char *fmt, ...)
{
	(void)dev;
	(void)fmt;
	return error;
}

static void bcmbca_pmb_pcie_diag(struct device *dev, struct regmap *regmap)
{
	(void)dev;
	(void)regmap;
}

static bool bcmbca_pmb_pcie0_diag_requested(void)
{
	return requested;
}

static int bcmbca_pmb_pcie0_diag_preflight(struct regmap *regmap)
{
	(void)regmap;
	return preflight_result;
}

static int bcmbca_pmb_power_is_off(struct bcmbca_pmb_power_domain *pd, bool *off)
{
	*off = pd->data->id != BCM6846_PD_PCIE0 || !pcie_initially_on;
	return 0;
}

static int bcmbca_pmb_power_on(struct generic_pm_domain *genpd)
{
	struct bcmbca_pmb_power_domain *pd = to_pd(genpd);

	power_calls[pd->data->id]++;
	if (pd->data->id == BCM6846_PD_PCIE0) {
		pcie_held = pd->pcie0_diag_hold && (genpd->flags & GENPD_FLAG_ALWAYS_ON);
		return power_result;
	}
	return 0;
}

static int bcmbca_pmb_power_off(struct generic_pm_domain *genpd)
{
	(void)genpd;
	return 0;
}

static void bcmbca_pmb_pcie0_diag_inspect(struct device *dev, struct regmap *regmap)
{
	(void)dev;
	(void)regmap;
	inspect_calls++;
	inspected_after_power = power_calls[BCM6846_PD_PCIE0] == 1;
}

static int pm_genpd_init(struct generic_pm_domain *genpd, void *governor, bool off)
{
	struct bcmbca_pmb_power_domain *pd = to_pd(genpd);

	(void)governor;
	if (pd->data->id == BCM6846_PD_PCIE0)
		pcie_init_off = off;
	return off && (genpd->flags & GENPD_FLAG_ALWAYS_ON) ? -EINVAL : 0;
}

static int pm_genpd_remove(struct generic_pm_domain *genpd)
{
	(void)genpd;
	removed++;
	return 0;
}

static int of_genpd_add_provider_onecell(void *node, struct genpd_onecell_data *onecell)
{
	(void)node;
	(void)onecell;
	provider_calls++;
	return 0;
}

#include "probe.h"

static void check(bool result, const char *message)
{
	if (!result) {
		fprintf(stderr, "FAIL: %s\n", message);
		exit(1);
	}
}

static void reset_test(void)
{
	requested = pcie_initially_on = pcie_held = false;
	inspected_after_power = pcie_init_off = false;
	preflight_result = power_result = 0;
	inspect_calls = provider_calls = removed = 0;
	memset(power_calls, 0, sizeof(power_calls));
}

int main(void)
{
	struct platform_device pdev = { 0 };

	reset_test();
	check(bcmbca_pmb_power_probe(&pdev) == 0, "ordinary probe succeeds");
	check(power_calls[0] == 1 && power_calls[BCM6846_PD_PCIE0] == 0 &&
	      inspect_calls == 0 && provider_calls == 1,
	      "ordinary always-on domain works, PCIe diagnostic remains inactive");

	reset_test();
	requested = true;
	preflight_result = -EBUSY;
	check(bcmbca_pmb_power_probe(&pdev) == 0 &&
	      power_calls[BCM6846_PD_PCIE0] == 0 && inspect_calls == 0,
	      "failed preflight skips PCIe power-on and inspection");

	reset_test();
	requested = true;
	check(bcmbca_pmb_power_probe(&pdev) == 0, "diagnostic probe succeeds");
	check(power_calls[BCM6846_PD_PCIE0] == 1 && pcie_held &&
	      inspect_calls == 1 && inspected_after_power && !pcie_init_off &&
	      provider_calls == 1,
	      "PCIe is powered and held before inspection and domain registration");

	reset_test();
	requested = true;
	power_result = -EIO;
	check(bcmbca_pmb_power_probe(&pdev) == -EIO &&
	      power_calls[BCM6846_PD_PCIE0] == 1 && pcie_held &&
	      inspect_calls == 0 && provider_calls == 0 &&
	      removed == BCM6846_PD_PCIE0,
	      "failed PCIe power-on stops inspection and removes previous domains");

	reset_test();
	requested = true;
	pcie_initially_on = true;
	check(bcmbca_pmb_power_probe(&pdev) == 0 &&
	      power_calls[BCM6846_PD_PCIE0] == 0 && inspect_calls == 1 &&
	      !pcie_init_off && provider_calls == 1,
	      "domain already on is inspected without another power request");

	puts("PASS: Nokia PCIe 0 diagnostic probe power-on and failure paths");
	return 0;
}
EOF

cc -std=c99 -Wall -Wextra -Werror -pedantic -I "$workdir" \
	"$workdir/test.c" -o "$workdir/test"
"$workdir/test"
