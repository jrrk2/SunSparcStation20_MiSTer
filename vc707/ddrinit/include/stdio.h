// SPDX-License-Identifier: GPL-2.0-or-later
// The <stdio.h> LiteX's liblitedram needs, as vc707/ddrinit/ddrinit.c gives it.
#pragma once
#include <stddef.h>
#include <stdarg.h>
int printf(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
int putchar(int c);
int puts(const char *s);
