/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The interface header on its own: built with the runtime's flags, it needs
 * nothing but the compiler's freestanding headers; compiled by the
 * header_c99_* and header_c11_* tests, it is strict C99 and C11 as well,
 * for firmware hosts on older toolchains (design section 14 "Building the
 * runtime").
 */

#include "smlmicro.h"
