/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The seed of the opcode-name check (opcode_names.rb): a dispatch strategy
 * that treats JNZ apart, by its enumerator and by its step function.  The
 * check must refuse both lines.  Never compiled.
 */

	if (op == SMLM_ISA_OPCODE_JNZ)
		next = step_jnz(mode, &h, &o);
