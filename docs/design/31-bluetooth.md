# 31 Bluetooth for programs: values that a phone reads and sets

## Decisions every reader needs

- **A value is a device.** What a program sees of Bluetooth Low Energy is a **value**: one number that the firmware keeps, a phone reads or sets, and one process holds. A value is a device of section 13 on a unit that is the radio. There are two kinds, told apart by who sets the value: `Bluetooth.input`, which the phone sets and the program reads, and `Bluetooth.output`, which the program sets and the phone reads and is told of when it changes. Everything section 13 gives a pin, it gives a value: the line in the project file, the refusals at load, one holder, the watch, the end, a product's policy and the fake on a desk.
- **The firmware answers the phone, and the program never does.** The radio's callbacks may not wait (section 30), so a phone's read is answered from the kept value and its write is stored and acknowledged before the program knows of it. The program is told by its watch and reads the value when it runs. So a program that is slow, busy, restarting or gone delays no phone, and the link is the firmware's, as section 30 requires.
- **The latest value wins, in both directions.** A value holds one number, not a queue. A phone that writes faster than the program reads leaves the last write, and a program that sets faster than the radio sends has the last value sent. Nothing is counted as lost, since a value is a state and not a message.
- **A value is one word.** It has at most four bytes, in a format of a closed list that its line states. The firmware stores a write only if its length is exactly the format's, so every stored value is a value of its type: a program parses nothing, and no bytes from the air reach it.
- **A value is stated in the project file**, one line of `[devices]` each, beside the pins: `color = { at = "BLUETOOTH", as = "rgb" }`. The table that the radio serves is made of those lines when the apps start, so it is there before any process runs and is untouched by a restart. The program states no table, no property and no identifier.
- **An identifier is derived from the name.** The build makes a value's 128-bit identifier from its kind, its name and its format, so nobody draws or copies one, and `color` as `rgb` has one identifier in every program. The phone shows the value under its name.
- **A program never names a peer, a connection or an advertisement.** The firmware advertises by itself while it has values and no phone, under the app's name. How many phones may connect is a number of the firmware and changes nothing a program writes.
- **At an end a value is as at the start**: an input is zero and an output has no reading, which the phone is told by a refused read. The next process finds nothing of the last one's.
- **Nothing is encrypted in 0.1, and the page for the lamp says so.** Anybody in radio range can read every value and set every input ("Security").

The names, where a value is stated, what a restart finds, pairing, the number of phones, the device's name and the phone app are the owner's to decide; "Risks and open questions" lists each with its options.

## Context and requirements

The owner decided on 24 December 2026 that phone connections are in 0.1, with a lamp set from a phone as the example, in which a lamp process that crashes leaves the phone connected (section 20). Section 30 gives the port and what it offers a radio stack, and leaves to this section what a program sees.

One consult weighed the same questions from the same sources without this section's answers (`records:reviews/2026-12-24-bluetooth-surface-consult-astra-high.md@0e7c7c6`); where it chose otherwise, "Alternatives considered" says why this section did not.

**The case that judges it.** A hobbyist who has never written ML or C sets a lamp's color from a phone app, on ready-made firmware (section 28), and never writes C. A second example must fit: a sensor whose value the phone reads and is told of when it changes.

**What the radio's side allows.** In Zephyr v4.5.0 a write's callback runs in a thread that the stack chooses and should not block [H53, `include/zephyr/bluetooth/gatt.h` lines 233 to 236], and section 30 forbids every callback of Zephyr's to wait for the engine. So no design can let a program answer a read or accept a write: the firmware must hold what the phone reads and take what it writes. A table of services may be registered while the firmware runs [line 737 of that file; `subsys/bluetooth/host/Kconfig.gatt` lines 120 to 124], which a ready-made firmware needs, since it is not rebuilt for a program. Zephyr's defaults are one connection, one paired peer and no buffers for long writes [`subsys/bluetooth/Kconfig` lines 105 to 110; `subsys/bluetooth/host/Kconfig` lines 824 to 828; `Kconfig.gatt` lines 25 to 31].

**What others make a beginner write** (`records:research/2026-12-24-bluetooth-surface-prior-art.md@0036bda`; appendix C, [R1] to [R4]):

| System | For the lamp, a beginner writes | Where they get stuck |
|---|---|---|
| CircuitPython, `adafruit_ble` over `_bleio` [R1] | 33 lines: a radio, a serial service, an advertisement; a loop that starts advertising, waits for a connection and stops advertising; packets of the maker's own phone app read from the serial stream and tested for their class. A service of one's own is a class with three 128-bit identifiers written out and a mask of properties | Writes longer than 20 bytes to the serial service, its buffers and timeouts, a write refused with a permission error on a custom service. The program holds the link: an exception ends both |
| MicroPython, `bluetooth` [R2] | 103 lines for a thermometer: event numbers and flag masks as constants, a table of nested tuples, a handler chosen by event number, advertising again after each disconnect, `struct.pack` | Values cut at 20 bytes by default, a notification that fails with a number, events that stop |
| MicroPython, `aioble` [R2] | 69 lines: two asynchronous tasks, one of which advertises again after each connection | Asynchronous code before the first light, and the library's installation |
| ArduinoBLE [R3] | 89 lines: two identifiers copied from the example, a mask of properties, seven calls to set up, a loop that polls for a central, its connection and a write | Encryption (the most discussed issue), fast-changing data, a subscription that tells nothing, a disconnect that is not seen. The example waits for a serial monitor, so on a battery it never advertises |
| Zephyr [H53] | C: a table of macros with an identifier, properties, permissions and two callbacks for each value, the advertising data, a configuration file, and a build of the firmware for every change | It is firmware |

Taken from them: MicroPython's local value, which the stack answers reads from and whose write event carries no data [R2, `docs/library/bluetooth.rst` lines 251 and 498 to 503], which is this design's value; typed values, as `adafruit_ble`'s integer characteristics and ArduinoBLE's `BLEByteCharacteristic` are; `_bleio`'s description of a value for a person; and open access as the default, which all three have. Different here: the table stands outside the program, so it outlives the program's processes; identifiers are derived; and there is no mask of properties, no advertising loop, no connection object and no event number.

**Requirements**, each with what breaks without it:

| Requirement | Without it |
|---|---|
| The lamp and the sensor are each a project file and a program of some fifteen lines, with no identifier, property, advertisement or connection in them | The hobbyist copies what they cannot read, as in every system above |
| A phone's read and write are served with no turn of a process | A callback of Zephyr's waits for the engine, which section 30 forbids; a busy app drops the phone |
| The table of values does not depend on a process being alive | A restart changes the table under a connected phone, and the owner's case fails |
| What reaches a program is a value of its type | Every program parses bytes from the air, and a malformed write faults it |
| The next holder finds nothing of the last one's (section 13) | A value that made a process fault is handed to the process that restarts, which faults again |
| Nothing of Zephyr or of Bluetooth's attribute protocol reaches a program or `smlmicro.h` (section 3) | Programs that run on one radio stack only |

## Overview

### The lamp

The whole project file and the whole program:

```toml
[devices]
led = "NEOPIXEL"
color = { at = "BLUETOOTH", as = "rgb" }
```

```sml
(* A lamp whose color a phone sets. *)

datatype message = Changed

fun shine (led, color, inbox) =
  case Process.receive inbox of
    Changed =>
      ( ColorLed.set (led, 0, Bluetooth.color color)
      ; ColorLed.show led
      ; shine (led, color, inbox) )

fun main ({led : ColorLed.strip, color : Bluetooth.input}, inbox) =
  ( Process.watch (color, inbox, Changed)
  ; shine (led, color, inbox) )
```

The person loads it as they load `blink` (section 28), and the tool says under which name the board is seen and which values it has. In a phone app that shows a Bluetooth device's values they pick the board by that name, find the value called `color`, and write `FF8000`: the LED is orange. They wrote no identifier and started no advertising, and the program has no line about a connection.

The program takes neither answer of the LED, as section 29's rainbow does: a color that finds the last frame still on the wire is skipped, and one LED's frame is out in a third of a millisecond. `Bluetooth.color color` answers the value as it is at that call, as often as it is asked, so a program that must not skip can try again without having kept anything: a lamp of many pixels, whose frame is on the wire for milliseconds, sets its strip's watch to the same message, remembers the color it last showed, and draws when the value differs.

**A lamp of one color.** A board without a color LED dims one of its own, and the lamp is the same program with another kind of light and another format:

```toml
[devices]
led = "LED1"
brightness = { at = "BLUETOOTH", as = "u8" }
```

```sml
(* A lamp whose brightness a phone sets, from 0 to 255. *)

datatype message = Changed

val step = 4000            (* nanoseconds of light for each of the 255 steps *)
val period = 255 * step    (* about a thousandth of a second *)

fun shine (led, brightness, inbox) =
  case Process.receive inbox of
    Changed =>
      ( Pwm.set (led, period, Bluetooth.get brightness * step)
      ; shine (led, brightness, inbox) )

fun main ({led : Pwm.output, brightness : Bluetooth.input}, inbox) =
  ( Process.watch (brightness, inbox, Changed)
  ; shine (led, brightness, inbox) )
```

The person writes `80` to the value called `brightness`, and the LED is at half. This is the first lamp that is built: on the nRF54L15's board a PWM output reaches two of its LEDs, so the person needs the board and a phone and nothing else (section 24, "Devices"). The lamp of colors above needs a strip, a level translator and 5 V on that board, and follows it.

A fault ends a process and, unless its project file asks otherwise, leaves it ended (section 12). A lamp that is to start again says so, as any process does:

```toml
[[process]]
entry = "main"
on_fault = "restart"
restart_limit = 3
restart_window_ms = 60000
```

### The sensor

```toml
[devices]
probe = "A0"
temperature = { at = "BLUETOOTH", as = "i16" }
```

```sml
(* A thermometer that a phone reads, and is told of when it changes. *)

datatype message = Tick

(* The probe gives 0.5 V at 0 degrees and 0.01 V more for each degree.
   The value is in hundredths of a degree. *)
fun hundredths microvolts = (microvolts - 500000) div 100

fun measure (probe, temperature, inbox) =
  case Process.receive inbox of
    Tick =>
      ( Bluetooth.set (temperature, hundredths (Analog.microvolts probe))
      ; measure (probe, temperature, inbox) )

fun main ({probe : Analog.input, temperature : Bluetooth.output}, inbox) =
  ( Process.sendEvery (inbox, Time.fromSeconds 1, Tick)
  ; measure (probe, temperature, inbox) )
```

The phone reads `temperature` whenever it likes and gets the last number set. A phone that asked to be told is sent the number when a `set` changes it, and nothing when a `set` repeats it, so a program may set on every tick.

**With nothing wired.** The probe is a part that the person buys and wires, and it must work at the board's supply. On a board whose chip measures its own temperature the example needs no part, with a kind that section 29 leaves out of 0.1; whether it is admitted is the owner's ("Risks and open questions"). The phone's side and the value are the same either way.

### What a value is

A value is storage of the driver's, outside every arena (section 30): one word, and whether it holds a reading. The phone and the program each see it whole or not at all, since one word is exchanged in one step.

| | `Bluetooth.input` | `Bluetooth.output` |
|---|---|---|
| The phone may | write it, with an answer to each write, and read it back | read it, and ask to be told |
| The program may | read it | set it |
| From the start of the apps and after each end | it is 0 | it has no reading: the phone's read is refused |
| A change by the other side | the device signals (section 13, "A watch") | the phone is told, if it asked |

**Operations.** All are calls of one step, each at a driver's price of 1.

| Operation | Answers |
|---|---|
| `Bluetooth.get input` | `i32`: the value as a number |
| `Bluetooth.color input` | `u32`: the same value as a color of section 29, for the format `rgb` |
| `Bluetooth.set (output, number)` | `Ok ()`; or `Err Bluetooth.Set.Range` for a number outside the format, having changed nothing |

Neither read can fail and neither takes anything away: a value has no `Empty` and no `Busy`, and a hint with nothing new behind it reads the value that was already there. A value is quiet as soon as it is reset, which is what section 13 asks of a kind whose operations cannot fail.

**Formats.** A line's `as` is one of a closed list, and it has no default:

| `as` | The program's number | On the air |
|---|---|---|
| `bool` | 0 or 1 | one byte, 0 or 1 |
| `u8`, `u16` | 0 to 255, 0 to 65535 | one byte, two bytes |
| `i16`, `i32` | the type's range | two bytes, four bytes |
| `rgb` | 0 to 0xFFFFFF, red in the high byte | three bytes: red, green, blue |

Numbers of more than one byte go low byte first, the order of Bluetooth's own values (unverified against the specification's text, of which appendix C has no copy). A color goes red first, so that a person writes `FF8000` as they write a color anywhere else. The list, each format's bytes and the limits are facts that the build, the firmware and the tool that prints a value must agree on, so `spec/bluetooth` states them and nothing here repeats them.

### The line in the project file, the identifier and the name

A value's line is a line of `[devices]` as section 13 defines it: `at` is the radio's name in the board's table, `as` a parameter of the kind, and the key the field of the process's record. The build checks it as it checks a pin's line, and a forgotten line is met at the desk.

**The identifier.** The kind has one more parameter, which nobody writes: a number of 32 bits that the build derives from the kind, the key and the format, and writes into the request as it writes a default. The firmware places it in a 128-bit base that `spec/bluetooth` states, as Bluetooth places its own short identifiers in one base (unverified against the specification's text). So an identifier is a function of what the line says:

- nobody draws one, copies one from an example, or shares one with every other sketch made from that example;
- `color` as `rgb` is one identifier in every program, so a phone app or a page written for it once serves every lamp;
- a value that is renamed or given another format is another value to the phone, which is true.

The number is the kind's identity (section 13), so the rule that a device has one holder refuses two values of one identifier on one radio, in one app at the build and across apps at load, with both named. Two different lines whose numbers collide are refused the same way and one is renamed; the build says so. All values stand in one service, whose identifier `spec/bluetooth` states and the advertisement carries, so that an app can find the boards that have values.

**What the person at the phone sees.** Beside each value the firmware serves its name, which is the field's name from the image, and its format, in the two descriptions that Bluetooth defines for a person and for a program, for which Zephyr has a row each [H53, `include/zephyr/bluetooth/gatt.h` lines 1331 and 1362]. An app that shows a device's values shows `color` and not 32 hexadecimal digits. Whether each of the common apps shows both is a check with a phone in hand ("Verification").

**The device's name** is the app's name followed by four characters of the board's address, as `lamp-3F2A`: twenty lamps in one room are then twenty names, and the tool that loaded the app prints the name. An app's name too long for an advertisement is cut, and the tool prints it as cut. A product's firmware states its own name. No line of the project file states one in 0.1.

### The radio as a unit

The board's table lists the radio once for each kind under one name, `BLUETOOTH`, as a unit with a count of places for each, which is the count of values the firmware has storage for. The unit occupies no pad. A table without the entry refuses the app at load with the line that every missing name gets, so a lamp loaded on a board without a radio says that this board has no `BLUETOOTH`. A product's policy binds or withholds a value as it does a pin, and `smlm` on a desk binds it to the fake, whose script writes an input and reads an output: the lamp runs and is tested with no radio.

### The firmware's part

Everything that is not a value is the firmware's, done by the radio driver in Zephyr's contexts (section 30):

- **The table.** At the configuration of each value (section 13) the driver adds its rows. When every device is configured the firmware registers the table whole, then starts Zephyr's host, then advertises: Zephyr admits a registration before its host starts or after its settings are loaded and at no moment between [H53, `include/zephyr/bluetooth/gatt.h` lines 717 to 731], and a table registered first is the one its stored state is read against. A firmware whose apps hold no value starts no radio. The table changes only with the admitted apps, which change only at a start of the firmware.
- **Advertising** starts by itself, carries the service's identifier and the name, and starts again whenever a phone disconnects. No program asks for it or stops it.
- **The link.** A phone connects, reads, writes and subscribes with no turn of any process. With one phone connected the firmware of 0.1 does not advertise, so a second phone does not see the board until the first lets go.
- **Telling the phone.** A `set` that changes an output marks it as owed and returns; the driver's thread sends the value as it is when it sends. A phone that did not ask, or is gone, is owed nothing.

### Ends and restart

A value's reset (section 13) puts it back as at the start: an input is 0 and its signal is cleared, and an output has no reading. It touches nothing else: not the link, the advertising, the table or a phone's subscription (section 30). So when the lamp's process faults and restarts, the phone stays connected, and the new process finds the color 0. A write that the old process never read is gone, as is one it read and faulted on. A write that arrives after the reset is the new process's. A value that the old process set and that Zephyr already has is still sent; nothing recalls it, and nothing of it comes back to a program.

The kind has one end policy, so no line states one. Keeping a value over an end is left out ("Left out of 0.1").

### The options, shown whole

Two other designs are serious, and the owner judges all three by reading them. The programs of B and C are written in the forms of sections 13 and 19 and were not compiled.

**A. Values in `[devices]`, as numbers.** The lamp and the sensor above.

**B. A table of services in the project file, values as bytes.** The project file states what Bluetooth's own model states, and the program parses.

```toml
[devices]
led = "NEOPIXEL"

[bluetooth]
name = "lamp"

[[bluetooth.service]]
id = "(36 characters that a tool drew)"

[[bluetooth.service.value]]
field = "color"
id = "(36 more)"
phone = ["read", "write"]
bytes = 3
```

```sml
datatype message = Written

fun asColor (value : bytes) =
  case value of
    <<r:u8, g:u8, b:u8>> => SOME (Color.rgb (U8.toInt r, U8.toInt g, U8.toInt b))
  | _ => NONE

fun shine (led, color, inbox) =
  case Process.receive inbox of
    Written =>
      ( case Bluetooth.take (color, asColor) of
          Ok (SOME c) => (ColorLed.set (led, 0, c); ignore (ColorLed.show led))
        | _ => ()    (* nothing new, or not three bytes *)
      ; shine (led, color, inbox) )

fun main ({led : ColorLed.strip, color : Bluetooth.value}, inbox) =
  ( Process.watch (color, inbox, Written)
  ; shine (led, color, inbox) )
```

The sensor's table differs in `phone = ["read", "tell"]` and `bytes = 2`, and its program sets the value through a writer:

```sml
fun measure (probe, temperature, inbox) =
  case Process.receive inbox of
    Tick =>
      let val t = I16.fromInt (hundredths (Analog.microvolts probe)) in
        ignore (Bluetooth.put (temperature, fn w => Buffer.buildInto (w, <<t:i16le>>)));
        measure (probe, temperature, inbox)
      end
```

It serves any service that exists, a standard one or another maker's. It costs the hobbyist identifiers, a list of properties that can contradict the program, the bit syntax and a callback before the first light; and it costs the design a section of the image for the table, lent spans, and the question of what a half-read value is. It is the shape that values longer than a word will take beside A ("Left out of 0.1").

**C. A ready-made serial line, and the color picker of a maker's phone app.** The firmware offers one service, a pair of byte streams, as an existing kind.

```toml
[devices]
led = "NEOPIXEL"
phone = "BLUETOOTH"
```

```sml
datatype message = Arrived

(* The app's color packet: "!C", red, green, blue and a check byte. *)
fun packet (led, input) =
  parse input with
    <<0x21:u8, 0x43:u8, r:u8, g:u8, b:u8, _:u8>> of
    Done bits =>
      ( ColorLed.set (led, 0, Color.rgb (U8.toInt r, U8.toInt g, U8.toInt b))
      ; ColorLed.show led
      ; bits div 8 )
  | Need _ => 0
  | Bad (_, _) => 1

fun shine (led, phone, inbox) =
  case Process.receive inbox of
    Arrived =>
      ( region r limit 64 in
          ignore (Stream.take (phone, (fn input => packet (led, input)) at r))
        end
      ; shine (led, phone, inbox) )

fun main ({led : ColorLed.strip, phone : Stream.reader}, inbox) =
  ( Process.watch (phone, inbox, Arrived)
  ; shine (led, phone, inbox) )
```

The sensor sends a line of text each second, which the app draws:

```sml
fun measure (probe, phone, inbox) =
  case Process.receive inbox of
    Tick =>
      let val line = Bytes.fromString (Int.toString (hundredths (Analog.microvolts probe))) in
        ignore (Stream.send (phone, fn w => Buffer.buildInto (w, <<line:bytes, 10:u8>>)));
        measure (probe, phone, inbox)
      end
```

It adds no kind, and the phone has a real color picker. It costs the hobbyist a framed protocol, a region and a parser for a lamp; the phone cannot read the color back or read the temperature when it likes; a send that finds no room is the program's to handle; and the example rests on one maker's app and packet format. It is what a serial line over the radio will be when 0.1's set grows.

A is recommended: it alone meets the first requirement, and B and C are additions beside it, not replacements of it.

### Left out of 0.1

Each can be added without changing a program written for 0.1.

- **Values longer than a word**: text, records, bytes (option B's forms), and **a serial line** (option C).
- **Pairing and encryption** ("Security").
- **Connection and disconnection as events**: neither example needs them. They would be one more kind on the same unit, a device that answers whether a phone is connected and signals when that changes.
- **Several phones at once**, which changes a number of the firmware and nothing in a program.
- **A value kept over an end**, an end policy of the kind; **a first value other than 0**; **a unit and a scale** beside the format, so that an app shows 21.50 degrees and not 2150.
- **Standard services**, such as Bluetooth's own temperature, as further words of `as` that stand for the standard's identifiers.
- **A value that both sides set**; **indications**; **a name stated in the project file**; **an advertisement of the program's own**; the central role; loading a program over the radio (section 28).

## Invariants

1. **No callback of the radio waits for a program.** Holds because a read is answered from the value and a write is stored in it, each in one step that waits for nothing. Broken by a driver that asks the engine. Checked by section 30's progress case, with the engine thread held while a phone reads and writes.
2. **What a program reads is a value of the format its line states.** Holds because the driver stores a write only of the format's exact length, at offset zero, and for `bool` only 0 or 1, and a `set` only within the format. Broken by a driver that stores a shorter write over part of the word. Checked by the conformance cases of a write too short, too long, at an offset and prepared, each refused to the phone with nothing stored and no signal.
3. **The table does not change while an app runs.** Holds because it is made of the admitted apps' bindings and registered once. Broken by a reset that registers again. Checked by the lamp's fault case: the phone's handles serve after the restart.
4. **A process's end changes values and nothing else.** Section 30's invariant 5, with the value's reset as the only thing an end does. Checked by the same case and its seeds.
5. **The next holder finds nothing of the last one's.** Holds because the reset puts the value back as at the start. Broken by a reset that keeps the word. Checked by the fault case: the new process reads 0, and the phone reads 0 or is refused.
6. **One identifier, one holder.** Holds by section 13's rule over the kind's identity. Checked by a load of two apps with one value's line, refused with both named.

## Interfaces

- **To programs:** the structure `Bluetooth` with its two kinds and three operations, made from one declaration in `basis/kinds` as every kind's is.
- **To the project file and the image:** a line of `[devices]`; in the image a need with a request, as for a pin. No section, instruction or load step is added.
- **To the driver:** section 13's table of the two kinds, and section 30's six requirements.
- **To the person:** the name, each value's name and format on the air, and what the loading tool prints.
- **`spec/bluetooth`:** the service's identifier, the base, how a line's number is derived and placed, the formats with their bytes and the limits.

**What this section asks of others.**

- *Section 13* gains two sentences: a declaration may state that a parameter's default is derived by the build from the line's key and the line's other values; and a driver is handed, at a device's configuration, the field's name, which the image's need holds.
- *Section 30*, "What the port offers a radio stack", requirement 4, speaks of a report for each acceptance: no operation of these kinds is accepted and reported later, so that half applies to kinds with a long operation, of which 0.1 has none. Its lamp case faults the lamp "with an operation of its own outstanding" and seeds "a driver that keeps the old outcome": under this section the fault falls while a write that the lamp has not read is in the value, and the seed is a reset that keeps the word.
- *Section 28*: the loading tool prints the device's name and the values. It reads the values from the image and needs the name's four characters from the firmware's report, a bounded field and no text. The firmware needs the app's name where it advertises; whether an image states that name or the load hands it over is not read here, and is sections 10's and 28's to say.

## Concurrency and failure

Three contexts touch a value: Zephyr's host thread, which serves the phone; the driver's thread, which sends what is owed; and the engine thread, in the kind's functions. A value is a word and a few flags, each exchanged in one step, so none waits for another and none sees half a value. A core that lacks such an exchange excludes the contexts itself (section 13, "The driver's side").

- **A write and a reset at once.** The write lands before the reset, and is gone with the old holder, or after it, and is the new holder's. Both are right.
- **A write while the program reads.** The program has the old value or the new one, and the signal that the write set brings it back for the new one.
- **Writes faster than the program.** The value is the last write; the signals merge (section 13).
- **Sets faster than the radio.** The phone is sent the last value. An output owed to a phone that disconnects is owed no longer.
- **No phone.** A `set` is stored for the next read. A program cannot tell whether anybody listens, and needs not.
- **The radio fails to start, or a notification is refused by Zephyr.** The values work as storage, the health report names the radio, and nothing reaches a program: no operation of these kinds has a case for it.
- **The app is stopped or runs out of restarts.** Its values are as at the start, the table and the link stay, and the phone reads 0 or is refused until the firmware is started again.
- **The firmware makes the port quiet.** It retires the radio (section 30); values need nothing of their own.

## Security

Section 30's trust model is unchanged: bytes from the air are parsed first by Zephyr's host and controller, native code with the firmware's whole authority.

**What reaches a program.** A number of the format its line states, and a signal. The driver's check of a write is its length, its offset and, for `bool`, its two values; Zephyr's configuration has no buffers for long writes, so none is assembled; that option is among those the port states and checks in the resolved configuration (section 30). No length, no text and no byte string from a peer reaches a program, and a program cannot be made to fault by a malformed write. The number itself is the phone's to choose: a program that divides by it, indexes with it or drives a motor from it checks it as it checks any input.

**What a program puts on the air.** Its values, the names of their fields and the app's name, each held to the grammar and the length of a name of an image (section 13).

**What anybody in radio range can do to the lamp of 0.1**, with a phone and a free app:

- see that the board is there, its name, and that it has values;
- connect, and by staying connected keep the owner's phone from finding the lamp;
- read every value and set every input, as often as they like;
- listen to what the owner's phone reads and writes, which is not encrypted.

The characters after the name do not change, so whoever saw the board once knows it again wherever it advertises.

They cannot load or read the program, change the table or the name, or reach anything that is not a value, short of a defect in Zephyr's host or controller. What their writes make the engine spend is charged to the app as any input's is, and what they make Zephyr spend is bounded by the firmware's configuration alone (section 30). So 0.1's values are for a lamp and a thermometer, and not for a lock, a heater or anything that must not be switched by a neighbor. The page that teaches the lamp says this where it tells the person to open the phone app.

**A phone that remembers the last program's table.** A phone addresses a value by its row in the table, and a new program can put another value in that row. Zephyr tells a phone that the table changed [H53, `subsys/bluetooth/host/Kconfig.gatt` lines 114 to 142]; whether each phone then asks again before it writes is unverified. What the firmware holds by itself is narrower: a write of a length that the row's format does not have is refused, so a color is never stored as a temperature, and a color written to another program's color is a color.

**Pairing is left out of 0.1**, and its design is its own decision of the owner's. Its likely shape is one more parameter of a value, which admits only a paired phone to it, and a firmware that lets a phone pair only for a short time after the board gets power, so that pairing takes a hand on the board. Pairing with no such limit and no number to compare encrypts the link and keeps nobody out, and offering it under the word "secure" would promise what it does not do.

## Verification

Each passing case is paired with a seeded fault that proves the code under test ran.

- **On a desk.** The lamp and the sensor, as written above, run under `smlm` with the fake: a scripted write of three bytes changes the strip's frame, and a scripted change of the probe gives one notification. Seed: a kind whose `color` answers the bytes in the air's order shows blue for red.
- **The value's conformance**, on a host with Zephyr's side faked: a read is answered and a write stored with the engine thread held; a write of a wrong length, at an offset, or prepared is refused and nothing is stored or signaled; of several writes the program reads the last; a `set` outside the format changes nothing; a `set` that repeats the value tells the phone nothing. Seeds: a driver that stores the first bytes of a long write; one that tells on every `set`. The driver's reader of a phone's write, with the bytes, the offset and the flags as Zephyr hands them, has a fuzz target on a host.
- **The line and the identifier.** The same line gives the same identifier in two builds and two programs; another name, format or kind gives another; a line without `as`, and one with a format outside the list, are refused with the key named; two apps with one value's line are refused at load with both named. Seed: a derivation that leaves the format out gives two values one identifier, and the load's refusal fires where the case expects none.
- **Copies and steps**, a counting test: a phone's write is copied twice, each time a word, and a read by the program is one step with no allocation. Seed: a driver that keeps a second copy.
- **The lamp on the board** (section 30's case): a write from the peer changes the lamp; the process faults while a write it has not read is in the value; the peer's next read succeeds on the same link and answers 0; the restarted process reads 0 and serves the next write. Seeds: a reset that drops the link; a reset that keeps the word, after which the new process shows the old color. On a board whose lamp is of one color the change is read as the wave's high time on the LED's pad, and the second seed shows the old brightness.
- **The sensor on the board**: the peer subscribes, is told once for each change and not otherwise, and reads the same number; before the first `set` and after a fault its read is refused. Seed: a reset that keeps the reading.
- **With a phone in hand**, recorded as a person's check and never as a pass of the suite: the board is found by its name in the apps the lamp's page names, on both phone systems; `color` is shown by name; `FF8000` gives orange; and after a program with other values is loaded the phone shows the new values.

## Costs

- **A program's read or set** is one step at the price of a pin's, with no allocation and no copy but the word.
- **A phone's write** is copied twice, into the value and into the process's register, which are section 30's two copies at their smallest; **a notification** once from the value into Zephyr's buffer.
- **A value** costs the driver its word, its flags and its identifier's number, and Zephyr four rows of its table for an input and five for an output, some 150 to 200 bytes in all on a 32-bit core by the sizes of Zephyr's rows; unmeasured (tracker `bluetooth_values_unverified`). The ready-made firmware has places for 8 inputs and 8 outputs.
- **A phone** costs Zephyr's connection with its buffers, which is in the board's figures for one phone (section 24). A second is unmeasured, and is why 0.1 has one.
- **A `set` that changes a value** makes one signal to the driver's thread, a kernel call whose masked stretch is among those section 30 has measured.
- **Flash**: the driver and Zephyr's host with its table support; no cost in an image beyond a need and a request for each value.

## Alternatives considered

- **A table of services in the project file with values as bytes, and a ready-made serial line** (options B and C above). Not taken for 0.1, each for what it makes the hobbyist write; both remain what 0.1's set grows by.
- **The table stated in the program**, as every surveyed library does. Rejected: the table would exist only while a process runs and be made again at each restart, under a connected phone; a device would be opened by the program, which section 13 excludes; and the ready-made firmware would learn its table from code that can fault.
- **A write delivered as a message that carries the value.** Rejected: a mailbox is bounded, so writes faster than the process need a rule for the full mailbox, and the phone's read back would need a second copy of the value in the firmware anyway. Section 13's devices tell by a hint for the same reason.
- **A value that is taken once, with `Empty` after it.** Rejected: a lamp whose `show` was refused would have lost the color it took, and every program would match a case that says nothing.
- **Two kinds that the firmware defines whole, a color that the phone sets and a percentage that the program sets, under three identifiers fixed in a specification** (the consult's recommendation). It needs nothing of section 13 and no derivation. Not taken: a thermometer, a switch or a second color would each wait for a release of the firmware, which is what the ready-made firmware exists to spare; the cost of the general form is two sentences of section 13 and one derivation in the build. It is put to the owner beside options A to C.
- **An input that refuses a phone's write until its holder has first asked for it** (the consult's), so that no write is answered while nobody will read it. Rejected: a phone that writes just after a restart is refused and must try again, which the person sees as a failure; and the answer to a write says that the value was stored, as `ColorLed.show`'s says that a frame was accepted.
- **A `set` that answers `Busy` while the last value is on its way to the phone**, with one report for each acceptance (the consult's). Rejected: the phone's read would answer an old value while a newer one is refused, and every sensor would handle a case that the next tick repairs anyway.
- **Identifiers drawn at random by a tool and kept in the project file.** Rejected: 36 characters that the person must not touch, that examples spread by copying, and that make the same `color` a different value in every project.
- **Identifiers derived in the firmware from the field's name.** Rejected: the image would not state what the phone sees, and the rule of one holder would need a second identity beside the request's.
- **One kind with a parameter for the direction.** Rejected: a `set` on a value that the phone sets would be an error found while running, where two kinds make it a type error (section 13, "What a device is").
- **A kind for each format.** Rejected: six kinds for one mechanism; the format is a fact of the wire, and a number serves every one.
- **Zeroes read from an output that has no reading.** Rejected: a thermometer whose process is gone would say 0.00 degrees.

## Risks and open questions

The owner's questions, each answerable alone, each a tracker item:

- **The names** (`bluetooth_surface_names`): `Bluetooth`; `input` and `output`; `get`, `color`, `set`; `Range`; `BLUETOOTH`; `as` with its six words. Alternatives: `Ble` for the structure and `BLE` for the entry, which the consult prefers; `setting` and `reading` for the kinds, named by what the phone does.
- **Where a value is stated** (`bluetooth_where_values_are_stated`): options A, B and C above, and the consult's two kinds that the firmware defines whole. Recommended: A.
- **What a restarted process finds** (`bluetooth_what_a_restart_finds`): nothing, as above; the last value; or the line's choice. Recommended: nothing, in 0.1.
- **Pairing** (`bluetooth_open_or_paired`): open in 0.1 and said plainly; or, as the consult recommends, a value encrypted unless its line says `open`, by a pairing that encrypts and recognizes nobody; or values for a paired owner alone. Recommended: open.
- **One phone or several** (`bluetooth_one_phone_or_several`). Recommended: one in 0.1.
- **The device's name** (`bluetooth_device_name`): the app's name with four characters of the address, or the app's name alone. Recommended: with the characters.
- **The phone app** (`bluetooth_phone_app`): the generic apps that show any device's values; a page of ours; or a maker's app with a color picker, which is option C. Recommended: the generic apps in 0.1.
- **The sensor with nothing wired** (`chip_temperature_kind`): the chip's own temperature as a kind in 0.1, so that the sensor example runs on a board alone; or the example as written, with a probe that works at the board's supply and three wires. Recommended: the kind.

Unverified, each with what settles it (tracker `bluetooth_values_unverified`): what a value costs in RAM; whether the common phone apps show a value's name and format; whether a phone that knew the last program's table sees the new one, and writes to no row of the old one, without being told to forget the board; and the byte order stated above. How the examples' lights exist on the first board is section 30's, "Lights and analog inputs", with what it leaves to measure.
