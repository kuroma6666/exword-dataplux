// SPDX-License-Identifier: GPL-2.0-only
#include <linux/init.h>
#include <linux/kernel.h>
#include <linux/memblock.h>
#ifdef CONFIG_SH_DP10_USB_ETH
#include <linux/delay.h>
#include <linux/io.h>
#include <linux/platform_device.h>
#include <linux/sh_intc.h>
#include <linux/usb/r8a66597.h>
#endif
#include <asm/machvec.h>
#include "dp10.h"

#ifdef CONFIG_SH_DP10_USB_ETH
/*
 * Experimental, opt-in only (CONFIG_SH_DP10_USB_ETH, default off): with
 * the option off this device is not registered and no USB register is
 * touched.
 *
 * USB function controller at 0xa4d80000 (P2), INTEVT 0xa20, the SH7724
 * USB0 assignment that arch/sh/boards/mach-kfr2r09 registers as an
 * r8a66597_udc gadget. On the XD-JTY6030 (CY762) the micro-USB connector
 * reaches this channel: CDC ECM ran at high speed with real interrupts
 * (2026-12-27). Not tried on the XD-Y6500. The firmware leaves the block
 * stopped, so dp10_usb_init() first repeats its start sequence. The
 * r8a66597_udc driver needs linux/patches/0003 (big-endian FIFO) and 0004
 * (the extra +0xc2 write); g_ether (CDC ECM) runs on top. PIO only: no
 * DMA channel assignment is known, so sudmac stays off.
 */
static struct r8a66597_platdata dp10_usb_data = {
	.on_chip	= 1,
	.endian		= 1,	/* big-endian FIFO ports */
};

static struct resource dp10_usb_resources[] = {
	{
		.name	= "USB",
		.start	= 0x04d80000,
		.end	= 0x04d800ff,
		.flags	= IORESOURCE_MEM,
	}, {
		.start	= evt2irq(0xa20),
		.end	= evt2irq(0xa20),
		.flags	= IORESOURCE_IRQ,
	},
};

static struct platform_device dp10_usb_device = {
	.name		= "r8a66597_udc",
	.id		= 0,
	.num_resources	= ARRAY_SIZE(dp10_usb_resources),
	.resource	= dp10_usb_resources,
	.dev		= {
		.platform_data = &dp10_usb_data,
	},
};

#define DP10_USBCLKCR	((void __iomem *)0xa4150014UL)
#define DP10_USBCLKCR_STOP	BIT(8)
#define DP10_MSTPCR2	((void __iomem *)0xa4150038UL)
#define DP10_MSTPCR2_USB0	BIT(20)
#define DP10_UPONCR	((void __iomem *)0xa40501d4UL)
#define DP10_UPONCR_ON	0x0600	/* the value mach-kfr2r09 writes */
#define DP10_MSELCRB	((void __iomem *)0xa4050182UL)
#define DP10_MSELCRB_USB_MASK	0x00c0
#define DP10_USB_RESET	((void __iomem *)0xa415002cUL)

/*
 * The firmware stop path sets USBCLKCR bit 8 and MSTPCR2 bit 20, writes
 * 0 to UPONCR and sets MSELCRB bit 6. Its start path undoes these in the
 * order below and then pulses 0xa415002c (1, wait, 0). The meaning of
 * MSELCRB bits 6-7 and of 0xa415002c is not documented; without them the
 * controller never raised an interrupt.
 */
static void __init dp10_usb_power_on(void)
{
	__raw_writel(__raw_readl(DP10_USBCLKCR) & ~DP10_USBCLKCR_STOP, DP10_USBCLKCR);
	udelay(100);
	__raw_writel(__raw_readl(DP10_MSTPCR2) & ~DP10_MSTPCR2_USB0, DP10_MSTPCR2);
	udelay(100);
	__raw_writew(DP10_UPONCR_ON, DP10_UPONCR);
	mdelay(20);
	__raw_writew(__raw_readw(DP10_MSELCRB) & ~DP10_MSELCRB_USB_MASK, DP10_MSELCRB);
	__raw_writel(1, DP10_USB_RESET);
	mdelay(10);
	__raw_writel(0, DP10_USB_RESET);
}

static int __init dp10_usb_init(void)
{
	dp10_usb_power_on();
	return platform_device_register(&dp10_usb_device);
}
device_initcall(dp10_usb_init);
#endif /* CONFIG_SH_DP10_USB_ETH */

static void __init dp10_setup(char **cmdline_p)
{
	dp10_early_console_init();
	pr_info("CASIO EX-word DP10 board support (boot protocol v1)\n");
}

static void __init dp10_mem_reserve(void)
{
	memblock_reserve(DP10_VRAM_PHYS, DP10_VRAM_RESERVE);
}

static int __init dp10_clk_init(void)
{
	dp10_timer_init();
	return 0;
}

static struct sh_machine_vector mv_dp10 __initmv = {
	.mv_name	= "CASIO DP10",
	.mv_setup	= dp10_setup,
	.mv_mem_reserve	= dp10_mem_reserve,
	.mv_clk_init	= dp10_clk_init,
};
