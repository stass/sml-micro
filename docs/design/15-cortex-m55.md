# 15 Cortex-M55

## Two targets, one image

The QEMU MPS3 AN547 model tests integer execution, faults, interrupt handoff and reset paths. Timing is established on a real M55 with a recorded board revision, clock tree, compiler, link map, cache and memory wait-state settings, and FPU and MVE configuration. Emulated timing validates nothing. The Alif E8 documents 0.25 MB of ITCM and 1 MB of DTCM on its HP core; that is silicon capacity, not memory the host has set aside for SMLMicro. [H1] [H2] [H3]

| Placement | Put here first | Reason to move it |
|---|---|---|
| ITCM | Hot native dispatch, checks and common helpers | Code growth, competition from ISRs, too little gain over cached flash |
| DTCM | Process blocks of memory class `fast`, hot descriptor tables, scheduler state | Pressure from native DSP, or a measured larger working set |
| Read-only mapped storage | Bytecode, constants, maps, cold helpers | Data-side XIP misses, flash erase stalls, bus contention |
| Shared SRAM | Process blocks of memory class `normal`, packet pools, event rings | DMA reachability and cache policy differ by SoC |

The VM fetches opcodes as data. Moving the dispatch loop to ITCM does not remove bytecode fetch stalls. Compare direct flash access with staging a hot function in DTCM. Saved PCs are always relative offsets. Apps must not execute from a flash bank the host is erasing unless the platform guarantees read-while-write.

## Native kernels

Release 0.1 builds a scalar Thumb baseline with one call ABI across objects, and its only native kernels are CRC and bulk copy. DSP, FP and MVE kernels are later work, selected only when compiled and enabled for the board, starting with FIR and Q15 conversion through CMSIS-DSP with a scalar tail at buffer boundaries [H9]. Rounding, saturation and aliasing must match the language tests. A vector kernel never reads past an exact buffer; where a library kernel needs readable padding, its adapter supplies padded storage or processes the tail separately. Vector and FP state stay out of interrupt paths unless the host saves them, and lazy stacking and context-switch costs are included in results.

A native kernel finishes within its measured atomic-step budget or is split into resumable tiles. Reducing dispatch count and memory traffic comes before any vector work.

The interface that native kernels will use is fixed before the 0.1 freeze even though the kernels come later, so that it is not shaped by byte buffers alone. It states element type, alignment, stride, aliasing, workspace, supported lengths, saturation and rounding, buffer ownership and the longest tile.

