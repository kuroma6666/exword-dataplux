// SPDX-License-Identifier: GPL-2.0-only
/*
 * CASIO EX-word DP10 touch panel registration (experimental, opt-in
 * only: CONFIG_SH_DP10_TOUCH, default n).
 *
 * This file only registers devices; the I2C bus and the touch
 * converter are driven by the upstream i2c-sh_mobile and bu21029_ts
 * drivers (the latter with linux/patches/0007). The kernel driver path
 * has not been run on a real device yet.
 *
 * Read from user space on the XD-JTY6030 (2026-12-27):
 *  - I2C block at 0xa4470000 (SH7724 IIC0 layout), module already
 *    running (MSTPCR1 = 0) as the firmware left it.
 *  - The converter answers at 0x40 (0x48 does not). It behaves like a
 *    ROHM BU21029 but reports HW ID 0x0249; the part is not identified.
 *  - INTREQ00 bit 7 (IRQ0) is 1 exactly while the pen is down. PG0 is
 *    not needed and is not read.
 *  - The converter's X is the screen's vertical axis and its Y the
 *    horizontal one, neither inverted.
 * Not tried on the XD-Y6500.
 *
 * Pin functions are not set up: SCL, SDA and IRQ0 are used as the
 * firmware left them.
 */
#include <linux/i2c.h>
#include <linux/init.h>
#include <linux/interrupt.h>
#include <linux/kernel.h>
#include <linux/platform_device.h>
#include <linux/property.h>
#include <linux/sh_intc.h>

/*
 * min/size are in the converter's own axes (before the swap) and are
 * the raw values at the screen edges, from a 5-point calibration of one
 * unit (528x320 panel; rms error 2.4 pixels):
 *	screen x = 0.15346 * raw Y - 28.17
 *	screen y = 0.09043 * raw X - 26.58
 * size is the upper edge value + 1. Events are not clamped to this
 * range, so user space has to clamp when it maps them to pixels.
 *
 * rohm,x-plate-ohms is a placeholder (the plate resistance is unknown);
 * it only scales the reported pressure and the driver's rejection of
 * samples above max pressure. There is no vdd supply and no reset GPIO.
 */
static const struct property_entry dp10_touch_props[] = {
	PROPERTY_ENTRY_U32("rohm,x-plate-ohms", 180),
	PROPERTY_ENTRY_BOOL("rohm,keep-firmware-config"),
	PROPERTY_ENTRY_U32("touchscreen-min-x", 294),
	PROPERTY_ENTRY_U32("touchscreen-size-x", 3823),
	PROPERTY_ENTRY_U32("touchscreen-min-y", 184),
	PROPERTY_ENTRY_U32("touchscreen-size-y", 3619),
	PROPERTY_ENTRY_BOOL("touchscreen-swapped-x-y"),
	{ }
};

static const struct software_node dp10_touch_node = {
	.properties = dp10_touch_props,
};

static struct i2c_board_info dp10_touch_i2c_clients = {
	I2C_BOARD_INFO("bu21029", 0x40),
	.swnode		= &dp10_touch_node,
	.irq		= evt2irq(0x600),	/* IRQ0 */
};

/* SH7724 IIC0 layout; transfers and interrupts worked on the XD-JTY6030. */
static struct resource dp10_iic0_resources[] = {
	{
		.name	= "IIC0",
		.start	= 0x04470000,
		.end	= 0x04470018 - 1,
		.flags	= IORESOURCE_MEM,
	}, {
		.start	= evt2irq(0xe00),
		.end	= evt2irq(0xe60),
		.flags	= IORESOURCE_IRQ,
	},
};

static struct platform_device dp10_iic0_device = {
	.name		= "i2c-sh_mobile",
	.id		= 0,	/* "i2c-sh_mobile.0" clock lookup */
	.num_resources	= ARRAY_SIZE(dp10_iic0_resources),
	.resource	= dp10_iic0_resources,
};

static int __init dp10_touch_init(void)
{
	int ret;

	pr_warn("DP10 touch: experimental\n");

	ret = i2c_register_board_info(0, &dp10_touch_i2c_clients, 1);
	if (ret)
		return ret;

	/* The pen line is used as a low-level interrupt. */
	ret = irq_set_irq_type(evt2irq(0x600), IRQ_TYPE_LEVEL_LOW);
	if (ret)
		pr_warn("DP10 touch: irq_set_irq_type(IRQ0) failed (%d)\n",
			ret);

	return platform_device_register(&dp10_iic0_device);
}
device_initcall(dp10_touch_init);
