// SPDX-License-Identifier: GPL-2.0-or-later
// The CPU hooks LiteX's software expects (vc707/ddrinit/ddrinit.c).
#pragma once
void flush_cpu_icache(void);
void flush_cpu_dcache(void);
void flush_l2_cache(void);
void busy_wait(unsigned int ms);
void busy_wait_us(unsigned int us);
