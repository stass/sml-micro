/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The include check's seed: a source that includes a header of a device
 * pack, from a directory outside the build's allowed roots.  The header
 * is an empty stand-in the build writes (CMakeLists.txt), never a file of
 * any vendor's pack.  include_check.rb refuses the object.
 */

#include "soc.h"

void	smlm_alif_hp_seed_pack(void);

void
smlm_alif_hp_seed_pack(void)
{
}
