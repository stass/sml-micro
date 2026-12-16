# 15 Cortex-M55

## Two targets, one image

The QEMU MPS3 AN547 model tests integer and floating-point execution, faults, interrupt handoff and reset paths. Timing is established on a real M55 with a recorded board revision, clock tree, compiler, link map, cache and memory wait-state settings, and FPU and MVE configuration. Emulated timing validates nothing. The Alif E8 documents 0.25 MB of ITCM and 1 MB of DTCM on its HP core; that is silicon capacity, not memory the host has set aside for SMLMicro. [H1] [H2] [H3]

| Placement | Put here first | Reason to move it |
|---|---|---|
| ITCM | Hot native dispatch, checks and common helpers | Code growth, competition from ISRs, too little gain over cached flash |
| DTCM | Process blocks of memory class `fast`, hot descriptor tables, scheduler state | Pressure from native DSP, or a measured larger working set |
| Read-only mapped storage | Bytecode, constants, maps, cold helpers | Data-side XIP misses, flash erase stalls, bus contention |
| Shared SRAM | Process blocks of memory class `normal`, packet pools, event rings | DMA reachability and cache policy differ by SoC |

The VM fetches opcodes as data. Moving the dispatch loop to ITCM does not remove bytecode fetch stalls. Compare direct flash access with staging a hot function in DTCM. Saved PCs are always relative offsets. Apps must not execute from a flash bank the host is erasing unless the platform guarantees read-while-write.

## Floating point

Floating point is a configuration option of the Cortex-M55. When it is included, the core implements the scalar FPv5 extension in half, single and double precision, with division and square root, compliant with IEEE 754-2008 without support code and with no exception traps; its vector extension, MVE, has no double precision [H1, pages 2-39, 13-247 and 13-248]. On a core configured with it, the `f32` and `real` steps of section 9 run on the hardware, square root included, except the conversions between floats and 64-bit integers, which the runtime computes with its own integer routine on every build (section 9); such a build links no floating-point helper. On a core without it, the compiler's helper routines compute every step, each qualified on that build or replaced by the runtime's own routine (section 14), with the same results and more cycles. Which configuration the E8's cores have is read from Alif's documents at B1 (tracker `e8_documents_unread`).

The unit is disabled at reset, and privileged code enables it through CPACR [H1, section 5.3]. The bare-metal port does so in its reset code, before `smlm_init`, and writes the fields of FPSCR that section 14 requires: rounding to nearest, no flush to zero. FPSCR resets to 0x00040000 and FPCCR to 0xC0000004 [H1, Tables 13-1 and 13-2], but the meaning of their fields is in the Armv8-M Architecture Reference Manual, which has not been read here, so the port sets what it relies on instead of trusting a reset value. It keeps the core's automatic preservation of floating-point state on exception entry, with lazy stacking. That preservation covers the caller-saved registers, S0 to S15 and FPSCR. S16 to S31 are callee-saved under the procedure-call standard, so a handler compiled to it preserves them, and a handler written in assembly, or an operating system's context switch, that uses them saves and restores them itself [H14, pages 65–73]; the port's own exception entry code in assembly uses none of them. So a handler that uses floating point cannot corrupt the engine's registers, and one that does not pays at most the stack space of the larger frame (the frame's size is from the architecture manual, unverified until read). Native stack sizes and interrupt latencies are measured with the engine's floating-point state active. The runtime uses no MVE state; the compiler flag that keeps MVE code out of it is chosen with the first Arm build (tracker `clang_device_toolchain`).

## Native kernels

Release 0.1 builds a scalar Thumb baseline with one call ABI across objects, and its only native kernels are CRC and bulk copy. DSP, vector floating-point and MVE kernels are later work, selected only when compiled and enabled for the board, starting with FIR and Q15 conversion through CMSIS-DSP with a scalar tail at buffer boundaries [H9]. Rounding, saturation and aliasing must match the language tests. A vector kernel never reads past an exact buffer; where a library kernel needs readable padding, its adapter supplies padded storage or processes the tail separately. Vector and FP state stay out of interrupt paths unless the host saves them, and lazy stacking and context-switch costs are included in results.

A native kernel finishes within its measured atomic-step budget or is split into resumable tiles. Reducing dispatch count and memory traffic comes before any vector work.

The interface that native kernels will use is fixed before the 0.1 freeze even though the kernels come later, so that it is not shaped by byte buffers alone. It states element type, alignment, stride, aliasing, workspace, supported lengths, saturation and rounding, buffer ownership and the longest tile.

