# 31 Bluetooth for programs: values that a phone reads and sets

## Decisions every reader needs

- **A value is a device.** What a program sees of Bluetooth Low Energy is a **value**: one number that the firmware keeps, a phone reads or sets, and one process holds. A value is a device of section 13 on a unit that is the radio. There are three kinds, told apart by who sets the value and what it is: `Bluetooth.color` and `Bluetooth.input`, a color and a number that the phone sets and the program reads, and `Bluetooth.output`, a number that the program sets and the phone reads and is told of when it changes. Everything section 13 gives a pin, it gives a value: the line in the project file, the refusals at load, one holder, the watch, the end, a product's policy and the fake on a desk.
- **The firmware answers the phone, and the program never does.** The radio's callbacks may not wait (section 30), so a phone's read is answered from the kept value and its write is stored and answered before the program knows of it. The program is told by its watch and reads the value when it runs. So a program that is slow, busy, restarting or gone delays no phone, and the link is the firmware's, as section 30 requires.
- **The latest value wins, in both directions.** A value holds one number, not a queue. A phone that writes faster than the program reads leaves the last write, and a program that sets faster than the radio sends has the last value sent. A value is a state and not a message, so nothing is counted as lost.
- **A value is one word.** It has at most four bytes, and the firmware stores a phone's write only if it is the value's whole encoding. So every stored value is a value of its type: a program parses nothing, and no bytes from the air reach it.
- **A value is stated in the project file**, one line of `[devices]` each, beside the pins: `color = "BLUETOOTH"`. The table that the radio serves is made of those lines when the apps start, so it is there before any process runs and is untouched by a restart. The program states no table, no property and no identifier.
- **An identifier is derived from the name.** The firmware makes a value's 128-bit identifier from its kind, the name of its field and its format, by a rule that `spec/bluetooth` states once. Nobody draws or copies one, and the same line gives the same identifier in every program.
- **A program never names a peer, a connection or an advertisement.** The firmware advertises by itself while it has values and no phone. How many phones may connect is a number of the firmware and changes nothing a program writes.
- **A value's reset puts it back as at the start**: a color or a number that the phone sets is zero, and one that the program sets has no reading, which the phone is told by a refused read. The next process finds nothing of the last one's.
- **Nothing is encrypted in 0.1, and the page for the lamp says so.** Anybody in radio range can read every value and set every one that a phone sets ("Security").

The names, where a value is stated, what a restart finds, pairing, the number of phones, the device's name and the phone app are the owner's to decide; "Risks and open questions" lists each with its options.

## Context and requirements

The owner decided on 24 December 2026 that phone connections are in 0.1, with a lamp set from a phone as the example, in which a lamp process that crashes leaves the phone connected (section 20). Section 30 gives the port and what it offers a radio stack, and leaves to this section what a program sees.

One consult weighed the same questions from the same sources without this section's answers, and one review read the section (`records:reviews/2026-12-24-bluetooth-surface-consult-astra-high.md@0e7c7c6`, `records:reviews/2026-12-24-bluetooth-surface-design-review-astra-max-round-1.md@348b82e`); where either chose otherwise, "Alternatives considered" says why this section did not. What is said below of Bluetooth's own rules is as that review read them in the specification, Core 6.1, whose chapters it names with their SHA-256.

**The case that judges it.** A hobbyist who has never written ML or C sets a lamp's color from a phone app, on ready-made firmware (section 28), and never writes C. A second example must fit: a sensor whose value the phone reads and is told of when it changes.

**What the radio's side allows.** In Zephyr v4.5.0 a write's callback runs in a thread that the stack chooses and should not block [H53, `include/zephyr/bluetooth/gatt.h` lines 233 to 236], and section 30 forbids every callback of Zephyr's to wait for the engine. So no design can let a program answer a read or accept a write: the firmware must hold what the phone reads and take what it writes. A table of services may be registered while the firmware runs [line 737 of that file; `subsys/bluetooth/host/Kconfig.gatt` lines 120 to 124], which a ready-made firmware needs, since it is not rebuilt for a program. Zephyr's defaults are one connection and no buffers for long writes [`subsys/bluetooth/Kconfig` lines 105 to 110; `Kconfig.gatt` lines 25 to 31].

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
| The lamp as written comes to show the last color that the phone wrote, whenever that write falls | A lamp that stays dark or wrong while its value says orange |
| A phone's read and write are served with no turn of a process | A callback of Zephyr's waits for the engine, which section 30 forbids; a busy app drops the phone |
| The table of values does not depend on a process being alive | A restart changes the table under a connected phone, and the owner's case fails |
| What reaches a program is a value of its type, and a call that has no answer for a value does not compile | Every program parses bytes from the air, and a malformed write faults it |
| The next holder finds nothing of the last one's (section 13) | A value that made a process fault is handed to the process that restarts, which faults again |
| Nothing of Zephyr or of Bluetooth's attribute protocol reaches a program or `smlmicro.h` (section 3) | Programs that run on one radio stack only |

## Overview

### The lamp

The whole project file and the whole program:

```toml
[devices]
led = "NEOPIXEL"
color = "BLUETOOTH"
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

fun main ({led : ColorLed.strip, color : Bluetooth.color}, inbox) =
  ( Process.watch (color, inbox, Changed)
  ; Process.watch (led, inbox, Changed)
  ; shine (led, color, inbox) )
```

The person loads it as they load `blink` (section 28), and the tool says under which name the board is seen and which values it has. In a phone app that shows a Bluetooth device's values they pick the board by that name, find the value called `color`, and write `FF8000`: the LED is orange. They wrote no identifier and started no advertising, and the program has no line about a connection.

**Why the short program is right.** The lamp draws at an event, and the LED can refuse it: while a frame is on the wire, and while the strip is made dark at a start or an end (section 29). Two promises, one of each kind, make the refusal harmless. `Bluetooth.color` answers the value as it is at that call and takes nothing away, so a second call has the color that the first had or a newer one. And a strip that has refused a `set` or a `show` signals when it will take one, and signals nothing to a program it refused nothing. So the lamp watches both devices with one message and draws the latest color at each: a color written while the LED is busy is drawn when the LED is free, with no phone writing again, and a drawing that was not refused causes no further message, so the lamp comes to rest. The program keeps no state and matches no answer.

Section 29's rainbow and `examples/candle` draw at a tick and set no watch: a frame that was refused is repaired by the next tick. The rule for a program's author is one sentence: who draws at a tick may skip, and who draws at an event watches the strip.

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

A fault ends a process and, unless its project file asks otherwise, leaves it ended (section 12). A lamp that is to start again says so, as `examples/restart` does:

```toml
[[process]]
entry = "main"
on_fault = "restart"
restart_limit = 5
restart_window_ms = 2000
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

The phone reads `temperature` whenever it likes and gets the last number set. A phone that asked to be told is sent the number after a `set` changes it, and nothing when a `set` repeats it, so a program may set on every tick.

**With nothing wired.** The probe is a part that the person buys and wires, and it must work at the board's supply. On a board whose chip measures its own temperature the example needs no part, with a kind that section 29 leaves out of 0.1; whether it is admitted is the owner's ("Risks and open questions"). The phone's side and the value are the same either way.

### What a value is

A value is storage of the driver's, outside every arena (section 30). Its **state** is its number, whether it has a reading, its signal to the program and what it owes a phone.

| | `Bluetooth.color`, `Bluetooth.input` | `Bluetooth.output` |
|---|---|---|
| The phone may | write it, and read it back | read it, and ask to be told |
| The program may | read it | set it |
| From the start of the apps and after each reset | it is 0 | it has no reading: the phone's read is refused |
| A change by the other side | the device signals (section 13, "A watch") | the phone is owed the reading, if it asked |

**Operations.** All are calls of one step.

| Operation | Of the kind | Answers |
|---|---|---|
| `Bluetooth.color value` | `Bluetooth.color` | `u32`: a color of section 29, with no white |
| `Bluetooth.get value` | `Bluetooth.input` | `i32`: the number |
| `Bluetooth.set (value, number)` | `Bluetooth.output` | `Ok ()`, the `i32` number stored; or `Err Bluetooth.Set.Range` for a number outside the format, having changed nothing |

An operation takes a device of its own kind alone (section 13), so a color read from a number, a `set` on a value that the phone sets and a `get` on one that the program sets are each refused by the compiler. Neither read can fail and neither takes anything away: a value has no `Empty` and no `Busy`, and a hint with nothing new behind it reads the value that was already there. `Ok` from `set` says that the number is stored, and nothing of a phone.

**Formats.** A color is always three bytes on the air, red, then green, then blue, so that a person writes `FF8000` as they write a color anywhere else; its line states no format. A number's line states one in `as`, which has no default: `bool`, `u8`, `u16`, `i16` or `i32`. The program's number is 0 or 1 for `bool` and the type's range for the others, and on the air a number has its type's bytes, the low byte first, which is Bluetooth's order where a value's own definition states no other. `spec/bluetooth` states each format's encoding, and nothing here repeats it.

**One effect at a time.** A phone's read, a phone's write, a program's read, a `set` and a reset each have one effect on a value's state as a whole, before or after each other one, and none waits. A read sees a number with its reading, never a number that was cleared with a reading that was not. A reset discards exactly what came before it: a write before it is gone with its signal, and a write after it stays with its signal. A program's read consumes no signal; the engine's observation clears the device's flag, and a write that races it is either seen by that observation or leaves the flag set (section 13). How a core gives that order is the driver's to establish.

**Telling the phone.** A `set` that changes the reading, or gives the first one, whatever its number, owes one attempt to tell the phone that is subscribed then. What is owed merges: the phone is sent the reading as it is when the driver's thread takes it. In that one step the thread takes the reading and the debt together, and from there the sending is its own: it has the number it took and the connection it took it for, and its end changes nothing of the value and pays no debt made after it. Until that step a reset discards the debt, and a disconnection or the end of a subscription cancels it. An attempt that Zephyr refuses is dropped and counted in the health report; no later `set` of the same number repeats it, and the phone's read answers the reading at any time. Bluetooth gives a notification no answer, so nothing here says that a phone received one.

### The line in the project file, the identifier and the name

A value's line is a line of `[devices]` as section 13 defines it: `at` is the radio's name in the board's table, `as` a parameter of the kind, and the key the field of the process's record. The build checks it as it checks a pin's line, and a forgotten line is met at the desk.

**The identifier.** The firmware derives a number from the value's kind, the name of its field and its format, and places it in a 128-bit base. The rule and the base are `spec/bluetooth`'s, and the build and the loading tool compute by the same generated rule what the firmware will, to print it and to refuse at the desk two values of one app that derive one number. The request in the image states no identifier, so no image and no binding of a product can state one that disagrees with its field. What this gives, and what it does not:

- nobody draws an identifier, copies one from an example, or shares one with every other sketch made from that example;
- a kind, a field's name and a format give one identifier in every program and on every board, whatever the project is called, so a phone app or a page written for a lamp's `color` once serves every lamp;
- a field that is renamed or given another format is another value to the phone, and an app written for the old one no longer finds it;
- two different lines can derive one number, in which nothing is unique but what is bound at once: the build refuses the pair within one app, and the firmware leaves the later of two bound values out of its table.

All values stand in one service, whose identifier `spec/bluetooth` states and the firmware advertises, so that an app can find the boards that have values.

**The description.** Beside each value the firmware serves its field's name and its format, in the two descriptions that Bluetooth defines for a person and for a program [H53, `include/zephyr/bluetooth/gatt.h` lines 1331 and 1362]. The name it serves is its own copy, made at the value's configuration from the field's name by the extent the image states for it, never by a terminator, and kept until the radio is retired. A field's name longer than the bound of `spec/bluetooth`, or with a byte that an identifier of the language cannot have, is not served: that value is left out of the table, as the later of two of one identifier is. A value left out works as storage that no phone sees, and the health report and the loading tool say which value and why. The build refuses such a name at the desk, so only an image that the build did not make meets it. What a phone app shows of the descriptions is the app's: the firmware promises what it serves, and the lamp's page promises a display only for the apps that the check with a phone in hand found to give it.

**The device's name** is the firmware's own, followed by four characters of the board's address, as `SMLMicro-3F2A`. The characters tell boards in one room apart as a convenience; two boards can share them. The loading tool prints the name as the board sends it. An image keeps no name of its app, so an app's name would have no source after the board loses power (section 28); a product's firmware states its own.

### The radio as a unit

The board's table lists the radio once for each kind under one name, `BLUETOOTH`, as a unit with a count of places for each, which is the count of values the firmware has storage for. The unit occupies no pad. A table without the entry refuses the app at load with the line that every missing name gets, so a lamp loaded on a board without a radio says that this board has no `BLUETOOTH`. A product's policy binds or withholds a value as it does a pin, and `smlm` on a desk binds it to the fake, whose script gives a program a color and records what it sets: the lamp's and the sensor's own logic is tested with no radio.

### The firmware's part

Everything that is not a value is the firmware's, done by the radio driver in Zephyr's contexts (section 30):

- **The table.** At the configuration of each value (section 13) the driver adds its rows. When every device is configured the firmware registers the table whole, then starts Zephyr's host, then advertises: Zephyr admits a registration before its host starts or after its settings are loaded and at no moment between [H53, `include/zephyr/bluetooth/gatt.h` lines 717 to 731]. A firmware whose apps hold no value starts no radio. The table changes only with the admitted apps, which change only at a start of the firmware.
- **Advertising** starts by itself and starts again whenever a phone disconnects. It carries the service's identifier, and the name in the answer to a scan, since the two do not fit one advertisement. No program asks for it or stops it.
- **The link.** A phone connects, reads, writes and subscribes with no turn of any process. With one phone connected the firmware of 0.1 does not advertise, so a second phone does not see the board until the first lets go.
- **What the firmware reports.** Beside what section 28's report holds, the name's four characters and whether the radio started and advertises, each a number and no text. The loading tool tells a table that was configured from a radio that advertises.

### Ends and restart

A value's reset (section 13) is the boundary, whatever ended its holder and whether or not another follows. At the reset a color or an input is 0 with no signal, and an output has no reading and owes nothing. It touches nothing else: not the link, the advertising, the table or a phone's subscription (section 30).

So when the lamp's process faults and restarts, the phone stays connected, and the new process finds the color 0 unless the phone has written since the reset. A write that the old process never read is gone, as is one it read and faulted on. A write after the reset is new input: a holder that starts finds it, and where none starts it stays, a value that the phone reads back and nobody acts on. The driver is not told which of the two will happen, and needs not be. A reading that the driver's thread has already taken to send is still sent, as "Telling the phone" states.

The kinds have one end policy, so no line states one. Keeping a value over an end is left out ("Left out of 0.1").

### When another program is loaded

Loading resets the board into its load mode (section 28), which drops the link with no exchange and runs no radio and no engine. The next start serves the new program's table; a program without values starts no radio. No table changes under a link.

A phone addresses a value by its row in the table, and the new program can have another value in a row. Bluetooth's rule for a phone that is not paired is to read the table anew on each connection, or to check what it remembered against the table's digest, and to subscribe anew. A phone that keeps to it finds the new values. One that uses a remembered row writes to whatever value is there now, and the firmware cannot tell what it meant: only a write of another length than the row's is refused. Zephyr registers a table before its host starts without telling any peer of a change [H53, `subsys/bluetooth/host/gatt.c` lines 1700 to 1705], so nothing of the firmware's repairs a phone's memory.

So the lamp's page says how each app it names is made to read the table again, and the board's checks record it ("Verification"). That no remembered row is ever written is not promised, and this protocol cannot give it.

### The options, shown whole

Two other designs are serious, and the owner judges all three by reading them. Each program below was compiled, with stand-ins for what the compiler does not lower yet ("Verification").

**A. Values in `[devices]`, as a color and as numbers.** The lamp and the sensor above.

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

It serves any service that exists, a standard one or another maker's. It costs the hobbyist identifiers, a list of properties that can contradict the program, the bit syntax and a callback before the first light; a lamp that must not lose a color taken while its LED was busy keeps that color itself; and it costs the design a section of the image for the table, lent spans, and the question of what a half-read value is.

**C. A ready-made serial line, and the color picker of a maker's phone app.** The firmware offers one service, a pair of byte streams, as an existing kind.

```toml
[devices]
led = "NEOPIXEL"
phone = "BLUETOOTH"
```

```sml
datatype message = Arrived

(* The app's color packet: "!C", red, green, blue and a check byte.  The answer is
   the count of bytes used: a packet, one byte of something else, or none yet. *)
fun packet (led, input : bytes) =
  case input of
    <<0x21:u8, 0x43:u8, r:u8, g:u8, b:u8, _:u8, _:bytes>> =>
      ( ColorLed.set (led, 0, Color.rgb (U8.toInt r, U8.toInt g, U8.toInt b))
      ; ColorLed.show led
      ; 6 )
  | <<_:u8, _:u8, _:u8, _:u8, _:u8, _:u8, _:bytes>> => 1
  | _ => 0

fun shine (led, phone, inbox) =
  case Process.receive inbox of
    Arrived =>
      ( Stream.take (phone, fn input => packet (led, input))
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
      let val line = String.toBytes (Int.toString (hundredths (Analog.microvolts probe))) in
        ignore (Stream.send (phone, fn w => Buffer.buildInto (w, <<line:bytes, 10:u8>>)));
        measure (probe, phone, inbox)
      end
```

It adds no kind, and the phone has a real color picker. It costs the hobbyist a framed protocol and a parser for a lamp, which as written leaves the check byte unchecked and loses a color that finds the LED busy; the phone cannot read the color back or read the temperature when it likes; a send that finds no room is the program's to handle; and the example rests on one maker's app and packet format.

A is recommended: it alone meets the first two requirements.

### Left out of 0.1

- **Values longer than a word**: text, records, bytes; and **a serial line**.
- **Pairing and encryption** ("Security").
- **Connection and disconnection as events**: neither example needs them.
- **Several phones at once**, which is a number of the firmware.
- **A value kept over an end**; **a first value other than 0**; **a unit and a scale** beside a format, so that an app shows 21.50 degrees and not 2150.
- **Standard services**, such as Bluetooth's own temperature; **a color that the program sets**; **a value that both sides set**; **indications**; **a name of the app's or the project file's on the air**; **an advertisement of the program's own**; the central role; loading a program over the radio (section 28).

## Invariants

1. **No callback of the radio waits for a program.** Holds because a read is answered from the value and a write is stored in it, each one effect that waits for nothing. Broken by a driver that asks the engine. Checked by section 30's progress case, with the engine thread held while a phone reads and writes.
2. **What a program reads is a value of its kind and format.** Holds because the driver stores one operation of a phone and no other: a write that asks for an answer, at offset zero, of the value's whole encoding, on a value that the phone sets, and for `bool` only 0 or 1; and stores a `set` only within the format. Every other form changes nothing, signals nothing and makes no work: a write that asks for no answer is ignored, a prepared write and its execution are refused, and Zephyr's configuration has no buffer in which one could be assembled. The whole encoding is this value's own rule, which Bluetooth lets a value's definition make. Broken by a driver that stores a shorter write over part of the word. Checked by the conformance cases of each form.
3. **A value's state changes as a whole.** "One effect at a time", above. Broken by a reset that clears the number and the reading in two steps, between which a phone reads a zero that no program set. Checked by the cases that interrupt a reset and an observation at each of their steps.
4. **A sending that the thread has taken changes nothing newer.** Holds because the thread took the number and the debt in one step and gives neither back. Broken by a sending that clears the debt when it ends, after which a reading set meanwhile is never told. Checked by the case of a reset and a `set` while a sending waits in Zephyr.
5. **The table does not change while an app runs.** Holds because it is made of the admitted apps' bindings and registered once. Broken by a reset that registers again. Checked by the lamp's fault case: the phone's rows serve after the restart.
6. **A process's end changes values and nothing else.** Section 30's invariant 5, with the value's reset as the only thing an end does. Checked by the same case and its seeds.
7. **The next holder finds nothing of the last one's.** Holds because the reset discards what came before it. Broken by a reset that keeps the word or the signal. Checked by the fault case: the new process reads 0, and the phone reads 0 or is refused.

## Interfaces

- **To programs:** the structure `Bluetooth` with its three kinds and three operations, made from one declaration in `basis/kinds` as every kind's is.
- **To the project file and the image:** a line of `[devices]`; in the image a need with a request, as for a pin. No section, instruction, load step or rule of admission is added.
- **To the driver:** section 13's table of the three kinds, and section 30's six requirements.
- **To the person:** the name, each value's description on the air, and what the loading tool prints. Every name that a tool shows, a field's, a description read back from a board or a peer tool's line, goes through that tool's escaping funnel, whoever built the image.
- **`spec/bluetooth`:** the service's identifier, the base, the rule that derives a value's number, the formats' encodings, the bound of a served name and the limits.

**What this section asks of others.**

- *Section 13* gains one sentence: a driver is handed, at a device's configuration, the name of the need's field with its extent, as the image states them.
- *Section 29*, "The frame and the wire", states when a strip signals: after it refused a `set` or a `show`, when it will take one, and not otherwise. The lamp rests on it.
- *Section 30*, "What the port offers a radio stack", requirement 4, speaks of a report for each acceptance: that holds for a kind with a long operation, of which these have none. Its lamp case faults the lamp "with an operation of its own outstanding" and seeds "a driver that keeps the old outcome": under this section the fault falls while a write that the lamp has not read is in the value, the seed is a reset that keeps the word, and a second case faults a sensor while a sending waits in Zephyr.
- *Section 28*: the firmware's report gains the two numbers of "The firmware's part", and the loading tool prints the name and the values.

## Concurrency and failure

Three contexts touch a value: Zephyr's host thread, which serves the phone; the driver's thread, which sends what is owed; and the engine thread, in the kind's functions. "One effect at a time" and "Telling the phone" are the whole contract among them.

- **A write and a reset at once.** The write is before the reset, and gone with the old holder, or after it, and new input.
- **A write while the program reads.** The program has the old value or the new one, and the signal that the write set brings it back for the new one.
- **Writes faster than the program.** The value is the last write; the signals merge (section 13).
- **Sets faster than the radio.** The phone is sent the last reading.
- **A phone leaves and another comes while a sending waits.** The sending was for the first and ends with its connection; the second is owed nothing until it subscribes and a reading changes.
- **No phone.** A `set` is stored for the next read. A program cannot tell whether anybody listens, and needs not.
- **The radio fails to start.** The values work as storage, the firmware's report says that the radio did not start, and nothing reaches a program: no operation of these kinds has a case for it.
- **The app is stopped, or its process ends for good.** Its values are reset, the table and the link stay, and what a phone writes afterward is kept and read back and reaches nobody.
- **The firmware makes the port quiet.** It retires the radio and the driver's thread with what it was sending (section 30); values need nothing of their own.

## Security

Section 30's trust model is unchanged: bytes from the air are parsed first by Zephyr's host and controller, native code with the firmware's whole authority.

**What reaches a program.** A number of its kind and format, and a signal: invariant 2 is the whole of the driver's reader. A phone's read is answered within the value's encoding, whatever offset it asks from. No length, no text and no byte string from a peer reaches a program, and a program cannot be made to fault by a malformed write. The number itself is the phone's to choose: a program that divides by it, indexes with it or drives a motor from it checks it as it checks any input.

**What a program puts on the air.** Its values and the names of their fields, each name as "The description" bounds it. An image's bytes are otherwise never handed to Zephyr.

**What the radio is allowed.** The firmware of 0.1 serves the values, their descriptions, the name and what Bluetooth's protocol requires, and nothing else: the name and the descriptions cannot be written by a peer, an output cannot be written, no peer can pair and nothing of a peer is stored. These are options of Zephyr's configuration, some of which default the other way, so the port states them among the options it relies on and the build fails when the resolved configuration differs (section 30). Pairing's cost to the engine is measured in a test configuration of the port's own, not in the firmware that ships.

**What anybody in radio range can do to the lamp of 0.1**, with a phone and a free app:

- see that the board is there, its name, and that it has values; and know the board again wherever it advertises, since the name's characters do not change;
- connect, and by staying connected keep the owner's phone from finding the lamp;
- read every value and set every color and input to any value of its format, as often as they like, and so make the program do whatever it does with its devices;
- listen to what the owner's phone reads and writes, which is not encrypted.

They cannot load or read the program, change the table or the name, or reach anything that is not a value, short of a defect in Zephyr's host or controller.

**What they can make the firmware spend:**

| Work | Its bound |
|---|---|
| What the driver keeps for a value | One number, one signal that merges, one debt that merges |
| The program's turns, allocations and messages | The app's budgets, as for any input |
| Observing the value, delivering its signal, a reset after a fault that a valid value caused | Section 11's bounds on observation, service and mandatory work, which are the host's and not the app's |
| Zephyr's controller, host and kernel, and the driver's thread | The firmware's configuration and the load that the board measured (section 30), outside fuel |

Past the last bound the engine starves, and where the watchdog then resets the board, the ready-made firmware waits in its load mode for a person (section 28). So 0.1's values are for a lamp and a thermometer, and not for a lock, a heater or anything that must not be switched or stopped by a neighbor. The page that teaches the lamp says this where it tells the person to open the phone app.

**Pairing is left out of 0.1**, and what it would promise is the owner's decision ("Risks and open questions"). A pairing that compares no number encrypts the link and keeps nobody out, and offering it under the word "secure" would promise what it does not do.

## Verification

Each passing case is paired with a seeded fault that proves the code under test ran. The examples of this section were compiled by `smlmc` at the section's commit against a declaration of the three kinds: the sensor to an image, with a declared stand-in for `Analog`, whose kind the tree does not have yet; the lamp with a function of `Process.watch`'s type in its place, since the compiler does not yet lower a watch of a device; and the programs of options B and C with functions in place of their takes and fills, forms that it does not lower either.

- **The programs, on a desk**, under `smlm` with the generated fake, which answers a program's calls and records them and runs nothing of the radio's driver. The lamp: the script gives a color while the strip's fake refuses, then lets the strip signal, and gives nothing more; the strip's frame ends at that color, and the lamp then waits. Seeds: the lamp without the strip's watch keeps the old frame; a strip's fake that signals after every frame, and the lamp never waits. The sensor: the numbers it sets are the script's readings in hundredths.
- **The value's conformance**, the driver's own code on a host with Zephyr's side faked. The encodings, the seed being a color read blue first. Each form of invariant 2, with a write of no bytes, a `bool` of 2, a full write that asks for no answer, a prepared write, its execution, and reads at each offset; none but the one form stores, signals or makes work. A reset and an observation interrupted at each of their steps by a read and by a write. Telling: changes apart from each other are each told once; of a burst the last is told; a repeated number is not told; a first reading of 0 is told; a refused attempt is dropped and counted and the next change is told; a reset and a `set` while a sending waits leave the new reading told; a phone that leaves, and one that comes, while a sending waits. Seeds: a driver that stores the first bytes of a long write; a reset in two steps; a sending that clears the debt at its end; one that tells on every `set`. The reader has a fuzz target on a host, with the bytes, the offset and the flags as Zephyr hands them.
- **The identifier and the description.** One line gives one identifier in two builds, two projects and the firmware; `spec/bluetooth` pins two names that derive one number, which the build refuses in one app and of which the firmware leaves the later out; a hand-made image whose field's name is of the greatest length an image admits, or holds a zero byte, has that value left out, and nothing is read past the name's extent. Seed: a copy that stops at a terminator, on a name that has none.
- **Copies and steps**, counted at each boundary and not for each write, since ten writes may meet one read: a phone's accepted write is one decoding into the driver's storage; a program's read is one step that answers one word, with no allocation and no buffer of the engine's; a `set` is one store; a sending is one transfer into Zephyr's buffer. The cases are a burst of writes before one read, and one value read ten times. Seed: a driver that keeps a second copy.
- **The lamp on the board** (section 30's case): a write from the peer changes the lamp; the process faults while a write it has not read is in the value; the peer's next read succeeds on the same link and answers 0; the restarted process reads 0 and serves the next write. Seeds: a reset that drops the link; a reset that keeps the word, after which the new process shows the old color. On a board whose lamp is of one color the change is read as the wave's high time on the LED's pad, and the second seed shows the old brightness.
- **The sensor on the board**: the peer subscribes, is told of each change that stands alone and of no repeated number, and reads the same number; before the first `set` and after a fault its read is refused; a fault while a sending waits leaves the restarted sensor's first reading told. Seed: a reset that keeps the reading.
- **Another program on the board**: after programs whose values are reordered, removed, renamed and of one width in one row, the peer that reads the table anew finds the new values, and a write to a remembered row is recorded for what it did. What the host's Bluetooth and each named phone app remember of an unpaired board across a disconnection, and how each is made to read again, is a record and no pass.
- **With a phone in hand**, recorded as a person's check and never as a pass of the suite: the board is found by its name in the apps the lamp's page names, on both phone systems; what each app shows of a value's description; `FF8000` gives orange.

## Costs

- **A program's read or set** is one device step with no allocation. The driver's price of 1, as a pin's, is provisional: the longest path of each operation, a `set` that wakes the driver's thread among them, is measured against the board's R before the declaration fixes it (section 13).
- **A changed `set`** makes one signal to the driver's thread, a kernel call. Its masked stretch is one of those that section 30 holds against what the controller allows, and is unmeasured as they are.
- **Copies**: as "Verification" counts them, one at each boundary.
- **A value's RAM** is unmeasured. Zephyr's table takes four rows for a color or an input and five for an output, with one more for the service, some 20 bytes a row on a 32-bit core by the layout of the pinned source; the names, the identifiers, the subscription's state and the driver's thread with its stack come on top. The count of places is fixed from the firmware as linked with an empty and a full table, within section 24's RAM (tracker `bluetooth_values_unverified`).
- **A phone** costs Zephyr's connection with its buffers. The figures that section 30 has are of a sample with other services and with pairing, and are neither the cost of one connection nor proof of one.
- **An image** holds a need and a request for each value, and no name beyond its field's.

## Alternatives considered

- **A table of services in the project file with values as bytes, and a ready-made serial line** (options B and C above). Not taken for 0.1, each for what it makes the hobbyist write.
- **Two kinds that the firmware defines whole, a color that the phone sets and a percentage that the program sets, under three identifiers fixed in a specification** (the consult's recommendation). Not taken: a thermometer, a switch or a second color would each wait for a release of the firmware, which is what the ready-made firmware exists to spare. It is put to the owner beside options A to C.
- **The table stated in the program**, as every surveyed library does. Rejected: the table would exist only while a process runs and be made again at each restart, under a connected phone; a device would be opened by the program, which section 13 excludes; and the ready-made firmware would learn its table from code that can fault.
- **A write delivered as a message that carries the value.** Rejected: a mailbox is bounded, so writes faster than the process need a rule for the full mailbox, and the phone's read back would need a second copy of the value in the firmware anyway.
- **A value that is taken once, with `Empty` after it** (the consult's). Rejected: a lamp whose `show` was refused would have lost the color it took, so the first example would keep state and match answers.
- **A lamp that remembers the color it showed and compares** (the review's). Not needed once a strip signals only after a refusal: the program stays as short as it reads, and the rule serves every program that draws at an event.
- **One operation `color` on every value that the phone sets.** Rejected: it would be well typed on a number of format `i32` and have no answer there. A color is a kind of its own, so the wrong call does not compile, and the lamp's line needs no format.
- **A kind for each format of a number.** Rejected: five kinds for one mechanism, where the number that a program sees is an `i32` for each.
- **An input that refuses a phone's write until its holder has first asked for it** (the consult's). Rejected: a phone that writes just after a restart is refused and must try again, which the person sees as a failure; and the answer to a write says that the value was stored, as `ColorLed.show`'s says that a frame was accepted.
- **A `set` that answers `Busy` while the last value is on its way to the phone**, with one report for each acceptance (the consult's). Rejected: the phone's read would answer an old value while a newer one is refused.
- **Zero kept for good after a process that will not come back.** Rejected: the driver would have to know an app's future, which a reset does not tell.
- **The identifier's number in the request, written by the build as a default.** Rejected: a load cannot hold a number to its field, a product's binding could replace it, and a rule for derived defaults in section 13 would have this one consumer.
- **Identifiers drawn at random by a tool and kept in the project file.** Rejected: 36 characters that the person must not touch, that examples spread by copying, and that make the same `color` a different value in every project.
- **The app's name on the air.** Not taken for 0.1: an image keeps no name, so it would need one that is admitted and bounded as a field's is.
- **Zeroes read from an output that has no reading.** Rejected: a thermometer whose process is gone would say 0.00 degrees.

## Risks and open questions

The owner's questions, each answerable alone, each a tracker item:

- **The names** (`bluetooth_surface_names`): `Bluetooth`; `color`, `input` and `output`; `color`, `get`, `set`; `Range`; `BLUETOOTH`; `as` with its five words. Alternatives: `Ble` for the structure and `BLE` for the entry, which the consult prefers; `setting` and `reading` for the kinds, named by what the phone does.
- **Where a value is stated** (`bluetooth_where_values_are_stated`): options A, B and C above, and the consult's two kinds that the firmware defines whole. Recommended: A.
- **What a restarted process finds** (`bluetooth_what_a_restart_finds`): nothing but what the phone wrote since, as above; the last value; or the line's choice. Recommended: nothing, in 0.1.
- **Pairing** (`bluetooth_open_or_paired`): open in 0.1 and said plainly; or, as the consult recommends, a value encrypted unless its line says `open`, by a pairing that encrypts and recognizes nobody; or values for a paired owner alone, which needs a design of how an owner is made. Recommended: open.
- **One phone or several** (`bluetooth_one_phone_or_several`). Recommended: one in 0.1.
- **The device's name** (`bluetooth_device_name`): the firmware's name with four characters of the address; or the app's name, which an image would have to keep. Recommended: the firmware's.
- **The phone app** (`bluetooth_phone_app`): the generic apps that show any device's values; a page of ours; or a maker's app with a color picker, which is option C. Recommended: the generic apps in 0.1.
- **The sensor with nothing wired** (`chip_temperature_kind`): the chip's own temperature as a kind in 0.1, so that the sensor example runs on a board alone; or the example as written, with a probe that works at the board's supply and three wires. Recommended: the kind.

Unverified or unbuilt, each with what settles it (tracker `bluetooth_values_unverified`): what a value and a phone cost in RAM; the price and the masked stretch of a changed `set`; what the phone apps show of a description; what a phone remembers of an unpaired board's table; that the color LED's library signals as section 29 states; and the watch of a device, which the compiler does not lower. How the examples' lights exist on the first board is section 30's, "Lights and analog inputs", with what it leaves to measure.
