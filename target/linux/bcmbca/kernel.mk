# SPDX-License-Identifier: GPL-2.0-only

ifeq ($(SUBTARGET),cortexa7_swfpe)
ifeq ($(BCMBCA_INITRAMFS_EARLYCON),1)
ifeq ($(CONFIG_TARGET_ROOTFS_INITRAMFS_SEPARATE),y)
$(error BCMBCA_INITRAMFS_EARLYCON requires an embedded initramfs)
endif
endif
# RAM bring-up must not automatically attach or alter the vendor UBI.
define Kernel/Configure/Initramfs
	$(call Kernel/SetInitramfs,$(1),$(2)); \
	$(SED) 's/^CONFIG_CMDLINE=.*/CONFIG_CMDLINE="console=ttyS0,115200$(if $(filter 1,$(BCMBCA_INITRAMFS_EARLYCON)), earlycon)"/' $(2)/.config
endef
endif
