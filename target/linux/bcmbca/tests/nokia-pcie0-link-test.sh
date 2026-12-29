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
	/^static int pcie0_run\(/ { found++; copy = 1 }
	copy { print }
	copy && /^}$/ { copy = 0; closed++ }
	END {
		if (found != 1 || closed != 1) {
			print "Expected exactly one PCIe 0 experiment" > "/dev/stderr"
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
#define PCIE_ID 0x0000
#define PCIE_LINK_CONTROL 0x00bc
#define PCIE_DL_STATUS 0x1048
#define PCIE_RESET_CONTROL 0x4064
#define PCIE_STATUS 0x4068
#define PCIE_REVISION 0x406c
#define PCIE_PERSTB (1U << 2)
#define PCIE_PHY_LINK_UP (1U << 13)
typedef uint32_t u32;
static u32 regs[0x4070 / sizeof(u32)];
static unsigned int writes, sleeps;

static u32 readl(void *addr)
{
	return *(u32 *)addr;
}

static void writel(u32 value, void *addr)
{
	if (addr != &regs[PCIE_RESET_CONTROL / sizeof(u32)]) {
		fputs("Unexpected controller write\n", stderr);
		exit(1);
	}
	writes++;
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
	writes = sleeps = 0;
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
	puts("PASS: Nokia PCIe 0 link experiment gating and reset write");
	return 0;
}
EOF

cc -std=gnu99 -Wall -Wextra -Werror -I "$workdir" \
	"$workdir/test.c" -o "$workdir/test"
"$workdir/test"
