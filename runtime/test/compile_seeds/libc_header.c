/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: runtime code including a C
 * library header.  With the runtime's flags it must not compile.
 */

#include <stdio.h>
