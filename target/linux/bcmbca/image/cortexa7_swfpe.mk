# SPDX-License-Identifier: GPL-2.0-only

define Device/bcm6846
  SOC := bcm6846
  DEVICE_DTS_DIR := $(DTS_DIR)/broadcom
  KERNEL_NAME := zImage
  KERNEL := kernel-bin | append-dtb | bcm6846-boot-bundle
  KERNEL_INITRAMFS := kernel-bin | append-dtb
  KERNEL_INITRAMFS_SUFFIX := -zImage
  KERNEL_DEPENDS = $$(CFE_RAM_FILE) $(CFE_IMAGE)
  # Needs the vendor cferam.000, which buildbots don't have
  DEFAULT := n
  FILESYSTEMS := ubifs
  IMAGES := sysupgrade.bin
  IMAGE/sysupgrade.bin := sysupgrade-tar | append-metadata
endef

define Device/genexis_xg6846b
  $(Device/bcm6846)
  DEVICE_VENDOR := Genexis
  DEVICE_MODEL := XG6846B
  # 2012 PEBs less the kernel reservation and UBI/metadata overhead.
  # This is an upper bound; mkfs.ubifs produces a compact, growing filesystem.
  MKUBIFS_OPTS := -m 2048 -e 126976 -c 1880
  IMAGES += factory.y3
  IMAGE/factory.y3 := genexis-y3 PANTHER
endef
TARGET_DEVICES += genexis_xg6846b

define Device/nokia_ha140wb
  SOC := bcm6846
  DEVICE_VENDOR := Nokia
  DEVICE_MODEL := HA-140W-B
  DEVICE_DTS_DIR := ../dts
  # RAM-only bring-up; no flash image or vendor CFE RAM file.
  KERNEL_NAME := zImage
  KERNEL_INITRAMFS := kernel-bin | append-dtb
  KERNEL_INITRAMFS_SUFFIX := -zImage
  KERNEL_DEPENDS = $$(wildcard ../dts/$$(DEVICE_DTS).dts)
  DEFAULT := n
endef
TARGET_DEVICES += nokia_ha140wb

define Device/nokia_ha140wb_nand_diag
  $(Device/nokia_ha140wb)
  DEVICE_VARIANT := Experimental NAND diagnostics
  KERNEL_DEPENDS = $$(wildcard ../dts/bcm6846-nokia-ha140wb.dts ../dts/$$(DEVICE_DTS).dts)
endef
TARGET_DEVICES += nokia_ha140wb_nand_diag

define Device/nokia_ha140wb_pcie_diag
  $(Device/nokia_ha140wb)
  DEVICE_VARIANT := Experimental PCIe power diagnostics
  KERNEL_DEPENDS = $$(wildcard ../dts/bcm6846-nokia-ha140wb.dts ../dts/$$(DEVICE_DTS).dts)
endef
TARGET_DEVICES += nokia_ha140wb_pcie_diag

define Device/nokia_ha140wb_pcie0_power_diag
  $(Device/nokia_ha140wb)
  DEVICE_VARIANT := Experimental PCIe 0 power-on diagnostics
  KERNEL_DEPENDS = $$(wildcard ../dts/bcm6846-nokia-ha140wb.dts ../dts/bcm6846-nokia-ha140wb-pcie-diag.dts ../dts/$$(DEVICE_DTS).dts)
endef
TARGET_DEVICES += nokia_ha140wb_pcie0_power_diag

define Device/nokia_ha140wb_pcie0_regs_diag
  $(Device/nokia_ha140wb)
  DEVICE_VARIANT := Experimental PCIe 0 register diagnostics
  KERNEL_DEPENDS = $$(wildcard ../dts/bcm6846-nokia-ha140wb.dts ../dts/bcm6846-nokia-ha140wb-pcie-diag.dts ../dts/bcm6846-nokia-ha140wb-pcie0-power-diag.dts ../dts/$$(DEVICE_DTS).dts)
endef
TARGET_DEVICES += nokia_ha140wb_pcie0_regs_diag
