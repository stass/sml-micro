# 28 The app slot and the ready-made firmware

## Decisions every reader needs

- **The slot is a catalog entry kept in flash.** A fixed place in the board's flash holds a small header and, after it, one image. The header states what a catalog entry states and a firmware build would otherwise compute: the image's length and its SHA-256 digest (section 10). At every start the ready-made firmware turns the header into a selection of one entry and calls `smlm_load`. Nothing else decides whether a program runs: a write that was cut short, an image built for another release and a pin the board lacks are each a refusal the loader already has.
- **The firmware writes no flash and reads nothing from the computer but one request.** The chip's own loader writes the slot while the firmware is not running, so an image never changes under an engine and runs from flash in place. The one request is the reset interface's: enter the loader (section 23). It is answered in the USB interrupt handler, which no program can mask, and no device of the board's table reaches it, so a program can neither block it nor ask for it.
- **A header is valid only after everything it describes was written whole.** Whoever writes the slot removes the header first and writes it last. A write cut at any point therefore leaves no header, and the digest catches every other difference between the header and the bytes.
- **One app.** A board holds one program. `smlm run` replaces it and `smlm stop` removes it; there is no second way to start or keep a program, so "run" and "save" are one notion.
- **The firmware says what it sees, in its own words.** Each time the console is opened it writes a short report: what it is, the slot's state, the app's state and each process's last fault. The report holds only the firmware's words and numbers. Every name of the program, and the file and line of a fault, is looked up by `smlm` in the image it built, which the digest in the report identifies.
- **A board that fails goes to the chip's loader, not into a loop.** A program's fault stops the program and leaves the firmware up. A failure of the firmware itself ends, through the watchdog, in the chip's loader, where `smlm run` works as on any day. Nothing counts starts and nothing is written, so no failure wears the flash.

## Context and requirements

The project owner decided on 24 December 2026 that 0.1 includes loading an app over USB on the Raspberry Pi Pico and the Adafruit KB2040, with a firmware nobody has to build and the commands `smlm new`, `smlm run` and `smlm stop` (section 20, "Decisions recorded"). The case that judges it is section 13's: someone picks up a board, connects an LED to any pin and turns it on and off without writing C. The study behind the decision is `records:research/2026-12-24-first-hour-with-a-board.md@b2c50c8`; what this section takes from it and where it differs is in "Alternatives considered".

What is given:

- A pin's choice travels in the image as a request, a board is a C table in the firmware, and the ready-made firmware's policy lets any app name any entry (section 13, "Choosing a device"). The slot's header holds no pin.
- The engine treats an image as untrusted whoever wrote it, takes its range and digest from a catalog entry alone, and takes one selection for its life (section 10, "Catalog, load and activation").
- On the RP2040 an image stays in flash and is read through the XIP cache, the firmware links no erase or program routine, and the firmware is one USB device with a console and a reset interface (section 23).
- An image is about 1 to 60 KiB. The boards have 2 MiB (Pico) to 8 MiB (KB2040) of flash.
- The chip's loader, driven by `picotool`, writes the slot if the measurement of plan item F1.1 confirms it: 200 round trips on the KB2040 with a median of at most 3 s and at most one failure (tracker `app_slot_through_the_loader`). Otherwise the firmware receives the app over USB serial and writes the flash itself. The slot is stated so that either can write it ("Who writes the slot").

The requirements, each with what breaks without it:

| Requirement | Without it |
|---|---|
| A program survives power off and starts by itself | The LED blinks only while the computer is attached |
| A cut write, a foreign content and an image of another release are each refused and named, never run | A half-written program runs, or the board is silent |
| A wrong program cannot take the board away | The common disaster of other systems: an erase of the whole flash to get back in (the study, "What people complain about most") |
| `smlm` knows what it is about to write to | A person's other board, or another firmware's data, is overwritten |
| A fault is shown as a file and a line | "It stopped blinking" |
| A stopped program stays stopped at power on | A motor that should not turn starts again |

Left out, since the case needs none of them: several apps on a board, a rollback to the earlier program, a file system or a drive for apps, running from RAM, a load while a program keeps running, a program's own output on the console (it follows the streams of M9b), firmware updates by `smlm`, and wireless loading.

## Overview

### The slot

The slot is a range of flash at a place that `spec/slot` fixes for each chip, the same on every board of that chip, above the firmware's own range and aligned to the flash's erase unit. The firmware's link fails if the firmware reaches the slot. The firmware's file covers the header's erase unit with erased bytes and no other byte of the slot, so a board that has just received its firmware has no program, whatever its flash held before: a reused board never starts an old program on pins that are now wired to something else. The slot's capacity is a named bound of `spec/slot`, several times the largest image expected and within the smallest flash a supported board has.

The slot holds a **header** in its first erase unit and the **image** from the second on. The header names its format and states the image's length and digest; `spec/slot` states its layout. It holds nothing else: no pin, no name, no version of the image and no count. The image is the image as `smlmc` built it, byte for byte, so one artifact is built, verified, stored, loaded and traced (section 13).

A slot is in exactly one of three states, decided from the header's bytes alone:

| State | The header's first erase unit holds | Meaning |
|---|---|---|
| **none** | Erased flash | No program: a board that has just received its firmware, or `smlm stop` |
| **foreign** | Anything else that is not a header of this format, or a header whose length exceeds the capacity | Bytes that something other than this release's `smlm` wrote there, or a header whose own write was cut |
| **present** | A header of this format with a length within the capacity | An entry for the loader |

The decision is a pure function of the header's bytes, reads no byte of the image, and uses checked arithmetic for the one range it computes. Only the loader reads the image (section 10's chokepoint stays as it is).

### Who writes the slot

A writer keeps one rule, **header last**: it erases the header's unit first, then writes the image, then writes the header. A slot whose header is present was therefore written to its end, and a write cut anywhere leaves the slot **none**. The rule is needed beside the digest for one reason: an erase that loses power can leave bytes that read as before and change later, and two successive builds of a program share most of their bytes, so a digest alone could pass once over such bytes. With the header erased before any byte of the image is touched, the engine never reads an image whose flash is in that state.

- **The chip's loader.** `smlm` asks the running firmware to enter the loader, and the loader erases and writes as `smlm` tells it, through `picotool`. One function of `smlm` builds every `picotool` command that erases or writes, and each names an explicit range that lies inside the slot, since `picotool`'s erase without a range erases the whole flash. The firmware is not running while the slot changes, so it needs no flash routine, no protocol and no input, and section 23's rule that the firmware sends no flash command stands. It works alike when the firmware has failed.
- **The firmware, over USB serial**, should F1.1 rule the loader out. The firmware then ends its engine, so that the loan of the image's range is over (section 10), writes by the same rule with interrupts and XIP handled as tracker `rp2040_flash_write_xip` states, and restarts the board. That path adds a frame format with a fuzz target, a flash routine and console input to the firmware, and section 23 changes before it is built; the slot, the start and every message stay as stated here.

Either way a new program runs after a restart of the board, into a fresh engine. No program is replaced while it runs.

### At power on

The firmware starts as section 23 describes, then decides the slot's state. For **none** and **foreign** it starts no engine. For **present** it builds a selection of one entry: app number 1, required, the range and the digest the header states, and the ready-made firmware's policy. It calls `smlm_load` and, if the load succeeds, `smlm_start`.

The policy is the ready-made firmware's own and the same for every app: a request may name any entry of the board's table, no need is bound by policy, and the ceilings are what the board's arenas hold (section 13, "Policy has the last word"). The firmware has no other app and no host endpoint, so an image with a route to either is refused by the loader's own rule on bindings.

The entry is required because the engine has nothing to run without it; a refused load therefore changes nothing, and `smlm_health` holds the refusal. What the firmware then reports follows from the load's phases (section 10, "Load"), with no rule of its own:

| The load refuses at | The report says | `smlm` tells the person |
|---|---|---|
| Storage and identity (the digest) | damaged | The program on the board is damaged. Run it again |
| The header: the image's version, cost profile or import ABI | built for another release | The program was built for another SMLMicro than the board runs, with both versions named and the file to drag, or the command to build again |
| Policy: a name the board lacks, a kind that differs, a pin in use | the rule, the need's number, and for a missing name the table's names of that kind | The line of the project file, the name asked for and the names the board has (section 13, "What a refusal says") |
| Any other phase | the rule | The rule's own words, and that this is a defect to report if `smlmc` built the image |

Whatever the outcome, the firmware goes on to its loop: it runs the engine if one started, feeds the watchdog on every pass, sleeps as section 23's idle does, and writes the report. A firmware with no program is a healthy firmware.

### The image runs in place

The engine holds the image's range in flash for its life and reads it through the XIP cache, as it reads an image linked into a firmware (section 23, "Images and flash"). The promise that the bytes stay unchanged holds by construction: the firmware has no routine that writes flash, and the loader writes only while the firmware is not running. No part of the image is copied to RAM. A copy would take the image's size, up to 60 KiB, from an arena whose floor is 128 KiB, and buy nothing.

### What the firmware says

The firmware writes a **report** each time a program on the computer opens the console, and again when what it states has changed. The report is lines of text with a fixed beginning, bounded in length and count, and `spec/slot` states them. It says:

- the **identity line**: that this is SMLMicro, its version, the board's name as its table states it, and the slot's format;
- the slot's state, and for a present slot the digest its header states and the load's outcome as above;
- the app's state and each process's state, restart count and last end, and for a fault its name and the code offset of the step that faulted, all from `smlm_health` (section 14);
- that the app was stopped by an escalation, when it was.

The slot's format in the identity line names the whole layout that `smlm` must know before it writes: the slot's place, its capacity and the header. The identity line also lies in the firmware's flash at a place `spec/slot` fixes, as the very bytes the console shows. A board in its loader can therefore be asked the same question as a running one, and `smlm` has one reader for both.

The report never waits and never repeats without cause. No writer of this firmware waits for room in the transmit buffer, as a test firmware's writers may (section 23, "Who may wait for room"): no run deadline would bound the wait, and a computer that stops reading must not stop the loop. Each line states a current fact, not an event, so a line that found no room in the transmit buffer is written on a later pass, and a reader that opens the console late misses nothing that still holds. A program's faults cannot flood it: the restart rule bounds them and ends in an escalation (section 12).

The report holds no text from an image. A process is named by its class's number and a need by its place, and the fault's place is a number. `smlm` holds the image it built, finds it by the digest, and reads the names and the debug section from it (section 17). For a program that another computer built it shows the numbers and says so.

### What `smlm` learns, and how

| `smlm` needs | From a running board | From a board in its loader |
|---|---|---|
| That this is an SMLMicro board, which board, which version | The identity line on the console | The identity line read from flash through the loader |
| Where the slot is and how large | `spec/slot`, by the chip; never from the board | The same |
| The pins' names | The report's refusal line, when a name was wrong | Not needed: nothing is refused until the board runs |
| What the board holds and how it fares | The report | Nothing: the firmware is not running |

`smlm` never writes on the word of a running board alone. Every write passes through the loader, where `smlm` reads the identity line from flash before the first erase; with the serial writer the identity line on the console takes that place.

The firmware keeps pico-sdk's development USB identity, as the owner decided for the port (section 23, "Interfaces"), so a running SMLMicro board and a board running another program built with that SDK look alike on the bus. `smlm` therefore takes a running candidate into its loader and decides there. A board that turns out not to hold SMLMicro is restarted as it was, and `smlm` says which file to drag onto it.

### The commands

`smlm new NAME` makes a directory with the blink example: a project file whose `[devices]` table names the board's own LED, and the program. It needs no board.

`smlm run` builds the project with `smlmc`, which verifies the image; finds the one board; takes it into its loader if it runs; reads the identity line; writes the slot; restarts the board; and reads the report until the slot's state and the load's outcome are known. It says that the program runs only after a whole report that states the digest it wrote. It then stays, showing each change of the report as a file and a line where it can, until it is interrupted; the program runs on.

`smlm stop` takes the board into its loader, checks the identity line, erases the header's unit and restarts the board. It reports success only when the report then says **none**; otherwise it says that the program may still start at power on. After a success the slot is **none** at every later start, and since no pin is driven before a program holds it (tracker `pin_level_before_first_holder`), nothing the program drove starts again. It is not an emergency stop: until the board has restarted the program runs, and what a pin does while the chip is in reset is the hardware's.

Each command acts only when exactly one candidate is attached, a running board with the firmware's USB identity or a chip in its loader, and counts again after each reconnection. The commands are board work of `smlm`, beside its running of images on the computer (section 21). Section 19 shows their lines.

## Invariants

| Invariant | Why it holds | What would break it | How it is checked |
|---|---|---|---|
| A program runs only if the loader admitted the range and digest its header states | The selection's one entry is built from the header and nothing else, and the loader refuses a range whose digest differs before it reserves anything | A second path to `smlm_load` in the firmware | Host test of the start decision; seed: the digest comparison removed, and the cut-write case starts |
| An image does not change while an engine holds it | The firmware links no flash routine; the loader runs only when the firmware does not | A flash routine linked into the firmware | The link check of section 23 that refuses one; seed: a call to the SDK's flash program routine |
| A present header implies a write that finished | Header last | A writer that writes the header first | The write cut after each step leaves **none**; seed: header first, and the first cut leaves **present** |
| The firmware reads nothing from the computer but the reset request | It never reads the console's receive buffer, and the control-request filter of section 23 admits one data request | A console reader added for convenience | Build check that only the reset handler and the line-coding request consume host data; seed: a read of the console |
| A program cannot enter the loader or keep the board out of it | No entry of the board's table reaches the watchdog, the reset or USB; the request is served in an interrupt handler above thread mode | A kind whose driver touches those registers; firmware code that masks interrupts without bound | Board test: the request is answered within a stated bound beside a program that spins, one that faults at every start and one that floods; seed: USB interrupt masked across a run |
| No text of an image reaches the console | The report's writer takes numbers and the firmware's own words | A name copied from a refusal value into a line | Host test of the report over an image whose names hold control bytes; seed: the asked name written into the refusal line |
| The firmware never writes flash and counts no starts | It has no routine to do so | As for the second row | The same link check |

## Concurrency and failure

One thread runs the firmware's loop and the engine; USB runs in its interrupt handler (section 23). The report is written from the loop alone, by the console's one producer. The slot is read once, before the engine exists, and by the loader during the load.

| Failure | What happens | What the person sees through `smlm` |
|---|---|---|
| Power is lost during `smlm run` | The header was erased first: the slot is **none** | No program on the board. Run it again |
| The header's own write is cut, or flash decays | **foreign**, or a digest that differs: nothing starts | The program on the board is damaged. Run it again |
| The slot holds bytes that this release's `smlm` did not write | **foreign** | The board holds no program that this SMLMicro can read. Run it again |
| The firmware is updated | The firmware's file erased the header's unit: **none** | No program on the board. Run it again |
| The image is of another release: another release's `smlm` wrote it, or the firmware was replaced by a way that kept the slot | The loader refuses its version | Both versions, and what to do: run again with the `smlm` of the firmware's release, or drag the named file |
| A pin name the board lacks | The loader refuses at policy | The project file's line and the board's names |
| The program faults at once, at every start | Its process restarts by its manifest; the allowance ends in an escalation that stops the app; its pins follow their end policies; the firmware stays up (section 12) | File and line of the fault, that the app stopped, and that the board is ready |
| The program loops or never yields | Fuel returns control to the firmware's loop; USB is served from its interrupt | Nothing special: the next `smlm run` works |
| The firmware hangs or takes a HardFault, whatever the cause | The watchdog's reset finds the mark and enters the chip's loader (section 23, "The watchdog rule"). A power cycle starts the firmware and the program again | After a write and a restart that `smlm` made: the board went back to its loader instead of starting, which without a held button means that SMLMicro itself failed, to be reported. Otherwise: a board in its loader with SMLMicro on it, which `smlm run` loads as usual. `smlm` names no cause it did not observe |
| The firmware fails before it arms the watchdog, or nothing answers | Only the BOOTSEL button brings the loader | Hold BOOTSEL and plug the board in |
| No board, two boards, or the count changes during a command | `smlm` sends nothing further | The count in each state |
| The board does not come back after a write | `smlm` stops waiting at its deadline | What was done and what was last seen; never "Running" |
| The loader's write fails | The header was erased first | No program on the board. Run it again |

The ready-made firmware keeps section 23's mark rule and drops the test firmware's run deadline: it feeds the watchdog on every pass of its loop for as long as it runs. A firmware fault thus costs one start, not a loop: after it the board waits in the loader for a person. A board left alone that meets such a defect stays there until its power is cycled; that is the stated cost, and it suits a board on a desk.

## Interfaces

- **`spec/slot`** states, for the firmware and for `smlm`: the header's layout; the slot's place and capacity for each chip; the place and bound of the identity line; the report's lines; the slot states. Both sides are generated from it.
- **Section 10** gains nothing: the selection, the entry and the refusals are its own. A device's catalog is made by the firmware build or, in the ready-made firmware, from the slot at each start.
- **Section 14**'s health report gives, for a process that last ended by a fault, the code offset of the step that faulted.
- **Section 23** keeps the reset interface, the mark rule and the control-request filter for the ready-made firmware, which is a development firmware in that section's sense.
- **`picotool`** is run as a program, with arguments `smlm` builds, and its output is read as untrusted input.

## Security

The computer that the board is attached to controls the board: through the chip's loader it can replace the firmware itself. The slot gives it nothing more. The header's digest shows that the image is the one its writer meant, never who the writer was, and the ready-made firmware authenticates nothing. It is a development firmware: the person who runs `smlm run` vouches for the image as for a program they run on their computer (section 21), and section 3's limits stand, so it is not a firmware for images from strangers. A firmware built for a product leaves out the slot with the other development paths, and the product build's check confirms it (section 23, "Security").

On the board, the untrusted inputs are the header, which the start decision bounds, and the image, which the loader judges as it judges every image. The firmware takes no bytes from the console, and section 23's filter bounds control requests.

In `smlm`, everything from a board is untrusted: the identity line from flash or the console, the report, and `picotool`'s output. Each is bounded in bytes, lines and time and parsed by one reader with a fuzz target; text reaches the terminal only through the escaping funnel. A report cannot make `smlm` write: the slot's place comes from `spec/slot`, the target is the one candidate counted before and after each reconnection, and the identity read in the loader gates the first erase. A board that lies in its identity line can at worst have its own slot written. The count is all that ties one `picotool` command to the next, because the firmware names no USB serial number (section 23): a board exchanged for another chip in its loader between the identity's read and the erase is not noticed, and loses the slot's range of its flash. That takes a hand at the connector within one command, and it is a stated limit (tracker `smlm_board_selection_race`).

A web page that the person lets reach the console can read the report and send nothing that the firmware reads. A page that is let reach the vendor interface can ask for the loader, as any program on the computer can; that grant is the person's. `smlm` starts `smlmc` and `picotool` from argument vectors, never through a shell.

## Verification

Each case is paired with the seed that shows the code under test ran.

| Case | Passing result | Seeded failure |
|---|---|---|
| The start decision over erased, random, short, oversized and valid headers (host) | none, foreign, foreign, foreign, present with the stated range | The capacity bound removed: the oversized header yields a range outside the slot, which the test and the sanitizer catch |
| A slot whose image differs from its header's digest in one byte (host, board) | Reported damaged; nothing starts | The digest comparison removed: the app starts |
| A write cut after each step (host model of the writer; board for three cuts) | **none** every time | Header first: **present** after the first cut |
| An image with another minor version; a request for a name the board lacks (board) | The two refusals, each with its fields | The report's refusal line dropped: `smlm` times out with no outcome |
| Blink from `smlm run`, then a power cycle (Pico, KB2040) | The pin toggles after each; the report names the digest written | An erased slot: the report says none, and the test fails |
| `smlm stop`, then a power cycle | No pin is driven; the report says none | Stop that restarts without erasing: the pin toggles |
| A program that divides by zero at once | The fault's file and line, then the escalation; the reset request is answered | The code offset zeroed in the report: the wrong line |
| A program that spins; a firmware built to fault after its start | The reset request answered within the bound; the board found in its loader and loaded | USB interrupt masked across a run; the mark not written: the board loops and the test's deadline ends it |
| Two candidates attached; a board of another firmware (host, with a stand-in for `picotool`) | Nothing is written; the counts or the file to drag are named | The identity check removed: the stand-in records an erase |
| Every erase and write command `smlm` can build (host) | Each names a range inside the slot | A command built without its range: the check on the one builder refuses it |
| A slot with a program, then the firmware's file dragged (board) | The report says none | The file built without the header's unit: the program starts |
| The report and identity reader under fuzz; a report with control bytes | No crash; escaped output | A known finding replayed from the corpus |

`spec/slot` carries a broken sample for each rule of the header and each line of the report. The board cases join `make board` for the RP2040.

## Costs

| Operation | Cost | Least possible | Counting test |
|---|---|---|---|
| A start with a program | One read of the header; one SHA-256 pass over the image, the load's own; no copy of the image | The same: the digest is what binds the header to the bytes | The boot report's count of bytes digested equals the image's length |
| RAM for the image | None | None | The arena's use equals that of the same app linked into a firmware |
| Flash writes by the firmware | None | None | The link check |
| `smlm run`, after the build | Two USB reconnections and the write of the header's unit and the image's units; unmeasured until F1.1, whose bound is a median of 3 s | One reconnection, with the serial writer | F1.1's record, then a board test that fails above the bound |
| Flash wear | One erase of each unit the image covers, and of the header's unit, for each `smlm run` | The same | None: it follows from the writer's rule |

The time of the digest pass on the Cortex-M0+ is unmeasured (tracker `image_digest_cost`).

## Alternatives considered

- *The bare image at a fixed place, framed by its own header.* Rejected: the firmware would read the image's header to find its length, which only the loader may, and the entry would have no digest that the image did not supply.
- *A header checksum, or a commit word apart from the header.* Rejected: header last makes the header itself the commit, and the digest covers what a checksum would.
- *Two slots and a rollback to the earlier program.* Rejected for 0.1: the computer that writes holds the program, so a cut write costs one more `smlm run`. It returns with updates of a product's apps (section 14).
- *Several apps.* Rejected for 0.1: it needs a directory, numbers that stay, replacement of one app and a name for each in every command, and the case needs one program. A directory of slots later is a longer selection, with no change to the engine.
- *A drive or a file system for apps.* Rejected: it is the source of most trouble on the systems that have one (the study, part 2).
- *The firmware over USB serial as the first writer.* Kept as the fallback that F1.1 decides. It is one reconnection faster and costs a protocol, a flash routine and console input in the firmware, and a second path for a firmware that has failed.
- *The pin choices in the slot's header*, as the study proposed. Rejected by section 13: the request is part of the image.
- *A small text description of a board*, as the study proposed. Rejected by the owner's decision that a board is a C table (section 20).
- *A USB product number of SMLMicro's own*, as the study proposed. Not taken: the owner decided on 21 December 2026 that the port keeps the SDK's identity (section 23), and the identity line read in the loader tells the boards apart at the cost of one restart of a board that is not ours.
- *pico-sdk's binary info for the identity.* Rejected: `smlm` would parse `picotool`'s text about it, a format we do not control, and a board of another chip would need another source.
- *Names composed into text by the firmware.* Rejected: text of an image would reach the console and need escaping on the board. Numbers suffice, since `smlm` holds the image.
- *A table of the pins' names read by `smlm` before it writes.* Rejected: the load is the one judge of a name, and its refusal arrives within the same command.
- *A count of failed starts in flash, or a start that skips the slot after a failure.* Rejected: the first wears the flash and needs a flash routine; the second is a second policy beside the mark rule, which already ends a failure in a place where `smlm run` works.
- *The 1200-baud touch, or a command on the console.* Rejected: a terminal program can trigger the first by accident (section 23), and the second makes the console an input.
- *A firmware update keeps the program*, the firmware's file covering no byte of the slot, as the study proposed. Rejected: a board with an old program in its slot would start it the moment the firmware arrives, on whatever is wired now; the slot's state after an update would rest on how the chip's loader treats units a file does not name, which is unverified; and the person who updates is at the computer that holds the program.
- *No rule on the writer's order*, the digest alone telling a cut write, as the consultation advised (`records:reviews/2026-12-24-app-slot-consult-astra-high.md@1641f7a`). Rejected for the reason under "Who writes the slot"; the cost is one more erase command for each write, which F1.1 measures.

## Risks and open questions

- **That the chip's loader erases the header's unit when the firmware's file names it with erased bytes** is unverified on the RP2040; plan item F1.5 shows it on both boards, with a slot written, the firmware dragged and the report read. Whether a firmware update keeps or removes the program is the owner's to confirm (tracker `firmware_update_clears_program`).
- **The writer** is settled by F1.1 (tracker `app_slot_through_the_loader`). How `picotool` is driven to keep header last, and what it costs in time, is F1.1's to show.
- **The archive carries `picotool`**, which uses libusb under the LGPL, as a separate program. The owner decides (tracker `picotool_in_the_archive`).
- **The ready-made firmware runs an image that nothing authenticated.** Section 3 names the ready-made firmware's slot beside the firmware build and the platform as a way an image is accepted, for development boards only. The owner confirms that wording (tracker `slot_trust_statement`).
- **A board that faults in firmware waits in its loader.** If the first hour with a person shows that this confuses, the remedy is a start that skips the slot, weighed then.
- **Other chips.** An nRF52840 board with a UF2 bootloader and an ESP32 with its serial loader each have a loader that can play this part; boards with a probe use the probe. Each needs its place in `spec/slot` and a small writer in `smlm`, after 0.1.
