/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The C23 the runtime relies on (docs/c-style.md "Language and compiler"),
 * compiled at configure time with the runtime's own flags and warnings
 * (runtime/CMakeLists.txt): a compiler that refuses it cannot build the
 * runtime.  <stdckdint.h> and unreachable() come from the compiler's own
 * headers, which the freestanding flags leave visible.
 */

#include <stdckdint.h>
#include <stddef.h>
#include <stdint.h>

enum smlm_probe_kind : uint8_t {
	SMLM_PROBE_FIRST = 1,
};

static constexpr uint32_t smlm_probe_limit = 3;

static_assert(sizeof(enum smlm_probe_kind) == 1);

[[nodiscard]] uint32_t	smlm_probe(uint32_t a, uint32_t b,
    [[maybe_unused]] bool flag);

uint32_t
smlm_probe(uint32_t a, uint32_t b, bool flag)
{
	typeof(a)	sum;
	uint32_t	*none = nullptr;

	if (ckd_add(&sum, a, b) || none != nullptr)
		return 0;
	if (sum > smlm_probe_limit)
		unreachable();
	return sum + SMLM_PROBE_FIRST + (flag == true ? 1u : 0u);
}
