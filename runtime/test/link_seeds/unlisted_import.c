/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for link_check.rb: a call of the C math library's square
 * root, which the runtime takes from the core's instruction (design section
 * 9, "Floating point").  It breaks the unlisted_import rule and no other.
 */

double	sqrt(double x);
double	smlm_seed_root(double x);

double
smlm_seed_root(double x)
{
	return (sqrt(x));
}
