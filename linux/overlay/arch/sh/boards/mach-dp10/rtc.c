// SPDX-License-Identifier: GPL-2.0-only
/*
 * CASIO EX-word DP10 on-chip RTC, read only. Experimental (CONFIG_SH_DP10_RTC,
 * default off) and not verified on real hardware.
 *
 * The firmware owns this clock, so no register is ever written: there is no
 * set_time, no alarm and no interrupt. RCR1.CF can only be used by clearing
 * it, so a read torn by a carry is detected by taking two identical snapshots
 * instead. The registers are 2 bytes apart, which is why rtc-sh, with its
 * 4-byte spacing for this CPU type, is not used. See
 * docs/linux/linux-hw-notes.md.
 */
#include <linux/bcd.h>
#include <linux/init.h>
#include <linux/io.h>
#include <linux/platform_device.h>
#include <linux/rtc.h>
#include <linux/string.h>

#define RSECCNT		0x02
#define RMINCNT		0x04
#define RHRCNT		0x06
#define RDAYCNT		0x0a
#define RMONCNT		0x0c
#define RYRCNT		0x0e	/* 16 bit, century in the upper byte */
#define RCR2		0x1e
#define RCR2_RTCEN	0x08
#define RCR2_START	0x01
#define DP10_RTC_TRIES	10

struct dp10_rtc_regs {
	u16 year;
	u8 mon, day, hour, min, sec;
};

static void dp10_rtc_snapshot(void __iomem *base, struct dp10_rtc_regs *r)
{
	memset(r, 0, sizeof(*r));
	r->sec = __raw_readb(base + RSECCNT);
	r->min = __raw_readb(base + RMINCNT);
	r->hour = __raw_readb(base + RHRCNT);
	r->day = __raw_readb(base + RDAYCNT);
	r->mon = __raw_readb(base + RMONCNT);
	r->year = __raw_readw(base + RYRCNT);
}

static int dp10_rtc_read_time(struct device *dev, struct rtc_time *tm)
{
	void __iomem *base = dev_get_drvdata(dev);
	struct dp10_rtc_regs a, b;
	u8 need = RCR2_RTCEN | RCR2_START;
	int i;

	if ((__raw_readb(base + RCR2) & need) != need)
		return -EINVAL;

	dp10_rtc_snapshot(base, &b);
	for (i = 0; i < DP10_RTC_TRIES; i++) {
		a = b;
		dp10_rtc_snapshot(base, &b);
		if (!memcmp(&a, &b, sizeof(a)))
			break;
	}
	if (i == DP10_RTC_TRIES)
		return -EIO;

	tm->tm_sec = bcd2bin(b.sec);
	tm->tm_min = bcd2bin(b.min);
	tm->tm_hour = bcd2bin(b.hour);
	tm->tm_mday = bcd2bin(b.day);
	tm->tm_mon = bcd2bin(b.mon) - 1;
	tm->tm_year = bcd2bin(b.year >> 8) * 100 + bcd2bin(b.year & 0xff) - 1900;

	/* the core rejects out-of-range values with rtc_valid_tm() */
	return 0;
}

static const struct rtc_class_ops dp10_rtc_ops = {
	.read_time = dp10_rtc_read_time,
};

static int __init dp10_rtc_probe(struct platform_device *pdev)
{
	struct rtc_device *rtc;
	void __iomem *base;

	base = devm_platform_ioremap_resource(pdev, 0);
	if (IS_ERR(base))
		return PTR_ERR(base);
	platform_set_drvdata(pdev, base);

	rtc = devm_rtc_allocate_device(&pdev->dev);
	if (IS_ERR(rtc))
		return PTR_ERR(rtc);
	rtc->ops = &dp10_rtc_ops;

	return devm_rtc_register_device(rtc);
}

static struct platform_driver dp10_rtc_driver = {
	.driver = { .name = "dp10-rtc" },
};

static struct resource dp10_rtc_resource __initdata =
	DEFINE_RES_MEM(0x0413fec0, 0x20);

static int __init dp10_rtc_init(void)
{
	struct platform_device *pdev;

	pdev = platform_create_bundle(&dp10_rtc_driver, dp10_rtc_probe,
				      &dp10_rtc_resource, 1, NULL, 0);
	return PTR_ERR_OR_ZERO(pdev);
}
device_initcall(dp10_rtc_init);
