// SPDX-License-Identifier: GPL-2.0-only
/*
 * CASIO EX-word DP10 clocks. The CPG is never written: the clock tree is left as the
 * firmware set it. Only a fixed "cpu_clk" is registered, because arch/sh derives
 * loops_per_jiffy (udelay/mdelay) from it. The experimental CONFIG_SH_DP10_USB_ETH (default
 * off) adds a placeholder "usb0" clock, CONFIG_SH_DP10_SDHI (default off) a placeholder
 * SDHI clock, and CONFIG_SH_DP10_TOUCH (default off) a placeholder I2C clock.
 *
 * The CPU frequency is not decoded yet, so 100 MHz is only a placeholder. The SoC family goes
 * up to 533 MHz (docs/spec/soc-identification.md). If this machine runs faster than 100 MHz,
 * loops_per_jiffy is too small and udelay() returns early, so a delay is not guaranteed to
 * be long enough.
 */
#include <linux/init.h>
#include <linux/clk.h>
#include <linux/clkdev.h>
#include <asm/clock.h>

#define DP10_CPU_CLK_HZ_PLACEHOLDER	100000000UL

static struct clk dp10_cpu_clk = {
	.rate = DP10_CPU_CLK_HZ_PLACEHOLDER,
};

#ifdef CONFIG_SH_DP10_USB_ETH
/*
 * USB function clock, only for the experimental opt-in USB gadget
 * (CONFIG_SH_DP10_USB_ETH). r8a66597_udc looks up "usb0" for an on-chip
 * controller and refuses to probe without it. The rate is a placeholder
 * like the CPU one: the CPG is left as the firmware set it, so whether
 * the USB clock is actually running on the real device is unconfirmed.
 * Registering this clock writes no hardware register.
 */
#define DP10_USB_CLK_HZ_PLACEHOLDER	48000000UL

static struct clk dp10_usb_clk = {
	.rate = DP10_USB_CLK_HZ_PLACEHOLDER,
};
#endif

#ifdef CONFIG_SH_DP10_SDHI
/*
 * SDHI input clock, a placeholder like the CPU one. The firmware starts the
 * card with CLK_CTL divider 0x20 (1/128) and reads with 0x100 (1/2); if its
 * start clock is the usual 400 kHz, the input is about 51 MHz. If the input
 * is faster than this value, the card clock is faster by the same ratio.
 */
#define DP10_SDHI_CLK_HZ_PLACEHOLDER	50000000UL

static struct clk dp10_sdhi_clk = {
	.rate = DP10_SDHI_CLK_HZ_PLACEHOLDER,
};
#endif

#ifdef CONFIG_SH_DP10_TOUCH
/*
 * I2C (IIC0) input clock for the experimental touch support. The
 * peripheral clock is not decoded either (the CPG is left as the
 * firmware set it), so this is a placeholder rate: i2c-sh_mobile
 * derives its ICCL/ICCH timing counts from it, so if the real
 * input frequency differs, the actual bus speed differs from the
 * 100 kHz the driver intends. The value is chosen so the timing
 * counts stay in the range the driver accepts.
 *
 * The clock has no ops, so enabling it does not release the module
 * stop, as the SH7724 MSTPCR1 bit 9 clock does. The firmware leaves
 * the IIC0 module running (MSTPCR1 = 0 on the XD-JTY6030). The
 * firmware uses ICCL = 0x25 and ICCH = 0x19, far smaller than the
 * counts computed from this rate, so the bus is expected to run
 * slower than the firmware's.
 */
#define DP10_I2C_CLK_HZ_PLACEHOLDER	50000000UL

static struct clk dp10_i2c_clk = {
	.rate = DP10_I2C_CLK_HZ_PLACEHOLDER,
};
#endif

static struct clk_lookup lookups[] = {
	CLKDEV_CON_ID("cpu_clk", &dp10_cpu_clk),
#ifdef CONFIG_SH_DP10_USB_ETH
	CLKDEV_CON_ID("usb0", &dp10_usb_clk),
#endif
#ifdef CONFIG_SH_DP10_SDHI
	CLKDEV_DEV_ID("sh_mobile_sdhi.0", &dp10_sdhi_clk),
#endif
#ifdef CONFIG_SH_DP10_TOUCH
	CLKDEV_DEV_ID("i2c-sh_mobile.0", &dp10_i2c_clk),
#endif
};

int __init arch_clk_init(void)
{
	int ret = clk_register(&dp10_cpu_clk);

	if (ret)
		return ret;
#ifdef CONFIG_SH_DP10_USB_ETH
	ret = clk_register(&dp10_usb_clk);
	if (ret)
		return ret;
#endif
#ifdef CONFIG_SH_DP10_SDHI
	ret = clk_register(&dp10_sdhi_clk);
	if (ret)
		return ret;
#endif
#ifdef CONFIG_SH_DP10_TOUCH
	ret = clk_register(&dp10_i2c_clk);
	if (ret)
		return ret;
#endif
	clkdev_add_table(lookups, ARRAY_SIZE(lookups));
	return 0;
}
