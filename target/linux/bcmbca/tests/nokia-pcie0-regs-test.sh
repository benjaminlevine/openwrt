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
	/^static void bcmbca_pmb_pcie0_regs_diag\(/ { found++; copy = 1 }
	copy { print }
	copy && /^}$/ { copy = 0; closed++ }
	END {
		if (found != 1 || closed != 1) {
			print "Expected exactly one PCIe 0 register diagnostic" > "/dev/stderr"
			exit 1
		}
	}
' "$driver" > "$workdir/diag.h"

cat > "$workdir/test.c" <<'EOF'
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define __iomem
typedef uint32_t u32;
struct device { int unused; };
struct device_node { int unused; };
static struct device_node node;
static unsigned char registers[0x4070];
static bool nokia, chosen_exists, power_marker, regs_marker;
static unsigned int reads, puts_count;
static const unsigned int offsets[] = { 0x4064, 0x1048, 0x00bc };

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
	if (np != &node)
		return false;
	if (strcmp(name, "nokia,pcie0-power-on-diag") == 0)
		return power_marker;
	return strcmp(name, "nokia,pcie0-regs-diag") == 0 && regs_marker;
}

static void of_node_put(const struct device_node *np)
{
	if (np == &node)
		puts_count++;
}

static u32 readl(void *addr)
{
	if (reads >= sizeof(offsets) / sizeof(offsets[0]) ||
	    (unsigned char *)addr != registers + offsets[reads]) {
		fputs("Unexpected controller register read\n", stderr);
		exit(1);
	}
	return offsets[reads++];
}

static void dev_info(struct device *dev, const char *fmt, ...)
{
	(void)dev;
	(void)fmt;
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

	chosen_exists = power_marker = regs_marker = true;
	bcmbca_pmb_pcie0_regs_diag(&dev, registers);
	check(reads == 0 && puts_count == 0, "other board rejected");
	nokia = true;
	chosen_exists = false;
	bcmbca_pmb_pcie0_regs_diag(&dev, registers);
	check(reads == 0 && puts_count == 0, "missing chosen rejected");
	chosen_exists = true;
	power_marker = false;
	bcmbca_pmb_pcie0_regs_diag(&dev, registers);
	check(reads == 0 && puts_count == 1, "power marker required");
	power_marker = true;
	regs_marker = false;
	bcmbca_pmb_pcie0_regs_diag(&dev, registers);
	check(reads == 0 && puts_count == 2, "register marker required");
	regs_marker = true;
	bcmbca_pmb_pcie0_regs_diag(&dev, registers);
	check(reads == 3 && puts_count == 3, "three selected registers read in order");
	puts("PASS: Nokia PCIe 0 register diagnostic gating and reads");
	return 0;
}
EOF

cc -std=gnu99 -Wall -Wextra -Werror -I "$workdir" \
	"$workdir/test.c" -o "$workdir/test"
"$workdir/test"
