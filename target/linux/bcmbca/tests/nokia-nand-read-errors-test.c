// SPDX-License-Identifier: GPL-2.0-only
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>

typedef uint8_t u8;
typedef uint32_t u32;
typedef uint64_t u64;

#define FC_SHIFT 9U
#define FC_BYTES 512U
#define FC_WORDS (FC_BYTES / sizeof(u32))
#define CMD_PAGE_READ 1
#define likely(x) (x)
#define max(a, b) ((a) > (b) ? (a) : (b))
#define dev_dbg(...) ((void)0)
#define dev_err(...) ((void)0)
#define pr_err(...) ((void)0)
#define __init
#define loff_t long long

struct mtd_info {
	unsigned int writesize, oobsize, bitflip_threshold;
	struct {
		unsigned int corrected, failed;
	} ecc_stats;
};

struct brcmnand_host;
struct brcmnand_controller {
	void *dev, *soc, *nand_fc;
	int nand_version;
	int (*dma_trans)(struct brcmnand_host *, u64, u32 *, u8 *,
			 u32, u8);
};

struct brcmnand_host {
	struct brcmnand_controller *ctrl;
	struct {
		int sector_size_1k;
	} hwcfg;
};

struct nand_chip {
	struct brcmnand_host *host;
	struct mtd_info *mtd;
	unsigned int page_shift;
	u8 *oob_poi;
};

static bool is_nokia, ecc_enabled;
static bool auto_attach_reached;
static int wait_status[4], wait_calls, data_reads, dma_calls;
static int ecc_changes, verify_result;
static u64 uncorrectable_addr, correctable_addr;

static struct brcmnand_host *nand_get_controller_data(struct nand_chip *chip)
{
	return chip->host;
}

static struct mtd_info *nand_to_mtd(struct nand_chip *chip)
{
	return chip->mtd;
}

static bool of_machine_is_compatible(const char *compatible)
{
	return is_nokia && !strcmp(compatible, "nokia,ha140wb");
}

static void brcmnand_clear_ecc_addr(struct brcmnand_controller *ctrl)
{
	(void)ctrl;
}

static unsigned int brcmnand_corr_total(struct brcmnand_controller *ctrl)
{
	(void)ctrl;
	return 0;
}

static void brcmnand_set_cmd_addr(struct mtd_info *mtd, u64 addr)
{
	(void)mtd;
	(void)addr;
}

static void brcmnand_send_cmd(struct brcmnand_host *host, int cmd)
{
	(void)host;
	(void)cmd;
}

static int brcmnand_waitfunc(struct nand_chip *chip)
{
	(void)chip;
	if (wait_calls >= 4) {
		fputs("FAIL: unexpected command count\n", stderr);
		exit(1);
	}
	return wait_status[wait_calls++];
}

static void brcmnand_soc_data_bus_prepare(void *soc, bool prepare)
{
	(void)soc;
	(void)prepare;
}

static void brcmnand_soc_data_bus_unprepare(void *soc, bool prepare)
{
	(void)soc;
	(void)prepare;
}

static void brcmnand_read_data_bus(struct brcmnand_controller *ctrl,
				    void *fc, u32 *buf, unsigned int words)
{
	(void)ctrl;
	(void)fc;
	memset(buf, 0, words * sizeof(*buf));
	data_reads++;
}

static unsigned int read_oob_from_regs(struct brcmnand_controller *ctrl,
				       int sector, u8 *oob,
				       unsigned int size, int sector_1k)
{
	(void)ctrl;
	(void)sector;
	(void)oob;
	(void)sector_1k;
	return size;
}

static u64 brcmnand_get_uncorrecc_addr(struct brcmnand_controller *ctrl)
{
	(void)ctrl;
	return uncorrectable_addr;
}

static u64 brcmnand_get_correcc_addr(struct brcmnand_controller *ctrl)
{
	(void)ctrl;
	return correctable_addr;
}

static bool has_edu(struct brcmnand_controller *ctrl)
{
	(void)ctrl;
	return false;
}

static bool flash_dma_buf_ok(u32 *buf)
{
	return buf != NULL;
}

static bool mtd_is_eccerr(int err)
{
	return err == -EBADMSG;
}

static bool mtd_is_bitflip(int err)
{
	return err == -EUCLEAN;
}

static bool mtd_is_bitflip_or_eccerr(int err)
{
	return mtd_is_bitflip(err) || mtd_is_eccerr(err);
}

static int brcmstb_nand_verify_erased_page(struct mtd_info *mtd,
					   struct nand_chip *chip,
					   void *buf, u64 addr)
{
	(void)mtd;
	(void)chip;
	(void)buf;
	(void)addr;
	return verify_result;
}

static void brcmnand_set_ecc_enabled(struct brcmnand_host *host, int enabled)
{
	(void)host;
	ecc_enabled = enabled;
	ecc_changes++;
}

static int mock_dma(struct brcmnand_host *host, u64 addr, u32 *buf,
		    u8 *oob, u32 len, u8 cmd)
{
	(void)host;
	(void)addr;
	(void)buf;
	(void)oob;
	(void)len;
	(void)cmd;
	dma_calls++;
	return 0;
}

#include "pio.inc"
#include "read.inc"
#include "oob.inc"

struct ubi_device;
struct device_node;

#include "ubi-attach.inc"
#include "ubi-auto.inc"

static void check(const char *name, bool condition)
{
	if (!condition) {
		fprintf(stderr, "FAIL: %s\n", name);
		exit(1);
	}
}

static void reset_test(void)
{
	is_nokia = true;
	ecc_enabled = true;
	memset(wait_status, 0, sizeof(wait_status));
	wait_calls = 0;
	data_reads = 0;
	dma_calls = 0;
	ecc_changes = 0;
	verify_result = -EBADMSG;
	auto_attach_reached = false;
	uncorrectable_addr = 0;
	correctable_addr = 0;
}

int main(void)
{
	struct mtd_info mtd = {
		.writesize = 512,
		.oobsize = 16,
		.bitflip_threshold = 1,
	};
	struct brcmnand_controller ctrl = {
		.nand_version = 0x0702,
		.dma_trans = mock_dma,
	};
	struct brcmnand_host host = { .ctrl = &ctrl };
	u8 oob[16] = { 0 };
	struct nand_chip chip = {
		.host = &host,
		.mtd = &mtd,
		.page_shift = 9,
		.oob_poi = oob,
	};
	u32 buf[2 * FC_WORDS];
	int ret;

	reset_test();
	wait_status[0] = -ETIMEDOUT;
	ret = brcmnand_read(&mtd, &chip, 0, 1, buf, NULL);
	check("PIO timeout propagates", ret == -ETIMEDOUT);
	check("timeout does not read data", data_reads == 0);
	check("Nokia does not use DMA", dma_calls == 0);

	reset_test();
	wait_status[0] = 0x40;
	ret = brcmnand_read(&mtd, &chip, 0, 1, buf, NULL);
	check("successful PIO read", ret == 0 && data_reads == 1 && dma_calls == 0);

	reset_test();
	wait_status[0] = 0x40;
	wait_status[1] = -ETIMEDOUT;
	ret = brcmnand_read(&mtd, &chip, 0, 2, buf, NULL);
	check("later PIO timeout propagates", ret == -ETIMEDOUT && data_reads == 1);

	reset_test();
	wait_status[0] = -ETIMEDOUT;
	ret = brcmnand_read_oob_raw(&chip, 0);
	check("raw OOB timeout propagates", ret == -ETIMEDOUT);
	check("raw OOB restores ECC", ecc_enabled && ecc_changes == 2);

	reset_test();
	is_nokia = false;
	ret = brcmnand_read(&mtd, &chip, 0, 1, buf, NULL);
	check("other boards retain DMA", ret == 0 && dma_calls == 1 && wait_calls == 0);

	reset_test();
	correctable_addr = 1;
	ret = brcmnand_read(&mtd, &chip, 0, 1, buf, NULL);
	check("corrected ECC remains reported", ret == 1 && mtd.ecc_stats.corrected == 1);

	reset_test();
	uncorrectable_addr = 1;
	ret = brcmnand_read(&mtd, &chip, 0, 1, buf, NULL);
	check("uncorrectable ECC remains counted", ret == 0 && mtd.ecc_stats.failed == 1);

	reset_test();
	ctrl.nand_version = 0x0701;
	uncorrectable_addr = 1;
	verify_result = -ETIMEDOUT;
	ret = brcmnand_read(&mtd, &chip, 0, 1, buf, NULL);
	check("erased-page verification timeout propagates", ret == -ETIMEDOUT);
	ctrl.nand_version = 0x0702;

	reset_test();
	ret = ubi_attach_mtd_dev(&mtd, 0, 0, 0, false, false);
	check("Nokia UBI attachment blocked", ret == -EROFS);
	ubi_auto_attach();
	check("Nokia UBI auto-attach returns before scanning", !auto_attach_reached);

	reset_test();
	is_nokia = false;
	ret = ubi_attach_mtd_dev(&mtd, 0, 0, 0, false, false);
	check("other boards pass the UBI guard", ret == 123);
	ubi_auto_attach();
	check("other boards retain UBI auto-attach", auto_attach_reached);

	puts("PASS: Nokia NAND read-error and UBI guard tests");
	puts("These mocked tests do not access or validate NAND or UBI hardware.");
	return 0;
}
