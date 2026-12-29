#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
set -eu

if [ "$#" -ne 1 ]; then
	echo "Usage: sh $0 <nokia-pcie0-link.c>" >&2
	exit 2
fi

workdir=$(mktemp -d)
trap 'rm -f "$workdir/run.h" "$workdir/test.c" "$workdir/test"; rmdir "$workdir"' 0
trap 'exit 1' HUP INT TERM

awk '
	/^static int pcie0_(run|identify)\(/ { found++; copy = 1 }
	copy { print }
	copy && /^}$/ { copy = 0; closed++ }
	END {
		if (found != 2 || closed != 2) {
			print "Expected both PCIe 0 experiments" > "/dev/stderr"
			exit 1
		}
	}
' "$1" > "$workdir/run.h"

cat > "$workdir/test.c" <<'EOF'
#include <stdbool.h>
#include <stdint.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define __iomem
#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define PCIE_ID 0x0000
#define PCIE_COMMAND 0x0004
#define PCIE_BUS_NUMBERS 0x0018
#define PCIE_LINK_CONTROL 0x00bc
#define PCIE_DL_STATUS 0x1048
#define PCIE_MISC_CONTROL 0x4008
#define PCIE_OUTBOUND_LO 0x400c
#define PCIE_OUTBOUND_HI 0x4010
#define PCIE_INBOUND1_LO 0x402c
#define PCIE_INBOUND1_HI 0x4030
#define PCIE_INBOUND2_LO 0x4034
#define PCIE_INBOUND2_HI 0x4038
#define PCIE_RESET_CONTROL 0x4064
#define PCIE_STATUS 0x4068
#define PCIE_REVISION 0x406c
#define PCIE_OUTBOUND_LIMIT 0x4070
#define PCIE_UBUS_CONTROL 0x40a4
#define PCIE_REMAP1_LO 0x40ac
#define PCIE_REMAP1_HI 0x40b0
#define PCIE_REMAP2_LO 0x40b4
#define PCIE_REMAP2_HI 0x40b8
#define PCIE_EXT_CONFIG 0x8000
#define PCIE_EXT_INDEX 0x9000
#define PCIE_PERSTB (1U << 2)
#define PCIE_PHY_LINK_UP (1U << 13)
#define PCIE_LINK_READY ((1U << 4) | (1U << 5))
#define PCIE_CFG_READ_UR (1U << 13)
typedef uint32_t u32;
static u32 regs[0x9004 / sizeof(u32)];
static unsigned int writes, sleeps, config_reads;
static bool reject_ur_enable;
static const unsigned int config_offsets[] = {
	0x00, 0x04, 0x08, 0x10, 0x14, 0x2c,
};

static u32 readl(void *addr)
{
	if ((unsigned char *)addr >= (unsigned char *)regs + PCIE_EXT_CONFIG &&
	    (unsigned char *)addr < (unsigned char *)regs + PCIE_EXT_CONFIG + 0x1000) {
		if (config_reads >= ARRAY_SIZE(config_offsets) ||
		    (unsigned char *)addr != (unsigned char *)regs + PCIE_EXT_CONFIG +
					     config_offsets[config_reads]) {
			fputs("Unexpected endpoint configuration read\n", stderr);
			exit(1);
		}
		config_reads++;
	}
	return *(u32 *)addr;
}

static void writel(u32 value, void *addr)
{
	if (addr != &regs[PCIE_RESET_CONTROL / sizeof(u32)] &&
	    addr != &regs[PCIE_MISC_CONTROL / sizeof(u32)] &&
	    addr != &regs[PCIE_BUS_NUMBERS / sizeof(u32)] &&
	    addr != &regs[PCIE_EXT_INDEX / sizeof(u32)]) {
		fputs("Unexpected controller write\n", stderr);
		exit(1);
	}
	writes++;
	if (reject_ur_enable && addr == &regs[PCIE_MISC_CONTROL / sizeof(u32)] &&
	    (value & PCIE_CFG_READ_UR))
		return;
	*(u32 *)addr = value;
}

static void msleep(unsigned int ms)
{
	if (ms != 500) {
		fputs("Unexpected delay\n", stderr);
		exit(1);
	}
	sleeps++;
}

static void log_message(const char *fmt, ...)
{
	(void)fmt;
}
#define pr_info log_message
#define pr_err log_message
#define pr_warn log_message

#include "run.h"

static void check(bool result, const char *message)
{
	if (!result) {
		fprintf(stderr, "FAIL: %s\n", message);
		exit(1);
	}
}

static void reset_test(void)
{
	memset(regs, 0, sizeof(regs));
	regs[PCIE_ID / sizeof(u32)] = 0x684614e4;
	regs[PCIE_REVISION / sizeof(u32)] = 0x321;
	writes = sleeps = config_reads = 0;
	reject_ur_enable = false;
}

int main(void)
{
	reset_test();
	check(pcie0_run(regs, false) == 0 && !writes && !sleeps,
	      "default diagnostic performs no writes");
	reset_test();
	regs[PCIE_REVISION / sizeof(u32)] = 0x320;
	check(pcie0_run(regs, true) == -ENODEV && !writes,
	      "unexpected revision rejected");
	reset_test();
	regs[PCIE_RESET_CONTROL / sizeof(u32)] = PCIE_PERSTB;
	check(pcie0_run(regs, true) == -EBUSY && !writes,
	      "already released reset rejected");
	reset_test();
	regs[PCIE_DL_STATUS / sizeof(u32)] = PCIE_PHY_LINK_UP;
	check(pcie0_run(regs, true) == -EBUSY && !writes,
	      "existing link rejected");
	reset_test();
	regs[PCIE_RESET_CONTROL / sizeof(u32)] = 0x80;
	check(pcie0_run(regs, true) == 0 && writes == 1 && sleeps == 1 &&
	      regs[PCIE_RESET_CONTROL / sizeof(u32)] == (0x80 | PCIE_PERSTB),
	      "reset release preserves other bits and waits for link");

	reset_test();
	check(pcie0_identify(regs) == -ENOLINK && !writes && !config_reads,
	      "endpoint access requires a live link");
	reset_test();
	regs[PCIE_RESET_CONTROL / sizeof(u32)] = PCIE_PERSTB;
	regs[PCIE_DL_STATUS / sizeof(u32)] = PCIE_PHY_LINK_UP;
	regs[PCIE_STATUS / sizeof(u32)] = PCIE_LINK_READY;
	regs[PCIE_BUS_NUMBERS / sizeof(u32)] = 0x00020200;
	check(pcie0_identify(regs) == -EBUSY && !writes && !config_reads,
	      "unexpected bus routing rejected");
	reset_test();
	regs[PCIE_RESET_CONTROL / sizeof(u32)] = PCIE_PERSTB;
	regs[PCIE_DL_STATUS / sizeof(u32)] = PCIE_PHY_LINK_UP;
	regs[PCIE_STATUS / sizeof(u32)] = PCIE_LINK_READY;
	regs[PCIE_BUS_NUMBERS / sizeof(u32)] = 0x12000000;
	regs[PCIE_MISC_CONTROL / sizeof(u32)] = 0x80;
	regs[PCIE_EXT_CONFIG / sizeof(u32)] = 0xaa5214e4;
	check(pcie0_identify(regs) == 0 && writes == 5 && config_reads == 6 &&
	      regs[PCIE_BUS_NUMBERS / sizeof(u32)] == 0x12000000 &&
	      regs[PCIE_MISC_CONTROL / sizeof(u32)] == 0x80 &&
	      regs[PCIE_EXT_INDEX / sizeof(u32)] == 0x00100000,
	      "endpoint reads restore temporary bus and control changes");
	reset_test();
	regs[PCIE_RESET_CONTROL / sizeof(u32)] = PCIE_PERSTB;
	regs[PCIE_DL_STATUS / sizeof(u32)] = PCIE_PHY_LINK_UP;
	regs[PCIE_STATUS / sizeof(u32)] = PCIE_LINK_READY;
	regs[PCIE_BUS_NUMBERS / sizeof(u32)] = 0x00ff0100;
	regs[PCIE_MISC_CONTROL / sizeof(u32)] = PCIE_CFG_READ_UR;
	regs[PCIE_EXT_CONFIG / sizeof(u32)] = 0xaa5214e4;
	check(pcie0_identify(regs) == 0 && writes == 1 && config_reads == 6 &&
	      regs[PCIE_BUS_NUMBERS / sizeof(u32)] == 0x00ff0100 &&
	      regs[PCIE_MISC_CONTROL / sizeof(u32)] == PCIE_CFG_READ_UR,
	      "existing bus routing and config handling remain unchanged");
	reset_test();
	regs[PCIE_RESET_CONTROL / sizeof(u32)] = PCIE_PERSTB;
	regs[PCIE_DL_STATUS / sizeof(u32)] = PCIE_PHY_LINK_UP;
	regs[PCIE_STATUS / sizeof(u32)] = PCIE_LINK_READY;
	reject_ur_enable = true;
	check(pcie0_identify(regs) == -EIO && !config_reads &&
	      regs[PCIE_BUS_NUMBERS / sizeof(u32)] == 0 &&
	      regs[PCIE_MISC_CONTROL / sizeof(u32)] == 0,
	      "failed config handling setup prevents endpoint access");
	reset_test();
	regs[PCIE_RESET_CONTROL / sizeof(u32)] = PCIE_PERSTB;
	regs[PCIE_DL_STATUS / sizeof(u32)] = PCIE_PHY_LINK_UP;
	regs[PCIE_STATUS / sizeof(u32)] = PCIE_LINK_READY;
	regs[PCIE_EXT_CONFIG / sizeof(u32)] = 0xffffffff;
	check(pcie0_identify(regs) == -ENODEV && config_reads == 1 &&
	      regs[PCIE_BUS_NUMBERS / sizeof(u32)] == 0 &&
	      regs[PCIE_MISC_CONTROL / sizeof(u32)] == 0,
	      "absent endpoint stops further reads and restores controls");
	reset_test();
	regs[PCIE_RESET_CONTROL / sizeof(u32)] = PCIE_PERSTB;
	regs[PCIE_DL_STATUS / sizeof(u32)] = PCIE_PHY_LINK_UP;
	regs[PCIE_STATUS / sizeof(u32)] = PCIE_LINK_READY;
	regs[PCIE_EXT_CONFIG / sizeof(u32)] = 0xffff0001;
	check(pcie0_identify(regs) == -EAGAIN && config_reads == 1,
	      "configuration retry stops further reads");
	puts("PASS: Nokia PCIe 0 reset and endpoint experiment");
	return 0;
}
EOF

cc -std=gnu99 -Wall -Wextra -Werror -I "$workdir" \
	"$workdir/test.c" -o "$workdir/test"
"$workdir/test"
