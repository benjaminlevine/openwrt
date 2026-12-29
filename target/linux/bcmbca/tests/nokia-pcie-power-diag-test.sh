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
trap 'rm -f "$workdir/diag.h" "$workdir/test.c" "$workdir/test"; rmdir "$workdir"' 0
trap 'exit 1' HUP INT TERM

awk '
	/^static void bcmbca_pmb_pcie_diag\(/ { found++; copy = 1 }
	copy { print }
	copy && /^}$/ { copy = 0; closed++ }
	END {
		if (found != 1 || closed != 1) {
			print "Expected exactly one PCIe diagnostic function" > "/dev/stderr"
			exit 1
		}
	}
' "$driver" > "$workdir/diag.h"

cat > "$workdir/test.c" <<'EOF'
#include <stdbool.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define BCMBCA_PMB_REG(bus, device, offset) \
	(((bus) << 24) | ((device) << 16) | (offset))
#define BCM6846_PD_PCIE0 4
#define BCM6846_PD_PCIE1 5

struct device { int unused; };
struct device_node { int unused; };
struct regmap { int unused; };
struct bcmbca_pmb_power_block { unsigned int bus, device; };
struct bcmbca_pmb_power_data {
	const char *name;
	const struct bcmbca_pmb_power_block *blocks;
};

static const struct bcmbca_pmb_power_block blocks[] = { { 0, 18 }, { 0, 19 } };
static const struct bcmbca_pmb_power_data bcm6846_domains[] = {
	[BCM6846_PD_PCIE0] = { "pcie0", &blocks[0] },
	[BCM6846_PD_PCIE1] = { "pcie1", &blocks[1] },
};
static bool nokia, chosen_exists, enabled;
static unsigned int reads[4], read_count, infos, warnings, puts_count;
static unsigned int fail_reg;
static struct device_node node;

static bool of_machine_is_compatible(const char *name)
{
	return nokia && strcmp(name, "nokia,ha140wb") == 0;
}

static struct device_node *of_find_node_by_path(const char *path)
{
	return chosen_exists && strcmp(path, "/chosen") == 0 ? &node : NULL;
}

static bool of_property_read_bool(const struct device_node *np, const char *name)
{
	return np == &node && enabled && strcmp(name, "nokia,pcie-power-diag") == 0;
}

static void of_node_put(const struct device_node *np)
{
	if (np == &node)
		puts_count++;
}

static unsigned int bcmbca_pmb_zone_reg(const struct bcmbca_pmb_power_block *block,
					unsigned int zone)
{
	return BCMBCA_PMB_REG(block->bus, block->device, 32 + zone * 8);
}

static int regmap_read(struct regmap *map, unsigned int reg, unsigned int *value)
{
	(void)map;
	if (read_count >= ARRAY_SIZE(reads)) {
		fputs("Unexpected extra PMB read\n", stderr);
		exit(1);
	}
	reads[read_count++] = reg;
	if (reg == fail_reg)
		return -5;
	*value = reg;
	return 0;
}

static void dev_info(struct device *dev, const char *fmt, ...)
{
	(void)dev;
	(void)fmt;
	infos++;
}

static void dev_warn(struct device *dev, const char *fmt, ...)
{
	(void)dev;
	(void)fmt;
	warnings++;
}

#include "diag.h"

static void check(bool result, const char *message)
{
	if (!result) {
		fprintf(stderr, "FAIL: %s\n", message);
		exit(1);
	}
}

int main(void)
{
	struct device dev = { 0 };
	struct regmap map = { 0 };

	chosen_exists = enabled = true;
	bcmbca_pmb_pcie_diag(&dev, &map);
	check(read_count == 0, "other boards must not read PMB");

	nokia = true;
	enabled = false;
	bcmbca_pmb_pcie_diag(&dev, &map);
	check(read_count == 0 && puts_count == 1, "disabled diagnostic");

	enabled = true;
	fail_reg = BCMBCA_PMB_REG(0, 19, 32);
	bcmbca_pmb_pcie_diag(&dev, &map);
	check(read_count == 4 && infos == 3 && warnings == 1, "read failure is reported");
	check(reads[0] == BCMBCA_PMB_REG(0, 18, 32) &&
	      reads[1] == BCMBCA_PMB_REG(0, 18, 5) &&
	      reads[2] == BCMBCA_PMB_REG(0, 19, 32) &&
	      reads[3] == BCMBCA_PMB_REG(0, 19, 5), "register selection");
	check(puts_count == 2, "chosen node released");

	puts("PASS: Nokia PCIe power diagnostic gating and error handling");
	return 0;
}
EOF

cc -std=c99 -Wall -Wextra -Werror -pedantic -I "$workdir" \
	"$workdir/test.c" -o "$workdir/test"
"$workdir/test"
