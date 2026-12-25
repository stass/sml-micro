# 28 The app slot and the ready-made firmware

## Decisions every reader needs

- **The slot is a catalog entry kept in flash.** A fixed place in the board's flash holds a small header and, after it, one image. The header states what a catalog entry states and a firmware build would otherwise compute: the image's length and its SHA-256 digest (section 10). At every start the ready-made firmware turns the header into a selection of one entry and calls `smlm_load`. Nothing else decides whether a program runs: a write that was cut short, an image this firmware cannot run and a pin the board lacks are each a refusal the loader already has.
- **The firmware writes no flash and reads nothing from the computer but one request.** The chip's own loader writes the slot while the firmware is not running, so an image never changes under an engine and runs from flash in place. The one request is the reset interface's: enter the loader (section 23); the console's line coding, which a USB console must accept, is taken and ignored. The request is answered in the USB interrupt handler, which no program can mask, and no device of the board's table reaches it, so a program can neither block it nor ask for it.
- **A program runs whole or not at all.** Whoever writes the slot removes the header before touching the image and writes it once the image is whole, and the loader compares the digest at every start. After a write that was cut, the board starts the earlier program whole, the new one whole, or none.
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
- The chip's loader, driven by `picotool`, writes the slot: 400 of 400 round trips with 16 KiB on the KB2040, median 1.96 s, longest 4.70 s (`records:measurements/2026-12-24-loader-round-trips-with-a-limit-kb2040.md@22bc54a`). The request into the loader has a limit of 3 s after which `smlm` ends it, and the host's list of devices, not the command's end, says whether the board is in its loader: about one request in two hundred is obeyed and hangs on the host as it leaves (tracker `rp2040_picotool_reboot_hang`). The slot is stated so that a firmware could write it as well ("Who writes the slot").

The requirements, each with what breaks without it:

| Requirement | Without it |
|---|---|
| A program survives power off and starts by itself | The LED blinks only while the computer is attached |
| A cut write, foreign content and an image the firmware cannot run are each refused and named, never run | A half-written program runs, or the board is silent |
| A wrong program cannot take the board away | The common disaster of other systems: an erase of the whole flash to get back in (the study, "What people complain about most") |
| `smlm` knows what it is about to write to | A person's other board, or another firmware's data, is overwritten |
| A fault is shown as a file and a line | "It stopped blinking" |
| A stopped program stays stopped at power on | A motor that should not turn starts again |

Left out, since the case needs none of them: several apps on a board, a rollback to the earlier program, a file system or a drive for apps, running from RAM, a load while a program keeps running, a program's own output on the console (it follows the streams of M9b), firmware updates by `smlm`, and wireless loading.

## Overview

### The slot

The slot is a range of flash at a place that `spec/slot` fixes for each chip, the same on every board of that chip, above the firmware's own range and aligned to the flash's erase unit. The firmware's link fails if the firmware reaches the slot. The firmware covers the header's erase unit with erased bytes and no other byte of the slot, as part of what it is linked to put into flash, so a board that has received its whole firmware has no program, whatever its flash held before and whichever way the firmware came: a reused board never starts an old program on pins that are now wired to something else. The slot's capacity is a named bound of `spec/slot`, several times the largest image expected and within the smallest flash a supported board has.

The slot holds a **header** in its first erase unit and the **image** from the second on. The header names its format and states the image's length and digest; `spec/slot` states its layout. It holds nothing else: no pin, no name, no version of the image and no count. The image is the image as `smlmc` built it, byte for byte, so one artifact is built, verified, stored, loaded and traced (section 13).

A slot is in exactly one of three states, decided from the header's bytes alone:

| State | The header's first erase unit holds | Meaning |
|---|---|---|
| **none** | Erased flash | No program: a board that has just received its firmware, or `smlm stop` |
| **foreign** | Anything else that is not a header of this format, or a header whose length exceeds the capacity | Bytes that something other than this release's `smlm` wrote there, or a header whose own write was cut |
| **present** | A header of this format with a length within the capacity, and erased flash after it | An entry for the loader |

The decision is a pure function of the header's bytes, reads no byte of the image, and uses checked arithmetic for the one range it computes. Only the loader reads the image (section 10's chokepoint stays as it is).

### Who writes the slot

A writer keeps one rule, **header last**: it erases the header's unit, and touches the image only when that erase has completed; it writes the header only when the image is whole. While any unit of the image is being erased or written, the header's unit is therefore erased and the slot is **none**. A cut during the header's own erase or write leaves that unit in an unknown state, which the start decision and the digest judge like any bytes: only the exact header of an image that lies whole in the slot passes, the earlier program's before the erase took hold and the new one's once its write did. So a cut write leaves the earlier program, the new program or no program, and never a part of either. What a command that failed left behind is not known to `smlm` until the board reports (section 23 makes the same point for its runner).

The rule is needed beside the digest for one reason: an erase or a write that loses power can leave bytes that read one way at one time and another way later, and two successive builds of a program share most of their bytes, so a digest alone could pass once over an image unit in that state, and the engine would then read bytes that change under it. With header last, a unit of the image is in that state only while no header stands. The rule assumes of the flash that a unit whose erase or write completed reads the same from then on. Whether the boards' flash parts can be left in such a state at all is not established; the rule is kept because it costs one erase command, which F1.1 measures. The header's own unit can be left in that state, and the slot may then read differently from one start to the next; each reading is one of the three outcomes.

- **The chip's loader.** `smlm` asks the running firmware to enter the loader, and the loader erases and writes as `smlm` tells it, through `picotool`. One function of `smlm` builds every `picotool` command that erases or writes, and each names an explicit range that lies inside the slot, since `picotool`'s erase without a range erases the whole flash. Each command also names the one device it is for, by the USB bus and address that the host's list gives, and `picotool` passes over every other device without opening it [picotool 2.3.1, `main.cpp`, lines 10243 and 10244]. The firmware is not running while the slot changes, so it needs no flash routine, no protocol and no input, and section 23's rule that the firmware sends no flash command stands. It works alike when the firmware has failed.
- **The firmware, over USB serial**, should F1.1 rule the loader out. The firmware then ends its engine, so that the loan of the image's range is over (section 10), writes by the same rule with interrupts and XIP handled as tracker `rp2040_flash_write_xip` states, and restarts the board. That path adds a frame format with a fuzz target, a flash routine and console input to the firmware, and section 23 changes before it is built; the slot, the start and every message stay as stated here.

Either way a new program runs after a restart of the board, into a fresh engine. No program is replaced while it runs.

### The file a person drags

Each board has one file, `smlmicro-RELEASE-BOARD.uf2`, such as `smlmicro-0.1-kb2040.uf2` or `smlmicro-0.1-pico.uf2`, in the UF2 format [H50] that the chip's loader takes on the drive it shows. `picotool` makes it from the linked firmware, and the release and the board of its name come from the identity line. Since the header's unit is in the firmware, the file holds it with no step of its own, and a firmware that `picotool` loads clears the slot just the same.

The loader takes the file by the numbers of its blocks, 256 bytes of flash each. It drops a block of another family than the RP2040's, forgets what it has when the stated count changes, writes a block that comes again only once, and restarts the board when each number has come [H16, 2.8.4.2]. It erases a sector once for each sixteen numbers, the sector of whichever of them comes first [H24, `bootrom/virtual_disk.c`, lines 205 to 216; the same in the ROM of revision B2]. A file with a gap, as this one has between the firmware and the slot, is therefore right only if sixteen numbers in order fill each sector but the last [H16, B.1.2, erratum E14]; otherwise the header's unit could be written without its erase. `picotool` fills the firmware's last sector with zero bytes for this reason [H20, `elf2uf2/elf2uf2.cpp`, line 306]. Flash that no block names keeps what it held.

The file gets its name only after a reading that shares no code with `picotool` has found the format's marks, the family, the numbers and their count, whole sectors, the firmware's bytes in every sector it touches and in no other, and the header's unit erased.

### At power on

The firmware starts as section 23 describes, then decides the slot's state. For **none** and **foreign** it starts no engine. For **present** it builds a selection of one entry: app number 1, required, the range and the digest the header states, and the ready-made firmware's policy. It calls `smlm_load` and, if the load succeeds, `smlm_start`.

The policy is the ready-made firmware's own and the same for every app: a request may name any entry of the board's table, no need is bound by policy, weight and cap have no ceiling, since one app has the whole board, and the memory ceilings are what the board's arenas hold (section 13, "Policy has the last word"). The policy binds no route, because the firmware has no other app and no host endpoint, so an image whose manifest has a route to either is refused by the loader's rule that policy and image agree (section 10, "Load").

The entry is required because the engine has nothing to run without it; a refused load therefore changes nothing, and `smlm_health` holds the refusal. What the firmware then reports follows from the load's phases (section 10, "Load"), with no rule of its own:

| The load refuses at | The report says | `smlm` tells the person |
|---|---|---|
| Storage and identity (the digest) | damaged | The program on the board is damaged. Run it again |
| The header: an image version, cost profile or import ABI that this firmware does not run | the rule | That this board's SMLMicro cannot run what this `smlm` builds, with the firmware's version from the identity line and `smlm`'s own, and the file to drag or the `smlm` to use. Two releases that agree in all three run each other's images, and nothing is refused |
| Policy: a name the board lacks, a kind that differs, a pin in use | the rule, the need's number, for a thing in use its holder, which is a need's number or the firmware, and for a missing name the table's names of that kind that the firmware does not hold itself, which its build holds to the report's bound | The line of the project file, the name asked for and the names the board has (section 13, "What a refusal says") |
| Any other phase | the rule | The rule's own words, and that this is a defect to report if `smlmc` built the image |

Whatever the outcome, the firmware goes on to its loop: it runs the engine if one started, feeds the watchdog on every pass, sleeps as section 23's idle does, and writes the report. A firmware with no program is a healthy firmware.

### The image runs in place

The engine holds the image's range in flash for its life and reads it through the XIP cache, as it reads an image linked into a firmware (section 23, "Images and flash"). The promise that the bytes stay unchanged holds by construction: the firmware has no routine that writes flash, and the loader writes only while the firmware is not running. No part of the image is copied to RAM. A copy would take the image's size, up to 60 KiB, from an arena whose floor is 128 KiB, and buy nothing.

### What the firmware says

The firmware writes a **report** each time a program on the computer opens the console, and again when what it states has changed. The report is lines of text, bounded in length and count, and `spec/slot` states them and the order they stand in. It opens with the identity line and ends with a closing line, and a reader takes it only whole: a report whose closing line has not come, or with a line out of place, states nothing. The firmware reads what a report says once, before its first line, and finishes that report whatever changes meanwhile; the change is in the next one. So a whole report never mixes two states, and every report ends, however busy the app. Only a console opened anew starts one before the last has ended. A newline goes before every identity line on the console, so that part of a line that went out earlier is not taken for its start. It says:

- the **identity line**: that this is SMLMicro, its version, the board's name as its table states it, and the slot's format;
- the slot's state, and for a present slot the digest its header states and the load's outcome as above;
- the app's state, which tells an app that was admitted from one that runs, and for each process slot its class's number, whether it is live, restarting or stopped, its restart count and its last end, and for a fault its name, the code offset of the step that faulted and those of its innermost callers, all from `smlm_health` (section 14); of an app with more process slots than the report's bound, the first ones and the count of those left out. Whether a live process runs or waits is not said: it changes at every turn, and each change would be cause for a report;
- that the app was stopped by an escalation, when it was.

The slot's format in the identity line names the whole layout that `smlm` must know before it writes: the slot's place, its capacity and the header. The identity line also lies in the firmware's flash at a place `spec/slot` fixes inside the firmware's first erase unit, which any other firmware written to the board replaces, as the very bytes the console shows. A board in its loader can therefore be asked the same question as a running one, and `smlm` has one reader for both. The identity line keeps its shape in every format, so a tool of another release can read it and name both releases; the rest of a report is read only when its format is the reader's own.

The report never waits and never repeats without cause. No writer of this firmware waits for room in the transmit buffer, as a test firmware's writers may (section 23, "Who may wait for room"): no run deadline would bound the wait, and a computer that stops reading must not stop the loop. The console's writer in this firmware takes what fits and returns; the port's writer that waits and feeds is not linked into it. Each pass of the loop does bounded work: one grant of the engine and at most one report. Each line states a fact, not an event, so a line that found no room in the transmit buffer is written on a later pass, and a reader that opens the console late misses nothing that still holds. The state a report was read from is kept until its closing line, in storage of fixed size that the bound on processes gives. A change is said at most once in a stated interval, by a report of what holds then, since a program that spawns workers changes its slots as often as it likes. It shows the last end of each process slot, not every end: a fault that a later one replaced before anyone read it is counted and not shown. So neither a program's faults nor its spawns can flood it.

The report holds no text from an image. A process is named by its slot and its class's number and a need by its place, and the fault's place is a number. `smlm` holds the image it built, finds it by the digest, and reads the places from its debug section, which `smlm run` has `smlmc` keep in the image (section 17). The line shown is the innermost one of the person's own file: that of the fault, or where the library faulted, that of the innermost call known to have led there (section 17), with the library's function and place and the person's own function after it. For an image without the section it shows the numbers and says so, and of a program with another digest it shows nothing but that it is another.

### What `smlm` learns, and how

| `smlm` needs | From a running board | From a board in its loader |
|---|---|---|
| That this is an SMLMicro board, which board, which version | The identity line on the console | The identity line read from flash through the loader |
| Where the slot is and how large | `spec/slot`, by the chip; never from the board | The same |
| The pins' names | The report's refusal line, when a name was wrong | Not needed: nothing is refused until the board runs |
| What the board holds and how it fares | The report | Nothing: the firmware is not running |

`smlm` never writes on the word of a running board alone. Every write passes through the loader, where `smlm` reads the identity line from flash before the first erase; with the serial writer the identity line on the console takes that place.

The firmware keeps pico-sdk's development USB identity, as the owner decided for the port (section 23, "Interfaces"), so a running SMLMicro board and a board running another program built with that SDK look alike on the bus. `smlm` therefore takes a running candidate into its loader and decides there. A board that turns out not to hold SMLMicro, or to hold one whose slot has another format, is restarted if it was running and otherwise left in its loader, and `smlm` says which file to drag onto it. A command that ends for another reason before its first erase restarts such a board as well, so that its program runs on; where it cannot, as when it is interrupted, it says that the board may be in its loader.

### The commands

`smlm new NAME` makes a directory with the blink example: the program, which is `examples/blink` in this repository, and a project file whose `[devices]` table names `D7`, a pin of the KB2040. The project file holds that table and nothing else: every size of the app is the build's to write (section 12, "Manifest"), and `smlm new` copies no figure that a person would then own. It needs no board, refuses a name that is taken, and changes nothing outside the directory it makes. The pin is the KB2040's because that board, the first that the whole way was tried on, has no plain LED of its own: its person wires one, as the page `docs/first-blink.md` shows, and `smlm run` then takes the project unchanged. On a board without that entry, the Pico among them, the first `smlm run` answers with the board's names, and the person writes the pin they wired, or `LED` for the one on the board. On a board whose own LED is a color LED, the KB2040 among them, `LED` is an entry of the kind `ColorLed.strip` (section 29): a blink that names it is refused with that said, and the rainbow of section 29 is that board's example with nothing wired. `smlm new` writes blink and no other program: the rainbow and the other examples are files of `examples/`, which a person downloads.

`smlm run` builds the project with `smlmc`, which verifies the image; finds the one board; takes it into its loader if it runs; reads the identity line; writes the slot; restarts the board; and reads the report until the slot's state and the load's outcome are known. It says that the program runs only after a whole report that states the digest it wrote. It then stays while the program runs, showing each fault that a later report adds as a file and a line where it can, until it is interrupted or nobody reads its words. Its end then sends nothing to the board, and `smlm` says that the program runs on. Once the program has stopped, no report can add anything, so the command ends. While it stays it holds the host's lock, since it reads the console that any other command would take away.

**The project is the directory that `smlm run` is started in.** Its one file `NAME.toml` is the project file, and `NAME.sml` beside it is the program; `NAME` is what the words call the app. No such file, two of them, or a project file without its program is refused with the names, and nothing is guessed: other programs may lie beside it, and none is taken in its place. Names that start with a dot are passed over. Nothing is written to the directory: the image goes to the command's own temporary directory and is gone with it.

**A build error is `smlmc`'s own.** `smlm` starts `smlmc` from an argument vector: the one in the directory of `smlm`'s own program, as an installation has them side by side, else the one that `PATH` finds. What `smlmc` writes goes where `smlm`'s own words go, unread and unchanged, and an exit status other than 0 is `smlm`'s, before a board is looked for. `smlm` judges the image again before it writes, as it does every image.

**The lines of the project file come from `smlmc` beside the image.** The image holds each need's name and the name it asks for, and no line of the project file, which only its reader knows. `smlmc build --places FILE` writes, as lines of text, for each need in the image's order its line, kind, field and the name asked for, and for each process class its line, slots and name and the line and figure of each of its memory keys, a mailbox's among them, line 0 being a thing that the file does not state. It is the one source of every line that `smlm` shows. A second reader of project files in `smlm` was rejected: two readers of one format differ sooner or later, and the wrong line is worse than none.

`smlm run IMAGE` is the same command for an image that is already built. It judges the image with the verifier, by the kinds of device that the boards of its release have, does everything after the build alike, and ends once the program runs, since it has no project whose lines it could show: a refusal or a fault is told by the report's names and numbers. The first word tells a board from this computer: `run` and `stop` are commands for the board, and `new` one that needs none, only as the first argument, and anything else there is an image to run on the computer (section 21). `smlm run` alone, in a directory that holds a file named `run`, could mean either and is refused with both spellings: `./run` for the image, another name for the file.

`smlm stop` takes the board into its loader, checks the identity line, erases the header's unit and restarts the board. It reports success only when the report then says **none**; otherwise it says that the program may still start at power on. After a success the slot is **none** at every later start, so no program starts. What a pin does before a program holds it is section 13's to state (tracker `pin_level_before_first_holder`), and this firmware adds nothing to it: it configures no entry that nothing holds. Whether a wired part is then off is the wiring's. `smlm stop` is not an emergency stop: until the board has restarted the program runs, and what a pin does while the chip is in reset is the hardware's.

Each command keeps the selection contract of section 23's runner ("What `make board` does on the RP2040"): it holds the host's one lock for the board, counts every device that the loading tool could select, before every command that changes a board and after every reconnection, and acts only on exactly one, a running board with the firmware's USB identity or a chip in its loader. The commands are board work of `smlm`, beside its running of images on the computer (section 21). Section 19 shows their lines.

## Invariants

| Invariant | Why it holds | What would break it | How it is checked |
|---|---|---|---|
| A program runs only if the loader admitted the range and digest its header states | The selection's one entry is built from the header and nothing else, and the loader refuses a range whose digest differs before it reserves anything | A second path to `smlm_load` in the firmware | Host test of the start decision; seed: the digest comparison removed, and the cut-write case starts |
| An image does not change while an engine holds it | The firmware links no flash routine; the loader runs only when the firmware does not | A flash routine linked into the firmware | The link check of section 23 that refuses one; seed: a call to the SDK's flash program routine |
| A program runs whole or not at all: after any cut the board starts the earlier program whole, the new one whole, or none | Header last and the digest ("Who writes the slot") | A writer that touches the image while a header stands | A model of the writer, cut between and inside its steps, the unit under operation holding any bytes: the start admits one of the three; seed: the image written before the header's erase, and a cut leaves a present header over a unit in an unknown state |
| The firmware reads nothing from the computer but the reset request | It never reads the console's receive buffer, and the control-request filter of section 23 admits one data request | A console reader added for convenience | Build check that only the reset handler and the line-coding request consume host data; seed: a read of the console |
| A program cannot enter the loader or keep the board out of it | No entry of the board's table reaches the watchdog, the reset or USB; the request is served in an interrupt handler above thread mode, which the firmware masks only around a console write of bounded length | A kind whose driver touches those registers; firmware code that masks interrupts without bound | Board test: the request is answered within a stated bound beside a program that spins, one that faults at every start and one that floods; seed: USB interrupt masked across a run |
| No text of an image reaches the console | The report's writer takes numbers and the firmware's own words | A name copied from a refusal value into a line | Host test of the report over an image whose names hold control bytes; seed: the asked name written into the refusal line |
| The firmware never writes flash and counts no starts | It has no routine to do so | As for the second row | The same link check |

## Concurrency and failure

One thread runs the firmware's loop and the engine; USB runs in its interrupt handler (section 23). The report is written from the loop alone, by the console's one producer. The slot is read once, before the engine exists, and by the loader during the load.

| Failure | What happens | What the person sees through `smlm` |
|---|---|---|
| Power is lost during `smlm run`, or the loader's write fails | The earlier program, the new one or none, never a part ("Who writes the slot") | That the write did not finish, and that what the board holds is not known until it reports; the next report says which |
| The header's own write is cut, or flash decays | **foreign**, or a digest that differs: nothing starts | The program on the board is damaged. Run it again |
| The slot holds bytes that this release's `smlm` did not write | **foreign** | The board holds no program that this SMLMicro can read. Run it again |
| The firmware is updated | The firmware covers the header's unit with erased bytes: **none** | No program on the board. Run it again |
| The copy of the firmware's file is cut | Any mix of the old firmware and the new one, and the earlier program still in its slot, since the header's unit is the file's last sector. A second copy to the same loader session goes on from the blocks it has, so a file of the other board, which can have as many blocks, would be mixed with the first | Nothing. The page of the download says it: unplug the board, enter its loader again and drag the file again |
| The image is one this firmware cannot run: another release's `smlm` wrote it, or the firmware was replaced by a way that kept the slot | The loader refuses its version, cost profile or import ABI | The firmware's version and `smlm`'s own, and what to do: use the `smlm` of the firmware's release, or drag the named file |
| A pin name the board lacks | The loader refuses at policy | The project file's line and the board's names |
| The program faults at once, at every start | Its process stops or restarts as its manifest says; restarts are bounded by the allowance, past which an escalation stops the app; its pins follow their end policies; the firmware stays up (section 12) | File and line of the fault, whether the process or the app stopped, and that the board is ready |
| A process runs out of stack, heap or scratch | A fault as in the row above | The fault's file and line, then the key of the project file that bounds what ran out, the figure the image holds and twice it as the figure to try (section 12, "Manifest") |
| The program loops or never yields | Fuel returns control to the firmware's loop; USB is served from its interrupt | Nothing special: the next `smlm run` works |
| The firmware hangs or takes a HardFault, whatever the cause | The watchdog's reset finds the mark and enters the chip's loader (section 23, "The watchdog rule"). A power cycle starts the firmware and the program again | After a write and a restart that `smlm` made: the board went back to its loader instead of starting, which without a held button means that SMLMicro itself failed, to be reported. Otherwise: a board in its loader with SMLMicro on it, which `smlm run` loads as usual. `smlm` names no cause it did not observe |
| The firmware fails before it arms the watchdog, or nothing answers | Only the BOOTSEL button brings the loader | Hold BOOTSEL and plug the board in |
| The USB controller stops answering while the loop still passes | Nothing detects it: the test firmware's run deadline, which caught it, is gone (section 23, "The feed") | Nothing answers: hold BOOTSEL and plug the board in |
| `smlm stop` is cut before the report says none | Not known | The program may still start at power on. Run `smlm stop` again |
| No board, two boards, or the count changes during a command | `smlm` sends nothing further | The count; once the board was changed, also that what it holds is not known until it reports |
| `picotool` is missing or older than the oldest version whose behavior was read | Nothing is sent | How to get it |
| `picotool` passes its time limit | `smlm` ends it with every process it started, and never leaves one behind that could still write | For the two requests that restart the board, nothing: the host's list of devices decides. For a write, as the first row |
| `smlm` is interrupted | It ends the running `picotool` first | The first row's words, if the board was changed |
| The program stops, by a fault or because its processes returned, while `smlm run` stays | The next report says so, and the command ends | Each fault, or that the program came to its end, and that the board is ready |
| The board is unplugged while `smlm run` stays | The console is lost and for a few seconds the list of devices has no board: the command ends, and nothing was written. A board that is back by then, reset or plugged in again, is listened to on, since nothing is sent to it and its report names its program | The board was unplugged. The program starts again when the board has power |
| The board is found in its loader while `smlm run` stays | The command ends | The board went into its loader; if nobody pressed a button, SMLMicro itself failed, to be reported. Run it again |
| The program needs more memory than the board has | The loader refuses before it reserves | The largest size of a process class, with its line where the file states it |
| `smlmc` refuses the program, or is not found | Nothing is sent to a board | `smlmc`'s own text and exit status; or that `smlmc` is missing |
| The board does not come back after a write | `smlm` stops waiting at its deadline | What was done and what was last seen; never "Running" |

The ready-made firmware keeps section 23's mark rule and drops the test firmware's run deadline: it feeds the watchdog on every pass of its loop for as long as it runs. A firmware fault thus costs one start, not a loop: after it the board waits in the loader for a person. A board left alone that meets such a defect stays there until its power is cycled; that is the stated cost, and it suits a board on a desk.

## Interfaces

- **`spec/slot`** states, for the firmware and for `smlm`: the header's layout; the slot's place and capacity for each chip; the place and bound of the identity line; the report's lines; the slot states. Both sides are generated from it.
- **Section 10** gains nothing: the selection, the entry and the refusals are its own. A device's catalog is made by the firmware build or, in the ready-made firmware, from the slot at each start.
- **Section 14**'s health report gives, for a process that last ended by a fault, the code offset of the step that faulted and those of its innermost callers.
- **Section 23** keeps the reset interface, the mark rule and the control-request filter for the ready-made firmware, which is a development firmware in that section's sense.
- **`picotool`** is run as a program, with arguments `smlm` builds, and its output is read as untrusted input.

## Security

The computer that the board is attached to controls the board: through the chip's loader it can replace the firmware itself. The slot gives it nothing more. The ready-made firmware runs an image that nobody signed, as the owner decided on 24 December 2026 for hobby boards, and section 3 states what that means: whoever can reach the board's USB can replace its program, and the image is untrusted as ever. The header's digest shows that the image is the one its writer meant, never who the writer was, and the ready-made firmware authenticates nothing. It is a development firmware. That an image came from the trusted compiler and passed the verifier is an assumption about whoever wrote the slot: `smlm run` meets it by building and verifying before it writes, as the person who runs a file with `smlm` on a computer vouches for it (section 21), and nothing on the board can tell a slot that `smlm` wrote from one that another tool wrote with a header to match. The assumption travels with the board: a board that changes hands starts what its slot holds at the next power on, until a firmware file or `smlm stop` clears it. Admission still runs every rule a step relies on, at every start (section 10), and section 3's limits stand, so this is not a firmware for images from strangers. A firmware built for a product has no slot, and gets none by default: the start decision is a part that the ready-made firmware alone links, and the link check refuses it in every other firmware (section 23, "Security").

On the board, the untrusted inputs are the header, which the start decision bounds, and the image, which the loader judges as it judges every image. The firmware takes no bytes from the console, and section 23's filter bounds control requests.

In `smlm`, everything from a board is untrusted: the identity line from flash or the console, the report, and `picotool`'s output. Each is bounded in bytes, lines and time and parsed by a reader with a fuzz target; text reaches the terminal only through the escaping funnel. A report cannot make `smlm` write: the slot's place comes from `spec/slot`, the target is the one candidate counted before and after each reconnection, and the identity read in the loader gates the first erase. A board that lies in its identity line can at worst have its own slot written. The firmware names no USB serial number and `picotool`'s own tracking runs code on every candidate (section 23), so what ties the commands to one board is its attachment: the identity read and every command after it name the bus and the address of the loader that was read, and the count before each command refuses a loader of another attachment. Another chip in its loader is written only if it takes the very address between a count and the command after it, which takes a hand at the connector within that moment; it then loses the slot's range of its flash. This is a residual that holds up the release until the owner accepts it or a selection by attachment closes it (tracker `smlm_board_selection_race`).

A web page that the person lets reach the console can read the report and send nothing that the firmware reads. A page that is let reach the vendor interface can ask for the loader, as any program on the computer can; that grant is the person's. `smlm` starts `smlmc` and `picotool` from argument vectors, never through a shell.

## Verification

Each case is paired with the seed that shows the code under test ran.

| Case | Passing result | Seeded failure |
|---|---|---|
| The start decision over erased, random, short, oversized and valid headers (host) | none, foreign, foreign, foreign, present with the stated range | The capacity bound removed: the oversized header yields a range outside the slot, which the test and the sanitizer catch |
| A slot whose image differs from its header's digest in one byte (host, board) | Reported damaged; nothing starts | The digest comparison removed: the app starts |
| A write cut between and inside its steps, over a shorter and a longer earlier program (host model of the writer, the unit under operation holding any bytes; board for three cuts) | The earlier program whole, the new one whole, or nothing starts | The image written before the header's erase: a present header stands over a unit in an unknown state |
| An image with a minor version the firmware does not run; a request for a name the board lacks (board) | The two refusals, each with its fields | The report's refusal line dropped: `smlm` times out with no outcome |
| Blink from `smlm run`, then a power cycle (Pico, KB2040) | The pin toggles after each; the report names the digest written | An erased slot: the report says none, and the test fails |
| Every refusal of a report, in words, for a project whose lines are known (host, reports made by the reader's own grammar; board for the pin that is not there, the pin in use and the memory) | The whole text, with the line | The line of the next need taken: the wrong line |
| A program that does not compile (host, with a stand-in for `picotool`) | `smlmc`'s text and status; no command was sent | The status of the build not looked at: a write is recorded |
| An interruption while `smlm run` stays (host, board) | No command after the restart; the slot as written; the words that the program runs on | The slot's header erased as the command ends: the model records a change |
| `smlm stop`, then a power cycle | The report says none and no program starts | Stop that restarts without erasing: the pin toggles |
| A program that divides by zero at once | The fault's file and line, then the escalation; the reset request is answered | The code offset zeroed in the report: the wrong line |
| A program that spins; a firmware built to fault after its start | The reset request answered within the bound; the board found in its loader and loaded | USB interrupt masked across a run; the mark not written: the board loops and the test's deadline ends it |
| Two candidates attached; a board of another firmware (host, with a stand-in for `picotool`) | Nothing is written; the counts or the file to drag are named | The identity check removed: the stand-in records an erase |
| Every erase and write command `smlm` can build (host) | Each names a range inside the slot | A command built without its range: the check on the one builder refuses it |
| A slot with a program, then the firmware's file (board) | The report says none | The firmware linked without the header's unit: the link check and the reading of the file refuse it |
| A console that takes few bytes at a time or none (host); a program that opens the console and does not read it, beside reports that go on (board) | The loop keeps passing, the next reader gets a whole report, and the reset request is answered within the bound | The waiting writer linked in: the link check refuses it |
| The readers of the identity line, the report and `picotool`'s output under fuzz; a report with control bytes | No crash; escaped output | A known finding replayed from the corpus |

`spec/slot` carries a broken sample for each rule of the header and each line of the report. The board cases join `make board` for the RP2040.

## Costs

| Operation | Cost | Least possible | Counting test |
|---|---|---|---|
| A start with a program | One read of the header; one SHA-256 pass over the image, the load's own; no copy of the image | The same: the digest is what binds the header to the bytes | The boot report's count of bytes digested equals the image's length |
| RAM for the image | None | None | The arena's use equals that of the same app linked into a firmware |
| RAM for the app | All that the board has left beside the firmware and the engine's tables: at least 128 KiB of the RP2040's 264 KiB, the floor that the firmware's link holds | What the firmware itself needs | The link's floor; a board case reads the share that the engine was given |
| Flash writes by the firmware | None | None | The link check |
| `smlm run`, after the build | Two USB reconnections and the write of the header's unit and the image's units; unmeasured until F1.1, which measures a small image and one of the slot's capacity against a median of 3 s | One reconnection, with the serial writer | F1.1's record, then a board test that fails above the bound |
| Flash wear | By the firmware, none. By a write, the erases that the loading tool makes, which F1.1 counts | One erase of each unit written | F1.1's record |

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
- *A firmware update keeps the program*, the firmware's file covering no byte of the slot, as the study proposed. Rejected, and so decided by the owner on 24 December 2026: a board with an old program in its slot would start it the moment the firmware arrives, on whatever is wired now; the slot's state after an update would rest on how the chip's loader treats units a file does not name, which is unverified; and the person who updates is at the computer that holds the program.
- *A maker of the file of our own, or a file without a gap.* Rejected: `picotool` converts what the firmware's link puts into flash, so the header's unit needs only a place in the link, and it keeps the loader's rule for whole sectors. A file that fills the gap from the firmware to the slot would erase and write 1 MiB for one sector.
- *No rule on the writer's order*, the digest alone telling a cut write, as the consultation advised (`records:reviews/2026-12-24-app-slot-consult-astra-high.md@1641f7a`). Rejected for the reason under "Who writes the slot"; the cost is one more erase command for each write, which F1.1 measures.

## Risks and open questions

- **That the chip's loader erases the header's unit when the file is copied onto its drive** is read from the ROM's source and not yet seen on a board: on the KB2040 the file was loaded with `picotool`, which erases by address and not by a block's number (tracker `firmware_file_copied_onto_the_drive`).
- **The writer** is settled by F1.1 (tracker `app_slot_through_the_loader`). How `picotool` is driven to keep header last, and what it costs in time, is F1.1's to show.
- **The archive carries `picotool`**, which uses libusb under the LGPL, as a separate program. The owner decides (tracker `picotool_in_the_archive`).
- **A board that faults in firmware waits in its loader.** If the first hour with a person shows that this confuses, the remedy is a start that skips the slot, weighed then.
