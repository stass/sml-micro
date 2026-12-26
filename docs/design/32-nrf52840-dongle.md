# 32 nRF52840 Dongle

## Decisions every reader needs

- **The board has no debugger and no serial line, so its firmware is one file that its owner loads over USB, and its LEDs are all it says.** Nordic's Programmer application sends the file to the loader that the board is delivered with. The firmware holds one program, runs it from power-up, and shows a failure as a count of red flashes.
- **It runs under Zephyr alone.** There is no bare-metal port of this chip: the glue of section 30, a table of the board's pins and a build of the runtime for the core are all that the board adds.
- **The core is a Cortex-M4 with an FPU of single precision, and its build belongs to the core and not to the board.** Any other board with such a core links the same archive.
- **The core has no stack limit register.** What bounds the engine's stack is the bound that the build computes, as everywhere; what catches a mistake in it, or Zephyr's own code, is a guard that the kernel places below the stack with the memory protection unit.
- **`true` lights an LED that has a name of its own, and the high time of a wave is the time that it is lit.** The board's LEDs are lit by a low pad, and the board's table hides that.
- **The clock counts 32,768 times a second, so a tick is 30.5 µs.** It is the counter that runs while the chip sleeps, and the only one the kernel uses.
- **The delivered loader is never written.** The firmware's file has no byte below the application's range or above it, which the build checks, and the firmware writes no flash.

## Context and requirements

The project owner decided on 25 December 2026 that the nRF52840 Dongle (PCA10059) is a supported board (section 20). Its first purpose is the lamp of section 31 on the board's own LED of three colors, set from a phone, with nothing to wire. Its owner has the board and a USB port and no debugger; the debug contacts are pads on its back.

**The board** [H56]: LD1, a green LED; LD2, an LED of three colors; the button SW1 and a reset button; 15 GPIOs at its edge and nine more on test points of its back, each with its port and number printed beside it; a 32.768 kHz crystal; and the chip's own regulator behind the USB plug.

**The core** is an Armv7E-M Cortex-M4 r0p1 with the FPv4-SP extension, a memory protection unit and priorities of three bits [H57, sections 2 and 7; nrfx's `nrf52840.h:137-144`]. Beside the Cortex-M33 of section 24, for the runtime:

| | Cortex-M4 | What follows |
|---|---|---|
| Thumb-2, division, `CLZ`, unaligned loads, exclusive access | the same | The same options of the runtime, lock-free shared words among them |
| FPU | single precision, as there, but FPv4 and not FPv5 | An `f32` step is an FPU instruction; a `real` step calls a helper, and a real's square root is the runtime's |
| Stack limit registers | none: they come with Armv8-M [H53, `arch/arm/core/cortex_m/Kconfig:156`; H58 has none] | "The engine's stack" |
| TrustZone | none | Zephyr and the engine have the one state there is |
| Memory protection unit | regions of a power of two, at least 32 bytes, aligned to their size [H58, section B3.5] | The guard, and the kernel's region for code in RAM, are padded to such a size |

## The engine's stack

Section 30 rests on two things, and the first does not change: the build computes the deepest path that the engine thread's entry reaches in the firmware as linked, with one exception frame, and fails when the stack is smaller. The computation takes off what the kernel does.

The second is the limit that turns an overrun into a fatal error. On an Armv8-M core it is a register that every push is compared with. Here the kernel makes the lowest bytes of the running thread's stack a region that nothing may write, and moves the region at each switch [H53, `arch/arm/core/mpu/arm_core_mpu.c:133`; `arch/arm/core/cortex_m/thread.c`]. It differs in two ways, both of which the build accounts for:

- *It takes stack.* For a thread that uses the FPU part of the guard lies inside the thread's own size, so the computed bound is held to what is left, whose size the firmware's build itself gives.
- *It catches a write into the guard and not a stack pointer below it.* A function whose frame is larger than the guard could step over it. The engine thread's functions are all in the computed bound, so none reaches the guard at all; of a thread of Zephyr's own nothing more is claimed than Zephyr does.

A build whose resolved configuration has neither the register nor the guard is refused.

## The build for the core

`runtime/ports/cortex-m4f` is a build of the runtime and no port: the archive under each dispatch strategy, the link check, the check of the steps' code and the qualification of the floating-point helpers on QEMU's `mps2-an386`, a Cortex-M4 with this FPU. It has no board and no firmware of its own.

**Defaults without a measurement.** The dispatch strategy and its layout are those that the Cortex-M33 measured best, and the interpreter's loop runs from flash, behind the cache that Zephyr turns on, since code in RAM costs RAM and nothing shows that it is faster on this chip. Each is a guess, and the first measurement on the board decides them (tracker `nrf52840_loop_and_dispatch`).

**Evidence without the board.** The cases of section 30's port run in Zephyr's firmware for the board `mps2/an386` under QEMU: the same archive, the same glue, the kernel's guard and memory map of an Armv7-M core. They show what the code does and nothing about time; and nothing about the nRF52840's peripherals, which QEMU does not have.

## The clock

The kernel counts the ticks of the chip's low-power counter, which the board's crystal drives at 32,768 Hz [H53, `soc/nordic/nrf52/Kconfig.defconfig:10`; `soc/nordic/Kconfig.defconfig:16`], and `tick_hz` is that rate (section 30, "Clock, alarm and idle"). The firmware's configuration states it and the build refuses another: a faster kernel tick would be a number that the counter cannot tell apart, and a faster counter one that keeps the chip awake. So a program that only waits lets the chip sleep between its wakes.

What a program sees of it:

- *A duration is rounded up to whole ticks* (section 14, "The clock"), so on the program's clock no timer is early. A millisecond is 33 ticks, 1.007 ms: a program that counts ticks of a 1 ms timer as time runs 0.7 percent slow, and one that computes instants does not. A quarter of a second is 8,192 ticks, exact, and a sleep of it ends one or two ticks after, by the engine's own rounding.
- *A wake is at least three ticks away.* Zephyr's driver of the counter sets no nearer alarm [H53, `drivers/timer/nrf_rtc_timer.c:271`], so a timer due within the next 92 µs is served then: late, and never early.
- *An instant is known to a tick.* A duration counts from the engine's clock value, which is the last whole tick at or before its reading. So the time on the wall between a call and its timer can be shorter than the duration by less than one tick, beside the age of the clock value that section 30 names. That is so on every port; here a tick is thirty times that of the nRF54L15's (tracker `timer_early_by_part_of_a_tick`).

Nothing in the engine needs a finer clock. Fuel is counted in units and not in time, a call's price is in those units, and a figure in microseconds of the board is taken with the core's cycle counter, by a test and not by the engine.

## The board's table

A contact has the name printed beside it, `0.13`, without the `P` that Nordic's documents write. An LED has the letters printed at it, and each color of LD2 the color's letter behind them, as on the Alif DevKit: `LD1`, `LD2R`, `LD2G`, `LD2B`. The button is `SW1`.

**An LED that a low pad lights.** `Pin.output` sets a level, and on this board a low level lights each LED [H56, section 6.4]. A program that says `Pin.set (led, true)` to light an LED would then be right on every other board of the project and wrong here, and so would each program that a person copies. So under an LED's own name the table's entry stands for the light: `true` lights it, `false` and the end `low` leave it dark, `high` lit, and `release` leaves the pad undriven, which is dark too. The contacts' entries stand for the pad, as everywhere. No pad of this board has names of both sorts, since no LED's pad reaches a contact; a board with such a pad lists the two names in opposite senses, and its driver then has the sense by the entry and not by the pad.

**A wave stands for the light as a level does.** Each color of LD2 is a `Pwm.output` too: the high time of section 29 is the part of the period in which the color is lit, so 0 is dark and the whole period lit throughout, and an end `low` leaves it dark. Each color has a PWM unit of its own, by section 29's rule that an output has its counter to itself, and its levels go through that unit as section 30 says. So where a plain pad is not driven, before the first `set` and after an end of `release`, a color's pad is held high, which is dark: the devicetree gives it that level from the pads' first configuration on. The units count as section 24's do, so a period is from 1 µs to 262 ms. The chip's fourth unit is free, and LD1 stays a plain pin.

**The sense is the pad's, for waves as for levels.** The driver would need it by the entry only on a board that has one pad under two names of opposite senses, which none of the project's boards under Zephyr has; so the table's rows have no field for it until one does.

Rejected: a name that says the sense, as `LD1_LOW`, which leaves each program to be changed for the board; and a parameter of the project file, which asks its author for a fact of the board that the table's author knows (section 13, "The board's side").

**A button is not turned around.** A pressed button reads low on every board of the project, and on this one: programs are written so, and the pull that they ask for says the same.

**Left out**: `0.09` and `0.10`, at the edge, which the chip has as its NFC antenna's until a word of its configuration memory says otherwise, and this firmware writes no such word; the reset button's pad and the four that the board joins to it, which Nordic asks to leave alone [H56, section 6.4]; and the pads of the crystal.

## Flash and the delivered loader

The chip's flash begins with Nordic's master boot record and ends with the board's USB loader and its settings; Zephyr's devicetree for the board gives an application what lies between [H53, `boards/nordic/nrf52840dongle/nrf52840dongle_nrf52840.dts`]. Of that the firmware has the lowest part, an app slot the next and Zephyr's storage the last, as section 30 has the three ranges. The build reads the file that is to be loaded and fails if one byte of it lies outside the firmware's range.

**The configuration memory** (UICR) is beside the flash, and holds the reset pin and the regulator's voltage. Zephyr's devicetree for the board asks for the reset pin and for the NFC pads as GPIOs, each a write at the first boot; the firmware's own devicetree takes both back, since RESET calls the loader on the board as delivered [H56, section 5], so its pin is set, and the table leaves the NFC pads out. One write remains in Zephyr's code: where the regulator's voltage is still the chip's own 1.8 V, too low for the green and the blue LED, the board's start raises it to 3.0 V and resets once [H53, `boards/nordic/nrf52840dongle/board.c`]. It is a write that Nordic's firmware for the board makes too, and without it those LEDs stay dark.

## What a person sees

The program runs whenever the board gets power. The reset button does not start it again: it calls the delivered loader, which pulses LD2 red without a pause and waits for a file [H56, section 5]; the board then runs its program once it is plugged in anew. A failure ends in red flashes of LD2 too, but in groups with a pause of a second and a half between them, until the board loses power or is reset:

| Flashes | What happened |
|---|---|
| 1 | The program was refused at its load |
| 2 | The program ended: its last process returned, or faulted and is not started again |
| 3 | The firmware failed: a fatal error of the kernel's or the engine's |

The pattern is made by a loop that needs neither the kernel nor an interrupt, so it works in the kernel's hook for a fatal error. It begins with the pause: a color of LD2 may have a wave, whose unit it stops first, and a unit stops at the end of its period, a quarter of a second at the longest. From then on the other LEDs are dark, whatever the program had lit. A board that stays dark tells less: the program lights nothing, no code of ours ran, a fault came before the GPIO driver was ready, or the core locked up, which resets the chip.

## Verification

- **The core's archive**: the link check, the steps' code and the helpers' vectors, each with the seeds that the other cores have.
- **The port on QEMU**: the clock, the alarm, the idle, posts, floating point across switches, faults, the scripted schedules and compiled programs, by the run format of section 23; a stack that overruns ends in the kernel's own reason for it; a seed that turns the memory protection off lets a store into the loop pass where the loop is in RAM.
- **The clock's rate**: QEMU's firmware runs its kernel at 32,768 ticks a second too, so the port's cases hold at the board's resolution.
- **The table**: a host test over a stand-in for Zephyr's GPIO holds the sense of an LED's entry against a contact's, with a seed that forgets it.
- **The waves**: the host cases of the nRF54L15's outputs pass over this board's table, against a stand-in for the driver of a unit that stops for a level, and count the time that a color is lit. Seeds: a sense forgotten, and no second channel, whose unit the driver then stops for a level.
- **The file**: the range check accepts the firmware's file and refuses one with a byte in the loader's range.
- **Not shown** until the board's owner loads the file: everything that is the chip's, from the loader's start of the firmware to the LEDs.

## Risks and open questions

- **How the program is changed.** A new program is a new file, built on a workstation. The ready-made firmware of section 28, loaded once and then given programs over the board's own USB, is a later row of the plan.
- **Time under the radio.** Nothing of section 30's measurements on the nRF54L15 is carried over: this chip's clock is half as fast.
