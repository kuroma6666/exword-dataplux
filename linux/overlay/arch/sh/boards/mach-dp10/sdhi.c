// SPDX-License-Identifier: GPL-2.0-only
/*
 * Experimental, opt-in only (CONFIG_SH_DP10_SDHI, default off): the microSD
 * host, for the upstream renesas_sdhi/tmio driver in PIO mode.
 *
 * Confirmed on the XD-JTY6030 from user space (docs/linux/linux-hw-notes.md,
 * SD section): the host sits at physical 0x04d00000, its 16-bit registers are
 * 4 bytes apart (bus_shift 1, chosen by the driver from the resource size),
 * its version register reads 0xcb0d, and MSTPCR2 bit16 is its module stop.
 * With a card inserted the card detect bit of the status register stays 0,
 * so the slot is declared non-removable.
 *
 * The interrupt source is unknown, so a virtual interrupt stands in for it:
 * a timer reads the status registers every tick and, while events arrive,
 * keeps polling for up to DP10_SDHI_BUSY_US so that a transfer is not held
 * to one event per tick (HZ=100). Only the bits the driver has unmasked
 * count as events: those are the bits its handler acknowledges, so an
 * event cannot stay pending after it has been dispatched.
 */
#include <linux/delay.h>
#include <linux/init.h>
#include <linux/io.h>
#include <linux/irq.h>
#include <linux/kernel.h>
#include <linux/mmc/host.h>
#include <linux/platform_data/tmio.h>
#include <linux/platform_device.h>
#include <linux/timer.h>

#define DP10_SDHI_PHYS		0x04d00000
#define DP10_SDHI_SIZE		0x200
#define DP10_SDHI_INFO1		0x38
#define DP10_SDHI_INFO2		0x3c
#define DP10_SDHI_INFO1_MASK	0x40
#define DP10_SDHI_INFO2_MASK	0x44
/* RESP_END and DATA_END in INFO1; errors, RXRDY, TXRQ and ILL_ACCESS in INFO2. */
#define DP10_SDHI_INFO1_EVENTS	0x0005
#define DP10_SDHI_INFO2_EVENTS	0x837f
#define DP10_SDHI_BUSY_US	2000
#define DP10_SDHI_POLL_STEP_US	10
/* Upper bound on the time spent in one timer callback. */
#define DP10_SDHI_SLICE_US	8000

#define DP10_MSTPCR2		0xa4150038
#define DP10_MSTPCR2_SDHI	BIT(16)

static void __iomem *dp10_sdhi_regs;
static unsigned int dp10_sdhi_virq;
static struct timer_list dp10_sdhi_timer;

static struct tmio_mmc_data dp10_sdhi_data = {
	.capabilities	= MMC_CAP_NONREMOVABLE,
	.capabilities2	= MMC_CAP2_NO_SDIO | MMC_CAP2_NO_MMC,
	.ocr_mask	= MMC_VDD_32_33 | MMC_VDD_33_34,
};

static struct resource dp10_sdhi_resources[] = {
	DEFINE_RES_MEM(DP10_SDHI_PHYS, DP10_SDHI_SIZE),
	DEFINE_RES_IRQ(0),
};

static struct platform_device dp10_sdhi_device = {
	.name		= "sh_mobile_sdhi",
	.id		= 0,
	.num_resources	= ARRAY_SIZE(dp10_sdhi_resources),
	.resource	= dp10_sdhi_resources,
	.dev		= {
		.platform_data = &dp10_sdhi_data,
	},
};

static u32 dp10_sdhi_events(void)
{
	u16 info1 = ioread16(dp10_sdhi_regs + DP10_SDHI_INFO1) &
		    ~ioread16(dp10_sdhi_regs + DP10_SDHI_INFO1_MASK);
	u16 info2 = ioread16(dp10_sdhi_regs + DP10_SDHI_INFO2) &
		    ~ioread16(dp10_sdhi_regs + DP10_SDHI_INFO2_MASK);

	return (info1 & DP10_SDHI_INFO1_EVENTS) | (info2 & DP10_SDHI_INFO2_EVENTS) << 16;
}

static void dp10_sdhi_poll(struct timer_list *unused)
{
	unsigned int idle_us = 0, spent_us = 0;
	bool active = false;

	while (spent_us < DP10_SDHI_SLICE_US) {
		if (dp10_sdhi_events()) {
			generic_handle_irq_safe(dp10_sdhi_virq);
			active = true;
			idle_us = 0;
			spent_us += DP10_SDHI_POLL_STEP_US;
			continue;
		}
		if (!active || idle_us >= DP10_SDHI_BUSY_US)
			break;
		udelay(DP10_SDHI_POLL_STEP_US);
		idle_us += DP10_SDHI_POLL_STEP_US;
		spent_us += DP10_SDHI_POLL_STEP_US;
	}
	mod_timer(&dp10_sdhi_timer, jiffies + 1);
}

static int __init dp10_sdhi_init(void)
{
	int virq;

	dp10_sdhi_regs = ioremap(DP10_SDHI_PHYS, DP10_SDHI_SIZE);
	if (!dp10_sdhi_regs)
		return -ENOMEM;

	virq = irq_alloc_desc(0);
	if (virq < 0) {
		iounmap(dp10_sdhi_regs);
		return virq;
	}
	dp10_sdhi_virq = virq;
	irq_set_chip_and_handler(virq, &dummy_irq_chip, handle_simple_irq);
	dp10_sdhi_resources[1].start = virq;
	dp10_sdhi_resources[1].end = virq;

	__raw_writel(__raw_readl(DP10_MSTPCR2) & ~DP10_MSTPCR2_SDHI, DP10_MSTPCR2);

	timer_setup(&dp10_sdhi_timer, dp10_sdhi_poll, 0);
	mod_timer(&dp10_sdhi_timer, jiffies + 1);

	pr_info("DP10 SDHI: experimental, polled (virtual IRQ %d)\n", virq);
	return platform_device_register(&dp10_sdhi_device);
}
device_initcall(dp10_sdhi_init);
