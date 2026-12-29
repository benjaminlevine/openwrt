#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
set -eu

if [ "$#" -ne 1 ]; then
	echo "Usage: sh $0 <prepared-linux-source-directory>" >&2
	exit 2
fi

driver=$1/drivers/mtd/nand/raw/brcmnand/brcmnand.c
ubi=$1/drivers/mtd/ubi/build.c
test_source=$(dirname "$0")/nokia-nand-read-errors-test.c
if [ ! -f "$driver" ] || [ ! -f "$ubi" ] || [ ! -f "$test_source" ]; then
	echo "Prepared NAND/UBI source or test source not found" >&2
	exit 2
fi

workdir=$(mktemp -d)
trap 'rm -f "$workdir/pio.inc" "$workdir/read.inc" "$workdir/oob.inc" "$workdir/ubi-attach.inc" "$workdir/ubi-auto.inc" "$workdir/test"; rmdir "$workdir"' 0
trap 'exit 1' HUP INT TERM

extract_function() {
	awk -v name="$1" '
		$0 ~ "^static int " name "\\(" { found++; copy = 1 }
		copy { print }
		copy && /^}$/ { copy = 0; closed++ }
		END {
			if (found != 1 || closed != 1) {
				print "Expected exactly one complete " name > "/dev/stderr"
				exit 1
			}
		}
	' "$driver" > "$2"
}

extract_function brcmnand_read_by_pio "$workdir/pio.inc"
extract_function brcmnand_read "$workdir/read.inc"
extract_function brcmnand_read_oob_raw "$workdir/oob.inc"

awk '
	/^int ubi_attach_mtd_dev\(/ { found++; copy = 1 }
	copy && /^\tif \(max_beb_per1024/ {
		print "\treturn 123;\n}"
		copy = 0
		closed++
	}
	copy { print }
	END {
		if (found != 1 || closed != 1) {
			print "Expected exactly one UBI attach prefix" > "/dev/stderr"
			exit 1
		}
	}
' "$ubi" > "$workdir/ubi-attach.inc"

awk '
	/^static void __init ubi_auto_attach\(void\)/ { found++; copy = 1 }
	copy && /^\t\/\* try attaching mtd device/ {
		print "\tauto_attach_reached = true;\n}"
		copy = 0
		closed++
	}
	copy { print }
	END {
		if (found != 1 || closed != 1) {
			print "Expected exactly one UBI auto-attach prefix" > "/dev/stderr"
			exit 1
		}
	}
' "$ubi" > "$workdir/ubi-auto.inc"

cc -std=c99 -Wall -Wextra -Werror -Wno-sign-compare \
	-Wno-unused-parameter -Wno-unused-variable -pedantic \
	-I "$workdir" "$test_source" -o "$workdir/test"
"$workdir/test"
