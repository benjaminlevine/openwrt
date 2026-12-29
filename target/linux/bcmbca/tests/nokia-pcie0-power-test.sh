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
	/^static (bool bcmbca_pmb_pcie0_diag_requested|int bcmbca_pmb_pcie0_diag_preflight)\(/ {
		found++; copy = 1
	}
	copy { print }
	copy && /^}$/ { copy = 0; closed++ }
	END {
		if (found != 2 || closed != 2) {
			print "Expected both PCIe 0 diagnostic functions" > "/dev/stderr"
			exit 1
		}
	}
' "$driver" > "$workdir/diag.h"

cat > "$workdir/test.c" <<'EOF'
#include <stdbool.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define BCMBCA_PMB_REG(bus, device, offset) \
	(((bus) << 24) | ((device) << 16) | (offset))
#define BCM6846_PD_PCIE0 4
#define BCM6846_PD_PCIE1 5
#define BCM6846_ZONE_POWER_OFF (1U << 25)
#define BCM6846_ZONE_POWER_ON (1U << 26)
#define BCM6846_ZONE_POWER_DOWN (1U << 9)
#define BCM6846_ZONE_POWER_UP (1U << 10)

struct device_node { int unused; };
struct regmap { int unused; };
struct bcmbca_pmb_power_block { unsigned int bus, device; };
struct bcmbca_pmb_power_data { const struct bcmbca_pmb_power_block *blocks; };
static const struct bcmbca_pmb_power_block blocks[] = { { 0, 18 }, { 0, 19 } };
static const struct bcmbca_pmb_power_data bcm6846_domains[] = {
	[BCM6846_PD_PCIE0] = { &blocks[0] },
	[BCM6846_PD_PCIE1] = { &blocks[1] },
};

static bool nokia, chosen_exists, enabled;
static struct device_node node;
static unsigned int values[4], read_count, fail_read;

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
	return np == &node && enabled &&
	       strcmp(name, "nokia,pcie0-power-on-diag") == 0;
}

static void of_node_put(const struct device_node *np)
{
	(void)np;
}

static unsigned int bcmbca_pmb_zone_reg(const struct bcmbca_pmb_power_block *block,
					unsigned int zone)
{
	return BCMBCA_PMB_REG(block->bus, block->device, 32 + zone * 8);
}

static int regmap_read(struct regmap *map, unsigned int reg, unsigned int *value)
{
	const unsigned int expected[] = {
		BCMBCA_PMB_REG(0, 18, 32), BCMBCA_PMB_REG(0, 18, 5),
		BCMBCA_PMB_REG(0, 19, 32), BCMBCA_PMB_REG(0, 19, 5),
	};
	unsigned int index = read_count++;

	(void)map;
	if (index >= ARRAY_SIZE(expected) || reg != expected[index]) {
		fputs("Unexpected PMB read\n", stderr);
		exit(1);
	}
	if (index == fail_read)
		return -EIO;
	*value = values[index];
	return 0;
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
	struct regmap map = { 0 };

	chosen_exists = enabled = true;
	check(!bcmbca_pmb_pcie0_diag_requested(), "other board rejected");
	nokia = true;
	enabled = false;
	check(!bcmbca_pmb_pcie0_diag_requested(), "marker required");
	enabled = true;
	check(bcmbca_pmb_pcie0_diag_requested(), "diagnostic marker accepted");

	values[0] = values[2] = BCM6846_ZONE_POWER_OFF;
	fail_read = 99;
	check(bcmbca_pmb_pcie0_diag_preflight(&map) == 0 && read_count == 4,
	      "both ports off with zero reset controls");
	read_count = 0;
	values[2] = BCM6846_ZONE_POWER_ON;
	check(bcmbca_pmb_pcie0_diag_preflight(&map) == -EBUSY, "powered sibling rejected");
	read_count = 0;
	values[2] = BCM6846_ZONE_POWER_OFF;
	values[1] = 1;
	check(bcmbca_pmb_pcie0_diag_preflight(&map) == -EINVAL, "nonzero reset rejected");
	read_count = 0;
	values[1] = 0;
	fail_read = 1;
	check(bcmbca_pmb_pcie0_diag_preflight(&map) == -EIO, "read error propagated");

	puts("PASS: Nokia PCIe 0 power-on diagnostic gating and preflight");
	return 0;
}
EOF

cc -std=c99 -Wall -Wextra -Werror -pedantic -I "$workdir" \
	"$workdir/test.c" -o "$workdir/test"
"$workdir/test"
