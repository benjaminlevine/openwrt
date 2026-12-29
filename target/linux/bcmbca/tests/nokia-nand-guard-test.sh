#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
set -eu

if [ "$#" -ne 1 ]; then
	echo "Usage: sh $0 <prepared-linux-source-directory>" >&2
	exit 2
fi

driver=$1/drivers/mtd/nand/raw/brcmnand/brcmnand.c
header=$1/include/linux/mtd/rawnand.h
if [ ! -f "$driver" ] || [ ! -f "$header" ]; then
	echo "Prepared Linux NAND source not found under: $1" >&2
	exit 2
fi

workdir=$(mktemp -d)
trap 'rm -f "$workdir/commands.h" "$workdir/guard.h" "$workdir/test.c" "$workdir/test"; rmdir "$workdir"' 0
trap 'exit 1' HUP INT TERM

awk '$1 == "#define" && $2 ~ /^NAND_CMD_/ { print }' "$header" > "$workdir/commands.h"
awk '
	/^static bool brcmnand_nokia_read_op\(/ { found++; copy = 1 }
	copy { print }
	copy && /^}$/ { copy = 0; closed++ }
	END {
		if (found != 1 || closed != 1) {
			print "Expected exactly one complete Nokia guard function" > "/dev/stderr"
			exit 1
		}
	}
' "$driver" > "$workdir/guard.h"

cat > "$workdir/test.c" <<'EOF'
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>

#include "commands.h"

enum nand_op_instr_type {
	NAND_OP_CMD_INSTR,
	NAND_OP_ADDR_INSTR,
	NAND_OP_DATA_IN_INSTR,
	NAND_OP_DATA_OUT_INSTR,
	NAND_OP_WAITRDY_INSTR
};

struct nand_op_instr {
	enum nand_op_instr_type type;
	union {
		struct {
			unsigned char opcode;
		} cmd;
	} ctx;
};

struct nand_operation {
	bool deassert_wp;
	const struct nand_op_instr *instrs;
	unsigned int ninstrs;
};

#include "guard.h"

static void check(const char *name, bool actual, bool expected)
{
	if (actual != expected) {
		fprintf(stderr, "FAIL: %s\n", name);
		exit(1);
	}
}

static bool expected_command(unsigned int cmd)
{
	switch (cmd) {
	case NAND_CMD_READ0:
	case NAND_CMD_READSTART:
	case NAND_CMD_RNDOUT:
	case NAND_CMD_RNDOUTSTART:
	case NAND_CMD_READID:
	case NAND_CMD_PARAM:
	case NAND_CMD_STATUS:
	case NAND_CMD_RESET:
		return true;
	default:
		return false;
	}
}

int main(void)
{
	struct nand_op_instr instrs[] = {
		{ .type = NAND_OP_CMD_INSTR, .ctx.cmd.opcode = NAND_CMD_READ0 },
		{ .type = NAND_OP_ADDR_INSTR },
		{ .type = NAND_OP_CMD_INSTR, .ctx.cmd.opcode = NAND_CMD_READSTART },
		{ .type = NAND_OP_WAITRDY_INSTR },
		{ .type = NAND_OP_DATA_IN_INSTR },
	};
	struct nand_operation op = {
		.instrs = instrs,
		.ninstrs = sizeof(instrs) / sizeof(instrs[0]),
	};
	unsigned int cmd;

	check("read sequence", brcmnand_nokia_read_op(&op), true);

	for (cmd = 0; cmd <= 0xff; cmd++) {
		instrs[0].ctx.cmd.opcode = cmd;
		if (brcmnand_nokia_read_op(&op) != expected_command(cmd)) {
			fprintf(stderr, "FAIL: command 0x%02x\n", cmd);
			return 1;
		}
	}

	instrs[0].ctx.cmd.opcode = NAND_CMD_READ0;
	op.deassert_wp = true;
	check("WP deassertion", brcmnand_nokia_read_op(&op), false);
	op.deassert_wp = false;

	instrs[4].type = NAND_OP_DATA_OUT_INSTR;
	check("data output", brcmnand_nokia_read_op(&op), false);
	instrs[4].type = (enum nand_op_instr_type)127;
	check("unknown instruction", brcmnand_nokia_read_op(&op), false);
	instrs[4].type = NAND_OP_DATA_IN_INSTR;

	instrs[2].ctx.cmd.opcode = NAND_CMD_ERASE1;
	check("unsafe command after safe command", brcmnand_nokia_read_op(&op), false);

	puts("PASS: Nokia NAND operation-filter tests");
	puts("This does not test the MTD, controller, DMA or hardware write paths.");
	return 0;
}
EOF

cc -std=c99 -Wall -Wextra -Werror -pedantic -I "$workdir" \
	"$workdir/test.c" -o "$workdir/test"
"$workdir/test"
