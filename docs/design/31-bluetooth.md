# 31 Bluetooth for programs: services, characteristics and the advertisement

## Decisions every reader needs

- **Bluetooth is stated as Bluetooth has it, in the project file.** A board that a phone connects to offers a table of **services**, each a group of **characteristics**, which are named values that a phone may read, write or ask to be told of; and it **advertises**: it sends its name, a list of services and a few bytes of data to whoever listens. The app's project file states all of it under `[bluetooth]`. Nothing there is tied to a lamp or to any other function: a service of Bluetooth's own, as the battery's, is stated by the same lines as one that the person invents, and no change of the firmware adds one.
- **A characteristic is a device that keeps bytes.** The firmware keeps each characteristic's value, at most as many bytes as its line states. A program is handed the characteristic as a device of section 13: `Bluetooth.read` answers a copy of the bytes, which a pattern takes apart, `Bluetooth.write` takes bytes, and the device's watch tells that a phone has written. One kind serves every characteristic, `Bluetooth.characteristic`, with three operations: `read`, `write` and `count`.
- **The firmware answers the phone, and the program never does.** The radio's callbacks may not wait (section 30), so a phone's read is answered from the kept value and its write is stored and answered before the program knows of it. A program that is slow, busy, restarting or gone delays no phone, and the link is the firmware's.
- **The latest value wins, and writes are counted.** A characteristic holds one value, not a queue: a phone that writes faster than the program reads leaves its last write. Beside the value the firmware counts the phone's writes, so a button on the phone is a characteristic whose writes the program counts. Writes that must all be acted on in order are a stream, which is left out of 0.1.
- **What a program sees from the air is bytes of a bounded length, taken apart by a pattern.** The firmware checks their count and nothing else. A match that leaves a case out does not compile (section 4), so the program as a beginner writes it has a clause for a write of another length, and no byte from the air faults it.
- **The advertisement is stated beside the services.** The name, the listed services and one line of data are lines of the project file, and the build says which line is too long for the 31 bytes of an advertisement. The data goes out under an identifier of the person's own or, for a maker, under a company's. A program that changes it while it runs, as a sensor that sends its reading with nobody connected, is handed it as a device of the second kind, `Bluetooth.advertisement`, with one operation, `advertise`.
- **Every line travels as a request of section 13, and the board judges the lines together.** A characteristic and the advertisement are needs with requests at the board's entry `BLUETOOTH`, so a product's policy has the last word and a program runs on a desk against the fake. Before an app starts, the firmware checks the table and the advertisement that the admitted lines make together, whoever built the image, and refuses the app whose line does not fit. Section 13 has three things for it: a parameter that is a short string of bytes, a need whose owner is the app and no process, and a unit's check.
- **An identifier is stated or derived, and the build does both.** What Bluetooth or another maker defined states its identifier. What is the person's own states none: the build derives it from the names in the project file and writes it into the image.
- **A program never names a phone or a connection**, and is not told that a phone came or left. The firmware advertises by itself while no phone is connected, and one phone connects at a time; how many may is a number of the firmware.
- **An end sets a characteristic back.** When the process that holds it ends, for whatever cause, its value is the first value that its line states, no bytes unless it states one, and its count is zero; data that a process advertised is withdrawn, and is sent no more once the radio has taken the change. The link, the table, the name and the list stay. The next process finds nothing of the last one's.
- **Nothing is paired or encrypted in 0.1, and the page for the lamp says so.** Anybody in radio range can read every characteristic that a phone may read, write every one that a phone may write, and receive whatever is advertised ("Security").

Which phone app the lamp's page names is the owner's to decide still ("Risks and open questions").

## Context and requirements

The owner decided that phone connections are in 0.1, over Zephyr on the nRF54L15, with a lamp set from a phone as the first example, in which a lamp process that crashes leaves the phone connected; that Bluetooth for programs is generic, with services and characteristics stated openly in the project file, so that a person adds a battery level, a temperature or a service of their own and changes what is advertised, the maker's data included, with no firmware build and no C; and, of this section's questions, that 0.1 has no pairing and no encryption, which names a program writes, that data goes out under an identifier of one's own beside a maker's, and that a program is not told of the link; and accepted the calls and the project file's lines as this section has them (section 20). Section 30 gives the port and what it offers a radio stack, and leaves to this section what a program sees. 0.1 is the side that offers data, Bluetooth's peripheral and server; a board that connects out comes later.

**The case that judges it.** A hobbyist who has never written ML or C sets a lamp's brightness from a phone app, on ready-made firmware (section 28). Four more must fit with no line of firmware: a sensor whose value the phone reads and is told of, a battery level under Bluetooth's own identifiers, a button on the phone whose every press counts, and a reading that is sent with nobody connected.

**What the radio's side allows.** In Zephyr v4.5.0 a write's callback runs in a thread that the stack chooses and should not block [H53, `include/zephyr/bluetooth/gatt.h` lines 233 to 236], and section 30 forbids every callback of Zephyr's to wait for the engine. So the firmware must hold what the phone reads and take what it writes. A table may be registered while the firmware runs, before Zephyr's host starts or after its settings are loaded and at no moment between [lines 717 to 731 of that file], which a firmware that is not rebuilt for a program needs. An advertisement's data can be replaced while it is sent [`include/zephyr/bluetooth/bluetooth.h` line 1378]. Zephyr's defaults are one connection, no buffers for long writes, and packets of the least size that Bluetooth requires [`subsys/bluetooth/Kconfig` lines 105 to 110; `subsys/bluetooth/host/Kconfig.gatt` lines 25 to 31; `subsys/bluetooth/host/Kconfig.l2cap` lines 28 to 40].

**What Bluetooth fixes** (appendix C, [R5], [R6] and [R9]):

- A characteristic's declaration says what a phone may do with it, and one that notifies has a descriptor in which the phone subscribes [R5, Vol 3, Part G, 3.3.1.1]. A notification gets no answer [4.10].
- With the packets that every phone accepts, one write and one notification carry 20 bytes of a value [Part G, 5.2.1 and 4.9.3; Part F, 3.4.4.5]. A number of several bytes goes low byte first unless the value's definition says otherwise [Part G, 2.4].
- The table's rows are told apart by identifiers, and some identifiers are the table's own grammar: of the row that begins a service, of one that declares a characteristic, of each descriptor [Part G, 3]. Two services say what the board itself is and stand there once [Part C, 12; Part G, 7].
- An advertisement holds 31 bytes of data, and so does the answer to a scan, which a board sends to a scanner that asks [Vol 4, Part E, 7.8.7 and 7.8.8]. The data is a row of fields, each with a byte of length and one of type [Vol 3, Part C, 11]. New data is sent in the advertisements that follow; the one under way may carry the old [Part E, 7.8.7].
- A board that only sends data advertises so that nobody can connect and sets neither of the flags by which a phone's search finds a board; what it sends is unacknowledged [Vol 3, Part C, 9.1.1 and 9.2.6].
- A list of services has one field for each width of identifier, marked complete or incomplete, and a field left out says that there may be more [R6, Part A, 1.1]. Data goes out under a service's identifier [1.11], or as a maker's, behind two bytes that "shall contain a company identifier from Assigned Numbers" [1.4].
- A board whose table can change says so in a characteristic of its own, and a phone that is not paired then reads the table anew at each connection or checks its digest [R5, Vol 3, Part G, 2.5.2].

**What others make a beginner write** (`records:research/2026-12-24-bluetooth-surface-prior-art.md@0036bda`, which has the programs and the issues; appendix C, [R1] to [R4]). For the lamp, CircuitPython's `adafruit_ble` takes 33 lines, MicroPython's `bluetooth` 103 for a thermometer and its `aioble` 69, and ArduinoBLE 89: an advertising loop, a connection to poll, copied identifiers, event numbers and flag masks. Zephyr takes a table of C macros and a build of the firmware for every change. Their users get stuck on values cut at 20 bytes, on encryption, on a subscription that tells nothing and on a disconnect that is not seen, and in each the program holds the link, so an exception ends both. Taken from them: MicroPython's local value, which the stack answers reads from and whose write event carries no data [R2, `docs/library/bluetooth.rst` lines 251 and 498 to 503], which is this design's characteristic; values as bytes of a stated greatest length and a description for a person, as `_bleio` has them [R1]; and open access as the default.

**Requirements**, each with what breaks without it:

| Requirement | Without it |
|---|---|
| Each example is a project file and a program of some twenty lines, with no identifier but one that Bluetooth assigned, no advertising loop, no connection, and no function handed to a device | The hobbyist copies what they cannot read, as in every system above |
| A service that Bluetooth defined and one of the person's own are stated by the same lines, on firmware built before either | A battery level waits for a release of the firmware |
| A phone's read and write are served with no turn of a process | A callback of Zephyr's waits for the engine; a busy app drops the phone |
| The table and what is advertised do not depend on a process being alive | A restart changes the table under a connected phone, and the owner's case fails |
| No byte from the air faults a program written in the obvious way | A phone app with a slip of the thumb stops the lamp |
| The next holder finds nothing of the last one's (section 13) | A value that made a process fault makes the restarted one fault again |
| The board judges every table and advertisement before it serves one, and the build names the line at fault | Zephyr reads a row for what its identifier claims, in native code; or a name is cut, met on the phone and not at the desk |

## Overview

Each example is one whole project file and one whole program. Where a project file names a pin it is the nRF54L15 board's (section 24); on another board those lines name its pins, and no program changes.

### The lamp

```toml
[devices]
led = "LED1"

[bluetooth]
name = "My lamp"

[bluetooth.service.lamp]
brightness = { bytes = 1, phone = ["read", "write"] }
```

```sml
(* A lamp whose brightness a phone sets, from 0 to 255. *)

datatype message = Changed

val step = 4000            (* nanoseconds of light for each of the 255 steps *)
val period = 255 * step    (* about a thousandth of a second *)

fun shine (led, brightness, inbox) =
  case Process.receive inbox of
    Changed =>
      ( case Bluetooth.read brightness of
          <<n:u8>> => ignore (Pwm.set (led, period, U8.toInt n * step))
        | _ => ()            (* no byte: nothing written yet *)
      ; shine (led, brightness, inbox) )

fun main ({led : Pwm.output, brightness : Bluetooth.characteristic}, inbox) =
  ( Process.watch (brightness, inbox, Changed)
  ; shine (led, brightness, inbox) )
```

The project file says that the board is called `My lamp` and has one service, `lamp`, with one characteristic, `brightness`: one byte, which a phone may read and write. The program is handed that characteristic as the field `brightness`. Whenever a phone has written, it gets the message `Changed`, reads the value, takes the one byte out of it by a pattern, and sets the LED.

The person loads it as they load `blink` (section 28), and the tool says under which name the board is seen and which services and characteristics it has, each with its identifier. In a phone app that shows a Bluetooth device's table they pick `My lamp`, find the characteristic described as `brightness`, and write `80`, one byte in hexadecimal, which is 128, as a write that asks for an answer: the LED is at half. A PWM output reaches two LEDs of the nRF54L15's board, so this lamp needs the board and a phone and nothing else.

**The second clause is not for show.** A phone may write no byte at all, and before any write the value is empty, as the lamp finds it at the first message, which a watch sends when it is set. A `case` that leaves a shape of the bytes out does not compile (section 4), so the person says what happens then: here, nothing. A write of two bytes never reaches the program: the line states one, and the firmware refuses a longer write to the phone's face.

A fault ends a process and leaves it ended (section 12) unless the project file's `[[process]]` table asks for a restart, as `examples/restart` does.

### A sensor that notifies

```toml
[devices]
sensor = "TEMPERATURE"

[bluetooth.service.thermometer]
temperature = { bytes = 2, phone = ["read", "notify"] }
```

```sml
(* A thermometer that a phone reads, and is told of when it changes. *)

datatype message = Tick

(* The chip's temperature comes in thousandths of a degree. The value is in
   hundredths: two bytes, the low one first. *)
fun measure (sensor, temperature, inbox) =
  case Process.receive inbox of
    Tick =>
      let val t = I16.fromInt (Temperature.read sensor div 10) in
        ignore (Bluetooth.write (temperature, Bytes.buildHeap <<t:i16le>>));
        measure (sensor, temperature, inbox)
      end

fun main ({sensor : Temperature.sensor, temperature : Bluetooth.characteristic}, inbox) =
  ( Process.sendEvery (inbox, Time.fromSeconds 1, Tick)
  ; measure (sensor, temperature, inbox) )
```

`Bytes.buildHeap` makes the bytes (section 7), and `Bluetooth.write` stores them. The phone reads the last value written whenever it likes. A phone that asked to be told is sent the value when a write changes it, and nothing when a write repeats it, so a program may write on every tick. At 25.00 degrees the two bytes are `C4 09`, which is 2500. A notification can be missed, so a phone that wants the present value subscribes and then reads ("Telling the phone"). The project file states no name, so the board is seen as `SMLMicro-` with four characters of its own, as `SMLMicro-3F2A`.

The sensor is the chip's own (section 29), so the example needs the board and nothing wired to it. What it measures is the chip, which is warmer than the room.

### A service that Bluetooth defines: the battery

Bluetooth assigns the battery service the identifier `180F` and its level `2A19`: one byte from 0 to 100, which a phone may read [R9, 3.1]. The lines state the two identifiers, and nothing else differs from a service of one's own:

```toml
[bluetooth.service.battery]
id = "180F"
level = { id = "2A19", bytes = 1, phone = ["read"], first = [100] }
```

```sml
(* A battery level under Bluetooth's own identifiers. The level is made up:
   it starts full and falls by one each minute. *)

datatype message = Minute

fun drain (level, inbox, percent) =
  case Process.receive inbox of
    Minute =>
      let val p = U8.fromInt (Int.max (0, percent - 1)) in
        ignore (Bluetooth.write (level, Bytes.buildHeap <<p:u8>>));
        drain (level, inbox, U8.toInt p)
      end

fun main ({level : Bluetooth.characteristic}, inbox) =
  ( Process.sendEvery (inbox, Time.fromSeconds 60, Minute)
  ; drain (level, inbox, 100) )
```

The level is made up, so that the example needs no part: this board's analog input takes no more than the supply [H26, 8.18.7], and a cell of 4.2 V is above 1.8 V even behind a divider that halves it. `first` is what a phone reads before the program's first write and after its end: the service wants a level at any time, and no bytes are none. A restart is a new made-up battery at 100. "Standard services" says why this line lists `read` alone.

### A button on the phone

```toml
[devices]
led = "LED0"

[bluetooth.service.remote]
button = { bytes = 1, phone = ["write"] }
```

```sml
(* A light that each press of a button on the phone switches over. *)

datatype message = Pressed

fun run (led, button, inbox, on) =
  case Process.receive inbox of
    Pressed =>
      let
        val presses = Bluetooth.count button
        val on = if presses mod 2 = 1 then not on else on
      in
        Pin.set (led, on);
        run (led, button, inbox, on)
      end

fun main ({led : Pin.output, button : Bluetooth.characteristic}, inbox) =
  ( Process.watch (button, inbox, Pressed)
  ; run (led, button, inbox, false) )
```

Each press is a write, of any byte. Messages merge, as every device's do (section 13), so two quick presses may bring one message; `Bluetooth.count` answers how many writes the firmware has stored since the program last asked, so none is taken twice, and none is lost below the count's bound ("What a characteristic is"). Past the bound, presses that come before the program asks are not counted, and the light can end the wrong way round. What is counted is writes and not thumbs: a phone app that sends a write again because it missed the answer has pressed twice.

### A reading on the air, with nobody connected

```toml
[devices]
sensor = "TEMPERATURE"

[bluetooth]
name = "Porch"

[bluetooth.advertisement]
reading = { bytes = 2 }
```

```sml
(* A thermometer that sends its reading to whoever listens. Nobody connects. *)

datatype message = Tick

(* The reading is in hundredths of a degree: two bytes, the low one first. *)
fun measure (sensor, reading, inbox) =
  case Process.receive inbox of
    Tick =>
      let val t = I16.fromInt (Temperature.read sensor div 10) in
        ignore (Bluetooth.advertise (reading, Bytes.buildHeap <<t:i16le>>));
        measure (sensor, reading, inbox)
      end

fun main ({sensor : Temperature.sensor, reading : Bluetooth.advertisement}, inbox) =
  ( Process.sendEvery (inbox, Time.fromSeconds 10, Tick)
  ; measure (sensor, reading, inbox) )
```

The board sends the two bytes of the reading to every scanner in range, several times a second, under an identifier that the build derives from the line's name, and its name to a scanner that asks. The first reading goes out with the first tick, ten seconds after the start, and until then the advertisement has no data. The project file states no service, so nobody can connect, and no number that somebody else would have to assign. A program for scanning shows the board; a phone's own list of devices to connect to need not ("The advertisement"). A program may have services and an advertisement together.

### A lamp of colors

A color is three bytes on the air, red, then green, then blue, so that a person writes `FF8000` as they write a color anywhere else. A pattern of one field of 24 bits makes of them the color of section 29:

```toml
[devices]
strip = "P1.11"

[bluetooth.service.lamp]
color = { bytes = 3, phone = ["read", "write"] }
```

```sml
(* A lamp whose color a phone sets: red, green and blue, a byte each. *)

datatype message = Changed

fun shine (strip, color, inbox) =
  case Process.receive inbox of
    Changed =>
      ( case Bluetooth.read color of
          <<c:u24>> =>
            ( case ColorLed.set (strip, 0, c) of
                Ok () => ignore (ColorLed.show strip)
              | Err _ => () )      (* busy: the strip's signal brings it back *)
        | _ => ()
      ; shine (strip, color, inbox) )

fun main ({strip : ColorLed.strip, color : Bluetooth.characteristic}, inbox) =
  ( Process.watch (color, inbox, Changed)
  ; Process.watch (strip, inbox, Changed)
  ; shine (strip, color, inbox) )
```

This lamp draws at an event, and the strip can refuse it while a frame is on the wire or the strip is made dark (section 29). Two promises make the refusal harmless: `Bluetooth.read` takes nothing away, so a second read has the same color or a newer one; and a strip that refused a `set` or a `show` signals when it will take one. So the lamp watches both devices with one message and draws the latest color at each, and keeps no state. It shows only after a `set` that was taken: a `show` after a refused one would send the old frame again. On the nRF54L15's board it needs a strip, a level translator and 5 V (section 24).

### The project file

| Line | States |
|---|---|
| `name = "My lamp"` in `[bluetooth]` | The name under which a scan shows the board: text of at most 29 bytes, which is fewer characters where a letter takes several. Without it the board is `SMLMicro-` and four characters of its address |
| `[bluetooth.service.lamp]` | A service. `lamp` is the person's name for it |
| `id = "180F"` in a service | Its identifier, where Bluetooth or another maker assigned one: four hexadecimal digits for one of Bluetooth's own, or the 36 characters in which a long identifier is written. Without the line the build derives one from the service's name |
| `level = { bytes = 1, phone = ["read"] }` in a service | A characteristic that holds at most `bytes` bytes, from 1 to 20, and that a phone may `"read"`, `"write"` or be told of (`"notify"`), as `phone` lists. It may state an `id`, as a service does, and `first = [100]`, the bytes that it holds until somebody writes. The program's field of that name has the type `Bluetooth.characteristic` |
| `services = ["battery"]` in `[bluetooth.advertisement]` | The services whose identifiers the advertisement lists, by their names in this file, so that an app can find boards that have them without connecting |
| `reading = { bytes = 2 }` in `[bluetooth.advertisement]` | The data and its greatest length, from 1 to what the advertisement has room for ("The advertisement"). It goes out under an identifier derived from the line's name, or under the `id` that the line states; with `company` in place of `id`, as a maker's data under the number that the Bluetooth SIG assigned that maker. The program's field of that name has the type `Bluetooth.advertisement`. One such line |

A table under `[bluetooth.service]` is a service whatever it is called. In a service a key with a plain value is a statement about the service, of which `id` is the one in 0.1, and a key with a table is a characteristic. So no characteristic is called `id` and no line of data `services`: the refusal says that the table has the word for itself. `bytes` and `phone` have no default.

**A characteristic's name is a field's name.** The process that takes a record with a field `brightness` of the type `Bluetooth.characteristic` is handed the characteristic whose line is `brightness`. So no two characteristics of an app share a name, whatever their services, and none shares one with a line of `[devices]` or with the line of data, as section 13 has it for devices. A characteristic that no class's record has is refused, as is a field that no line states, with the line to add.

`smlmc build` holds the table to these rules as it holds `[devices]` to a kind's declaration (section 13), and each refusal is one line with the file, the line, the key at fault and what to write instead: a line without `bytes` or `phone`; a characteristic's length outside 1 to 20; a `phone` that is empty or holds another word; a `first` of more bytes than `bytes`; an identifier of neither form, or one that its place may not have ("Identifiers and the description"); two characteristics of one service, or two services, with one identifier; a characteristic's name longer than its description may be; a service's name with the character that the derivation of an identifier puts between two names; a name longer than 29 bytes or not text; a line of data with both `id` and `company`; a service listed twice or not stated; and lines that do not fit the advertisement.

### What a characteristic is

A characteristic's **state** is its value, from no bytes to as many as its line states; the count of the phone's writes; and what it owes a phone that asked to be told. It lies in the driver's storage, outside every arena (section 30). From the start of the apps, and after each reset, the value is the line's first value, no bytes where it states none, the count is zero, and nothing is owed.

| Operation | Answers |
|---|---|
| `Bluetooth.read c` | `bytes`: a copy of the value as it stood at one moment, which is the program's own. No bytes where the value is empty |
| `Bluetooth.write (c, value)` | `Ok ()`: the value is `value`, whole. `Err Bluetooth.TooLong` for more bytes than the line states: nothing has changed |
| `Bluetooth.count c` | An `int`: the phone's writes that were stored since the last `count`, or since the reset. It stops at a bound that `spec/bluetooth` states, and is exact below it |
| `Process.watch (c, inbox, message)` | Section 13's watch: the message when it is set, and after a phone's write was stored |

`read` takes nothing away: a second one has the same bytes or newer ones. `Ok` from `write` says that the value is stored, and nothing of a phone. A program may write a characteristic that the phone writes too, as a switch that a hand and a phone both turn: the later write stands. A program's own write is no cause for its own watch. `count` and `read` are two operations: a write that falls between them is in the value and not in that count.

**The calls are library functions over the kind.** The kind's declaration has a take, a fill and a call, and what a program names as `Bluetooth` is a structure of the Basis over the made one (section 13, "A library over a kind"). `read` takes the value and copies it out with `Bytes.copyHeap`; `write` and `advertise` fill the lent room from the bytes they are given; `count` is the call. A program reaches neither the take nor the fill, so no function of a program's runs while a span is lent, and the two kinds are quiet as soon as they are reset. So the one cause for which an opening is declined, a span that is already lent, cannot arise: the Basis's arm for it is `General.unreachable`, and never bytes that it made up. That is a fact of programs that `smlmc` compiled: an image made otherwise can hold the kind's take and fill as any kind's, and section 13's rules of a lent span, of `Busy` and of a reset hold for it.

**The phone's side.** The firmware checks the count of the bytes and nothing else.

| A phone's | Is |
|---|---|
| read, where `phone` has `read` | answered from the value, from whatever offset it asks within it; of an empty value, with no bytes |
| write that asks for an answer, from the value's start, of no more bytes than the line states, where `phone` has `write` | stored whole: it replaces the value, is counted, and signals the program |
| write of more bytes, or from another offset | refused with Bluetooth's error for it. Nothing is stored, counted or signaled |
| write that asks for no answer; write in parts | ignored; refused. 0.1 offers neither |
| asking to be told, where `phone` has `notify` | kept for the connection. It is no write of the value, and is not counted |
| anything that `phone` does not list | refused |

**Telling the phone.** A `write` of the program that changes the value owes one attempt to tell the phone that is subscribed then; one that writes the bytes that are there owes nothing. What is owed merges, and a phone's write that is stored cancels what the thread has not yet taken: the value is then the phone's own, and it is told nothing of it. In one step the driver's thread copies the value into storage of its own and takes the debt and the connection with it, and from there the sending is the thread's: Zephyr may keep it waiting for a buffer before it copies the bytes [H53, `subsys/bluetooth/host/gatt.c` lines 2648 to 2662], and whatever a phone, a program or a reset does meanwhile changes nothing of the copy; the sending's end pays no debt made after it. The thread sends one thing at a time, so the driver has one such copy. Until that step a reset discards the debt, and a disconnection or the end of a subscription cancels it. An attempt that Zephyr refuses is dropped and counted in the report, and no later `write` of the same bytes repeats it.

So a subscribed phone gets one attempt for each change that no later one overtook, and no more is promised. A phone that must have the present value subscribes and then reads: a state is stated with `read` beside `notify`, and `notify` alone is for a service that defines it so.

**One effect at a time.** A phone's read, a phone's write, a program's `read`, `write` and `count`, and a reset each have one effect on a characteristic's state as a whole, before or after each other one, and none waits. A read sees one value, never the bytes of one write with the length of another. A `count` answers a number and makes it zero in one step, so a write is in that answer or in the next. A reset discards exactly what came before it. The signal to the program is no part of this state: it is the ready flag of section 13, which the driver sets and the engine's observation alone clears, so a message may come behind a `count` or a reset and find a count of zero. How a core gives the order is the driver's to establish.

### Which cases the latest value serves

| What a write means | Served by |
|---|---|
| A state: a color, a level, a switch, a set point. The last write says everything | The value; with `read` and `notify` where both sides set it |
| An event without content: a button, a trigger, a step | `count`. Ten presses before the program runs are ten |
| Writes that must all be acted on, in order: keys typed, commands, a file | Not served: the value keeps the last. This is a stream, and 0.1 has no queue: one needs a size, an answer to the phone when it is full, and a rule for what a restart leaves in it |

### Identifiers and the description

Bluetooth tells services and characteristics apart by identifiers of 128 bits. Those that it assigned itself have a short form of 16 bits, which stands for a place among the long ones: `180F` and the long identifier at that place are one, and the build and the board compare them as one.

**Stated.** A line states the identifier of what somebody else defined: `"180F"` for Bluetooth's battery service, or the 36 characters of another maker's. The build checks the form and the place, and nothing of the meaning ("Standard services").

**Derived.** A service or a characteristic of the person's own states none, and the build derives one: for a service from its name in the project file, for a characteristic from its service's name and its own. The rule is the name-based identifier of RFC 9562 [R8, 5.5], so that anybody can compute it with a standard tool; the namespace and the text that is hashed are `spec/bluetooth`'s.

- Nobody draws an identifier or copies one from an example, and the same names give the same identifiers in every project and on every board: a phone app or a page written once for a `lamp` with a `brightness` serves every such lamp. Two projects that mean different things by the same names cannot be told apart, so who changes what a value's bytes mean gives it another name.
- A renamed service or characteristic is another one to the phone. Who must keep an identifier through a rename states it, with the value that the build printed.
- Nothing but the names enters: a new bound, another list in `phone` or another board changes no identifier.

The image states every identifier in full, its 16 bytes, however it came about and whether or not it has a short form, and the firmware serves what the image states. So an image has one spelling of each, and the two forms of a short one meet in the build alone.

**What an identifier may not be.** One rule governs: every row that the radio's stack reads for more than its bytes is made by the firmware, in the form that the stack expects of it, and an image fills only the values of the places it is allowed. Zephyr knows the row that declares a characteristic by that row's identifier, and takes the row's data for a structure of its own [H53, `subsys/bluetooth/host/gatt.c` lines 1922 to 1935 and 3047 to 3056]; a value's row under that identifier would hand native code the driver's bytes as that structure. And the firmware's own two services have characteristics that Bluetooth allows once on a board, as its name, or that a phone finds by their identifier wherever they stand, as the table's digest [R5, Vol 3, Part C, 12.1 and 12.2; Part G, 7.3; H53, `subsys/bluetooth/services/gap_svc.c` lines 146 to 177 and `subsys/bluetooth/host/gatt.c` lines 1103 to 1129]. So a characteristic states none of the table's own identifiers, of a declaration or of a descriptor, and none of those characteristics; a service states none of the table's own and neither of those two services, and a line of data is held to the same as a service, under whose identifier it goes out. The table's own are the two blocks of short identifiers from which Bluetooth assigns declarations and descriptors, each kept whole, so that a descriptor assigned later is kept as well. `spec/bluetooth` states which identifiers each place may have. The build refuses the others with the line, and the board refuses them again ("How the lines reach the board"): this is the safety of native code, and no compiler is trusted with it. An identifier is sent in 16 bits where it is one of Bluetooth's short ones and in 128 otherwise, in the table and on the air: the firmware sends none in 32 bits [Part G, 2.5.1].

**The description.** Beside each characteristic the firmware serves a description for a person, as Bluetooth defines it [R5, Vol 3, Part G, 3.3.3.2], so that an app which shows descriptions shows `brightness` and not 36 characters. It is a parameter of the characteristic, into which the build writes the line's name: text in UTF-8 within a bound, served by its length and never by a terminator. What a phone app shows of it is the app's, and the lamp's page promises a display only for the apps that a check with a phone in hand found to give it.

### The advertisement

**What is on the air.** While no phone is connected the board advertises, and a scanner that asks gets a second packet, the answer to a scan. Together they carry:

| Field | Where | Bytes |
|---|---|---|
| Flags, which say how the board may be found | advertisement | 3 |
| The data | advertisement | 18 and its greatest length under an identifier of one's own; 4 and its greatest length under a short identifier or a company's |
| The listed services | advertisement | 2 and 2 for each short identifier; 2 and 16 for each long one |
| The name | answer to a scan | 2 and its length |

Each packet has 31 bytes. So the name may have 29, and the data and the list share 28: a reading of 10 bytes under an identifier of one's own, or a maker's data of 24, or one listed service of the person's own with 6 bytes of a maker's data. The name stands in the answer to a scan, since a name and a long identifier do not fit one packet. A receiver that only listens gets the advertisement alone, which is why the data stands there.

**The list.** Bluetooth has one list for each width of identifier, marked complete or incomplete [R6, Part A, 1.1]. The firmware marks a list complete where it names every service of its width that the apps state, whichever app stated them; its own two services are neither listed nor counted, as that section asks.

**A width of which nothing is listed has no field, which departs from the letter of that section.** It says that a board with no service of a width "shall" mark that width's list "as complete with no Service UUIDs", and that a list left out "shall be interpreted as an empty incomplete-list". Sent as asked, the empty lists cost 2 of the 31 bytes for each width, 6 for a board that lists nothing, and the room for data would differ from one board to the next. Neither Zephyr's samples [H53, `samples/bluetooth/peripheral/src/main.c` lines 188 to 195] nor the Supplement's own example of an advertisement [R6, Part A, 2.1.2] sends one, so the firmware of 0.1 sends none: a scanner reads of such a width that there may be more services where there are none, and nothing else differs.

**How the board is found.** With a characteristic bound the board can be connected to, and sets the flag by which every phone's search finds it. With none it is Bluetooth's broadcaster [R5, Vol 3, Part C, 9.1.1]: its advertisements can be scanned and not connected to, and it sets neither flag of a search, as that section requires. A program for scanning shows such a board and asks for its name; a phone's own list of devices to connect to may leave it out [9.2.6]. The field of flags stands in both, so the budget is one number.

**When the lines do not fit, the build says which**, in one line with each line's bytes and what to change:

```
porch.toml:9: the advertisement has 28 bytes for its list and its data, and these lines need 38: services = ["weather"] 18 and reading 20, each with an identifier of your own, which is long; take the service out of the list
```

**Changing it while the program runs.** The name and the list are stated and do not change. The data is the program's to set: `Bluetooth.advertise (d, value)` replaces it whole, with at most the stated bytes, and answers as `Bluetooth.write` does. From the start, and after a reset, the advertisement has no field of data at all, so a scanner sees no reading where there is none; an `advertise` of no bytes sends the field with its identifier and no data, which is another thing. Three things are kept apart:

- **What is wanted**: the name, the list and the latest data. An `advertise` and a reset change it at once, each as one effect.
- **What the radio was handed.** The driver's thread hands Zephyr what is wanted, from a copy of its own, one update at a time. When an update ends, the thread compares what it handed over with what is wanted then, so an update that began before a reset or a newer `advertise` settles nothing of them.
- **What is on the air.** Until Zephyr has taken an update the old data is sent, and the advertisement under way may carry either [R5, Vol 4, Part E, 7.8.7]. Zephyr replaces the advertisement and the answer to a scan in two steps, each of which can fail [H53, `subsys/bluetooth/host/adv.c` lines 793 to 842].

So a reset withdraws a reading from what is wanted at once, and from the air when the radio has taken the change; no instant is promised. An update that Zephyr refuses stays outstanding and is tried again after a pause that `spec/bluetooth` states, for which the thread sleeps, and the report says for as long that one is outstanding. 0.1 does nothing more about a radio that refuses for good (tracker `bluetooth_update_refused_for_good`). How often the board advertises is a number of `spec/bluetooth`, several times a second.

**Whose data it is.** The data goes out under an identifier, of one of two kinds.

- *An identifier of one's own.* Bluetooth has a field for data that belongs to a service, behind that service's identifier [R6, Part A, 1.11]. A line that states neither `id` nor `company` gets the identifier that a service of the line's name gets: `reading` here and a service `reading` anywhere are one identifier. A line may state an `id`, as a service does, for a format that somebody else defined. This is the hobbyist's way: it claims nobody's name and waits for nobody's assignment.
- *A company's.* A maker's data begins with a company identifier, which the Bluetooth SIG assigns "to member companies requesting one" [R7, section 7]. A line that states `company` sends its data so. It is a product's way: the list sets no number aside for a test or for a person without a company, so no example here states one and the build has no default.

**A board that only advertises** states an advertisement and no service. Nobody can connect to it: there is nothing to read, and a stranger who connected would stop the advertising for as long as they stayed. **While a phone is connected** the firmware of 0.1 does not advertise; the data is kept, and what the program sets meanwhile goes out when advertising starts again.

**Everybody receives it.** What is advertised is sent to every receiver in range, with no connection and no question, and no pairing would change that: a reading that only its owner should have is advertised by no board ("Security").

### How the lines reach the board

Everything of `[bluetooth]` travels as needs with requests (section 13). The board's table lists its radio as a unit that occupies no pad, under one name, `BLUETOOTH`, once for each kind: for `Bluetooth.characteristic` with as many places as the firmware has storage for characteristics, and for `Bluetooth.advertisement` with one. A line of `[bluetooth]` names no entry; the build writes `BLUETOOTH`.

- **A characteristic's line** is the request of the need of its field. Its parameters are the service's identifier and its own, the greatest length, the first value, a flag for each thing that a phone may do, the description, and the line's place among its service's lines. The identity of the kind (section 13) is the two identifiers, so one identifier in one service has one holder on a board.
- **The advertisement** is one need, whose parameters are the name, the listed identifiers, the identifier that the data goes out under and the data's greatest length. Where the project file has a line of data, the need is that field's, and the process that takes the field holds the device. Where it has none, the need is a **setting** of section 13: its owner is the app, so it is bound and configured as any other and gives no process an argument, an operation, a watch or a reset. A project file that states neither a name nor an advertisement has no such need, and the firmware advertises its default name and nothing else.
- **A service is no need.** It is what the characteristics that state its identifier have in common.

**The board judges the whole.** Section 13's load judges each need by itself: its entry, each value within what the entry admits, a place, one holder of an identity. What makes a table and an advertisement right lies between the needs, and an image is input whoever built it. So before an app is activated, admission runs the unit's check of section 13 over the effective bindings of `BLUETOOTH`, of both kinds: those of the apps admitted so far and of the one it judges, policy's among them, and nothing that policy keeps for an app that is not admitted. The check is a function of those bindings and of nothing else: it starts no radio and calls no driver. `spec/bluetooth` states its rules, and the build's refusals and the board's are made from that one specification:

- every identifier is one that its place may have, a short form and its long one taken as the same;
- the name and each description are text in UTF-8 within their bounds, and the name holds no zero byte, at which Zephyr's own name would end [H53, `subsys/bluetooth/host/hci_core.c` lines 5270 to 5299];
- a first value is no longer than its characteristic's greatest length, and a characteristic lets a phone do something;
- the list holds whole identifiers, each once, each of a service that those bindings give the table and none of the firmware's own, so a list names services of its own app or of apps admitted before it;
- a service has characteristics of two apps only where policy bound them;
- the advertisement has data where a process holds it and none where it is a setting, which nobody could set, and its data goes out under an identifier or a company's number and nothing else;
- both packets fit their 31 bytes, by the one calculation of `spec/bluetooth` that lays them out from those bindings. The build's fit and its diagnostic, the driver's packets and the tests' vectors are that calculation's, and nothing counts a packet's bytes beside it.

An app whose need breaks a rule is refused with the rule and the need named, as section 13 refuses, and gives back what it took: an optional app is left out and the others stand. No driver is handed what it must refuse (section 13).

What follows is section 13's, with nothing written for Bluetooth:

- **The load judges the lines.** A board without a radio refuses the app as for every missing name: this board has no `BLUETOOTH`. A length beyond what the entry admits, a characteristic too many for its places, and a second holder of one identifier are refused with the need named.
- **A product's policy has the last word.** A maker binds each need, the advertisement with the maker's own name and company identifier among them, and lets a request name nothing of `BLUETOOTH`. A binding names a need by its owner, so one that binds the app's setting hands no process the advertisement. The ready-made firmware lets any app name the entry.
- **Two apps on one board.** The table is the characteristics of all of them, within the places. The services stand in the order in which the bindings first name them. A service's rows stand in the order of the load of their apps and, within an app, of its lines: a line's place is a key of that order and never an index, and where policy puts two apps into one service, that service's order is policy's to get right. The advertisement has one place: a second app that states a name, a list or data is refused with the first named. What the radio does is the board's and no app's: the board can be connected to as soon as any app holds a characteristic, and a phone that stays connected keeps every app's data off the air. So an app that only advertises is a broadcaster where nothing else binds a characteristic, which a product's policy sees to; and neither of two authors designed the service that their lines would make together, so only policy puts them into one. The ready-made firmware holds one app (section 28), so this is a product's case.
- **On a desk** `smlm` binds the needs to the fake (section 21), whose script gives a program bytes as a phone would have written them and records what the program writes and advertises.

A process is handed at most as many devices as `spec/image` bounds; a program with more characteristics divides them among its processes.

### Standard services

A service that Bluetooth defined has a specification of its own. The lines can state any of it; what holds them to the specification is this.

| Rule of Bluetooth | Who keeps it |
|---|---|
| A characteristic that notifies has the descriptor in which a phone subscribes [R5, Vol 3, Part G, 3.3.1.1] | The firmware, for every line whose `phone` has `notify` |
| A value's bytes: their count, their order, their unit | The program. The firmware holds the count to the line's greatest and serves whatever bytes the program wrote |
| A value that is there whenever a phone reads: "When read, the Battery Level characteristic returns the current battery level" [R9, 3.1.1] | The program while it runs. Before its first write, and after its end, the phone reads the line's first value, which is right only for a value that is valid then: a real cell at 8 would read 100 after a fault. A line without one answers no bytes then |
| A subscribed phone is told of every change, as that section requires of a level that notifies | Not kept: one attempt for a change, and a refused one is dropped. Such a value is stated with `read` alone, and the phone asks; the battery's service requires `read` and leaves `notify` open [R9, table 3.1] |
| A written value that its service wants refused when it is wrong [R5, Vol 3, Part G, 4.9.3] | Not kept: the firmware has stored and answered a write before the program sees it |
| A service's required characteristics, what a phone may do with each, and the required ones before the others in the table [Part G, 3.3.1] | The person, who reads the service's specification: the build has no table of services, and a service's characteristics stand in the order of their lines |
| That a short identifier is one Bluetooth assigned, and to what the person means | The person. The build checks its form and its place |
| Other descriptors that a service requires, and encryption where it requires that | Not offered in 0.1 |

So the firmware supplies the table and the stated operations, and a program has a service of Bluetooth's where every requirement of it can be met by those operations and by values that stay valid through the start, the run and a restart. The battery of the example is a simulated one that starts full. For the others the lines give the identifiers and the bytes and not the service, and no page of ours calls that the service. Whether each service's specification allows the description that the firmware serves was not checked; Bluetooth defines that descriptor as optional for any characteristic [Part G, 3.3.3.2].

### The firmware's part

Everything that is not a characteristic's value or the advertised data is the firmware's, done by the radio driver in Zephyr's contexts (section 30):

- **The table.** At the configuration of each characteristic (section 13) the driver adds its rows under the service that its identifier names, in the order that "Two apps on one board" gives. When every device is configured the firmware registers the table whole, then starts Zephyr's host, then advertises. Where Zephyr refuses any part of it, nothing of the table is served, the radio stays off and the report says so; the apps run. A firmware whose apps bind nothing of `BLUETOOTH` starts no radio. The table changes only with the admitted apps, which change only at a start of the firmware.
- **Advertising** starts by itself, and again after a phone has left, once Zephyr has given the connection's storage back [H53, `include/zephyr/bluetooth/conn.h` lines 2270 to 2303]. No program asks for it or stops it. With one phone connected the firmware of 0.1 does not advertise, so a second phone does not see the board until the first lets go.
- **The name** is also what a connected phone reads as the board's name, and no phone can write it.
- **What the firmware reports.** Beside what section 28's report holds: whether the radio started, whether it advertises, whether a phone is connected, whether an update of the advertisement is outstanding, the count of notifications that Zephyr refused, and the four characters of the default name, each a number and no text. They hold after the program has stopped: the firmware goes on serving the table and the name, and what a phone writes then is kept and reaches nobody. As it ends, the loading tool says what the last report gave of the radio and what was outstanding, and concludes nothing of a value from its line (section 28). The tool holds the image and prints the name, the services and the identifiers from there.

### Ends and restart

A device's reset (section 13) is the boundary, whatever ended its holder and whether or not another follows. At the reset a characteristic's value is its first value and its count zero, with no debt, and the data is withdrawn from what is wanted of the advertisement. It touches nothing else: not the link, the table, a phone's subscription, the name or the list (section 30).

So when the lamp's process faults and restarts, the phone stays connected, and the lamp is dark until the phone writes again: the new process finds the value empty. A write that the old process never read is gone, as is one it read and faulted on. A write after the reset is new input: a holder that starts finds it, and where none starts it stays, read back by the phone and acted on by nobody. A sensor's characteristic is empty from the fault until the restarted process writes, so a phone reads no bytes and not a temperature that nobody measures any more.

The kinds have one end policy, so no line states one.

### When another program is loaded

Loading resets the board into its load mode (section 28), which drops the link with no exchange and runs no radio and no engine. The next start serves the new program's table. No table changes under a link.

A phone addresses a characteristic by its row in the table, and the new program can have another characteristic in a row. A board whose table differs from one program to the next has to say that its table can change, and the firmware does: it serves Bluetooth's characteristic for that and the digest of the table [R5, Vol 3, Part G, 2.5.2, 7.1 and 7.3]. That is what obliges a phone that is not paired to read the table anew at each connection, or to compare the digest with the one it remembered; of a board that does not say so, a phone may keep the table for good. Both are options of Zephyr's that the port states among those it relies on [H53, `subsys/bluetooth/host/Kconfig.gatt` lines 114 to 139]. A phone that keeps to the rule finds the new table. One that uses a remembered row writes to whatever characteristic is there now, and the firmware cannot tell what it meant. Zephyr registers a table before its host starts without telling any peer [`subsys/bluetooth/host/gatt.c` lines 1700 to 1705], so nothing of the firmware's repairs a phone's memory. The digest covers what Bluetooth defines for it [Part G, 7.3.1]: each service, each characteristic's identifier with what a phone may do, and each descriptor's row; no value, bound, first value or description's text. Two programs that differ only in those have one digest, and a phone that keeps its rows for them is right to. So the lamp's page says how each app it names is made to read the table again; that no remembered row is ever written is not promised, and this protocol cannot give it.

### Nothing is encrypted, and how encryption comes later

The owner decided that 0.1 has no pairing and no encryption, and that the documentation says plainly that anybody nearby can connect and set the lamp (section 20). The firmware has no pairing in it and stores nothing of a peer, so Zephyr writes no flash for one (section 30, "Flash").

No operation of a program names a link's security, so encryption later changes lines of the project file and the firmware, and no program: a characteristic's line gains `access = "encrypted"`, with the default `open`, and every project file and program of 0.1 stays as it is. What that design has to weigh: the person meets the phone's question whether to pair, at the first use and whenever either side has forgotten the other [R4]; and it keeps out somebody who only listens and lets in anybody who pairs, since a board without a display or keys can compare no number and so recognizes nobody, and calling that secure would promise what it does not do.

### Left out of 0.1, and how each fits

Each fits the surface above, and none is built.

- **A stream of bytes**, as a serial line over Bluetooth, and with it writes that must all arrive in order: the same line of the project file, with a field whose type is a reader or a writer of streams. The type of the field says whether a characteristic is kept as a value or read as a stream, as it says for a pin whether it is an input or an output; a full ring is refused to the phone's face.
- **Longer values**: the greatest length is a number of `spec/bluetooth` and of the firmware's packets; a write in parts stays refused until a design says what half of one is.
- **Telling with an answer** (Bluetooth's indication) and **writes that ask for no answer**: each one more word of `phone`.
- **More in the advertisement**: how often the board advertises, as a key; and advertising beside a connection, which is the firmware's.
- **That a phone connected or left**, which the owner left out of 0.1 (section 20): a device of its own with a watch and one call, for a light that shows it, with no change to a characteristic's operations. A program keeps its values right whether or not anybody listens.
- **Several phones at once**: a number of the firmware; `count` counts the writes of all, and each that asked is told. **Connecting out** to other boards: other kinds on the same entry and other tables under `[bluetooth]`.
- **The calls that lend**, a `read` and a `write` with a function of the program's ("Alternatives considered"); **encryption**, above; **a value kept over an end**, as a second end policy, so that a lamp comes back in its color; **two characteristics of one identifier in a service**, which Bluetooth allows; **descriptors of one's own**; loading a program over the radio (section 28).

## Invariants

1. **No callback of the radio waits for a program.** Holds because a read is answered from the value and a write is stored in it, each one effect that waits for nothing. Broken by a driver that asks the engine. Checked by section 30's progress case, with the engine thread held while a phone reads and writes.
2. **What a program reads is one whole value of at most the stated bytes.** Holds because the driver stores one form of a phone's write and no other, whole and within the bound, beside the span that the take lends and never into it, and the Basis copies from that span. Broken by a driver that stores the first bytes of a longer write, or writes into a lent span. Checked by the conformance cases of each form, and by the case that writes from the phone's side at each step of a read.
3. **No pattern over bytes from the air can fault.** Holds by sections 4 and 7: a match is exhaustive or does not compile, and a pattern reads only bytes that are present. Checked there; here by the lamp's case under writes of every length.
4. **A characteristic's state changes as a whole.** "One effect at a time", above. Broken by a reset that sets the value back and clears the count in two steps, between which a phone's write is counted and lost. Checked by the cases that interrupt a reset, a read, a write and a count at each of their steps.
5. **What the thread has taken to send is its own, and its end settles nothing newer.** Holds because the thread copies the bytes and takes the debt in one step and sends from the copy, and because the end of an update is compared with what is wanted then. Broken by a sending that reads the characteristic after its wait in Zephyr, or clears the debt when it ends; by an update whose end clears what a reset made outstanding. Checked by the cases of a reset, a phone's write and a `write` while a sending waits, and of a reset while an update is under way.
6. **The table does not change while an app runs, and a process's end changes values and the advertised data alone.** Holds because the table is made of the admitted apps' bindings and registered once, and a device's reset is the only thing an end does (section 30's invariant 5). Broken by a reset that registers again or drops the link. Checked by the lamp's fault case: the phone's rows serve after the restart.
7. **The next holder finds nothing of the last one's.** Holds because the reset discards what came before it. Broken by a reset that keeps the bytes or the count. Checked by the fault case: the new process reads the first value and counts none.
8. **The radio starts only on a table and an advertisement that the board itself judged.** Holds because the unit's check runs over the effective bindings before an app is activated, and the driver makes the table and both packets from those bindings by `spec/bluetooth`'s rules. Broken by a rule that the build alone checks; by a driver that cuts a name to fit. Checked by hand-assembled images, one for each rule, and by the packets of each kind of admitted combination.

## Interfaces

- **To programs:** the structure `Bluetooth` of the Basis, with its two kinds and four functions, over the structure made from one declaration in `basis/kinds` (section 13, "A library over a kind").
- **To the project file:** the table `[bluetooth]`, which `smlmc build` reads and judges as it does `[devices]`.
- **To the image:** needs with requests, one of which may be a setting. No section, instruction or load step is added; admission gains the check of "The board judges the whole".
- **To the driver:** section 13's tables of the two kinds, with each device's parameters handed over at its configuration, and section 30's six requirements.
- **To the person:** the name, each characteristic's description on the air, what the build refuses and what the loading tool prints. Every name that a tool shows, a board's as a scan gives it and a description read back among them, goes through that tool's escaping funnel, whoever built the image.
- **`spec/bluetooth`:** the namespace and the text from which an identifier is derived; which identifiers each place may have; the rules of admission's check; the layout of both packets, with their budgets and when a list is complete; the bounds of a value, a name, a description, the data and the count; the count of places; the forms of a phone's write and what each is answered; the order of the table; the default name's form, how often the board advertises and the pause before a refused update is tried again.

## Concurrency and failure

Three contexts touch a characteristic and the advertised data: Zephyr's host thread, which serves the phone; the driver's thread, which tells a phone and updates the advertisement; and the engine thread, in the kinds' functions. "One effect at a time", "Telling the phone" and "Changing it while the program runs" are the whole contract among them.

- **Two things at once** have an order. A phone's write is before a reset, and gone with the old holder, or after it, and new input. A phone's write while the program reads leaves the program's copy as the bytes stood, and its signal brings the program back. Of writes faster than their reader the last stands, on either side.
- **A phone leaves and another comes while a sending waits.** The sending was for the first and ends with its connection; the second is owed nothing until it subscribes and a value changes.
- **A process ends inside `read` or `write`.** The reset abandons the span that was lent (section 13), and a `write` that had not closed has changed nothing.
- **The radio fails to start, or Zephyr refuses the table.** The characteristics work as storage, the report says that the radio did not start, and nothing reaches a program: no operation of these kinds has a case for it.
- **The firmware makes the port quiet.** It retires the radio and the driver's thread with what it was sending (section 30). Zephyr keeps the callbacks that were registered with it when its Bluetooth is disabled [H53, `include/zephyr/bluetooth/bluetooth.h` lines 361 to 393], so the firmware sees to it that no callback, thread or row of the table reaches an engine that was given up or storage that the next one is handed.

## Security

Section 30's trust model is unchanged: bytes from the air are parsed first by Zephyr's host and controller, native code with the firmware's whole authority.

**What reaches a program.** A count, a signal, and bytes of at most the stated length, which the phone chose freely (invariants 2 and 3). What the program computes from the bytes is its own: a program that divides by a number from the air, indexes with it or drives a motor from it checks it as it checks any input.

**What an image can make the firmware build.** A table and two packets, from parameters that the board judged together (invariant 8): no identifier that Zephyr would read as a row of another sort, no text that ends elsewhere than its length says, nothing that does not fit. The compiler's refusals are for the person; the board's are the boundary.

**What a program puts on the air.** Its values, the data, the name, the identifiers and the descriptions, each within a bound that the load compared. An image may call its board anything and state any company's identifier: the radio cannot tell a lamp from a program that claims to be a maker's beacon. On the ready-made firmware whoever loads a program decides that, as they decide everything it does (section 3); a product's policy binds the advertisement itself.

**What the radio is allowed.** The firmware of 0.1 serves the admitted table, the descriptions, the name and what Bluetooth's protocol requires, and nothing else: the name and the descriptions cannot be written by a peer, a characteristic without `write` cannot be written, no peer can pair and nothing of a peer is stored. These are options of Zephyr's configuration, some of which default the other way, as a name that a peer may write does once a name can be set while the firmware runs [H53, `subsys/bluetooth/services/Kconfig.gap_svc` lines 20 to 25]. So the port states them among the options it relies on, with those of "When another program is loaded", and the build fails when the resolved configuration differs (section 30), or when the firmware's own services as configured have a characteristic that `spec/bluetooth` does not keep from an image. Pairing's cost to the engine is measured in a test configuration of the port's own, not in the firmware that ships.

**What anybody in radio range can do to a board of 0.1**, with a phone and a free app:

- see that the board is there, its name, the services it lists and its data, and know the board again wherever it advertises, since its name does not change;
- connect, and by staying connected keep the owner's phone from finding the board and keep it from advertising;
- read every characteristic that a phone may read and write every one that a phone may write, with any bytes within its length, as often as they like, and so make the program do whatever it does with its devices or with what it advertises;
- listen to what the owner's phone reads and writes, which is not encrypted.

They cannot load or read the program, change the table or the name, or reach anything that is not a characteristic, short of a defect in Zephyr's host or controller.

**What they can make the firmware spend:**

| Work | Its bound |
|---|---|
| What the driver keeps for a characteristic | One value of its stated length, one count that stops at its bound, one signal that merges, one debt that merges |
| The program's turns, allocations and messages | The app's budgets, as for any input: a `read` allocates at most the stated length |
| Observing a device, delivering its signal, a reset after a fault that valid bytes caused | Section 11's bounds on observation, service and mandatory work, which are the host's and not the app's |
| Zephyr's controller, host and kernel, and the driver's thread | The firmware's configuration and the load that the board measured (section 30), outside fuel |

Past the last bound the engine starves, and where the watchdog then resets the board, the ready-made firmware waits in its load mode for a person (section 28). So 0.1's Bluetooth is for a lamp and a thermometer, and not for a lock, a heater or anything that must not be switched or stopped by a neighbor. The page that teaches the lamp says this where it tells the person to open the phone app.

## Verification

Each passing case is paired with a seeded fault that proves the code under test ran.

- **The project file**, in the compiler's suite: each refusal of "The project file" by its whole text, from one accepted file with one change; the six examples accepted as they stand, and the lamp without its second clause refused as a match that is not exhaustive; a list and data of 28 bytes accepted and of 29 refused. Seeds: the fit computed without the flags, which accepts the 29; names compared within one service only, which accepts two characteristics of one name.
- **The identifier.** A pair of names gives one identifier in two builds and two projects, equal to the one that a standard tool computes for `spec/bluetooth`'s namespace [R8]; a line of data and a service of one name have one identifier; a renamed service changes its own and its characteristics'; a changed length changes none. Seed: a derivation that hashes the length too.
- **The board's own check**, on a host, with hand-assembled images that no build writes, each from one admitted image with one change and refused with exactly its rule and its need: a characteristic under the identifier of a characteristic's declaration, and one under the identifier of the board's name and of the table's digest; a service that states one of the firmware's; a description and a name that are not UTF-8, and a name with a zero byte; a first value longer than its bound; a list with half an identifier, with one twice and with a service that the table lacks; packets one byte too long; a second app's request into the first one's service; a list that names a service which only an app that was left out would have had, whatever policy keeps for that app. Admitted: those two apps under policy's bindings; an optional app's refusal leaves the first as it was. Seeds: each rule removed, which admits its image; the kept identifiers looked for as the two bytes in which Bluetooth writes them, which admits the 16 that an image states. The check has a fuzz target and calls no driver, which is counted.
- **The programs, on a desk**, under `smlm` with the generated fake. The lamp: the script gives one byte, no bytes and, as only a fake can, three, and the LED follows the first alone. The button: a burst of writes behind one message is counted whole. The battery: the level falls from 100 and stays at 0. The lamp of colors: a color given while a frame is on the fake's wire is refused by `set` and followed by no `show`, and after the strip's signal the frame ends at that color. The sensor and the broadcaster write the script's temperatures. Seeds: a lamp that takes the first byte of any value, which follows the three; a button that reads for a change in place of the count, which misses the second press; the lamp of colors without the strip's watch, which keeps the old frame, and one that shows after a refused `set`, which sends the old frame again.
- **The store's conformance**, the driver's own code on a host with Zephyr's side faked. Each form of invariant 2: a write of no bytes, of the greatest length and of one more, one that asks for no answer, one in parts, one from another offset, reads at each offset, and each thing that `phone` does not list; none but the one form stores, counts or signals, and a subscription is not counted. A read, a write, a count and a reset interrupted at each of their steps by a phone's read and write: the lent bytes never change, no write is counted twice or lost, and a count at its bound stays there. Telling: changes apart from each other are each told once; of a burst the last is told; repeated bytes are not told; a refused attempt is dropped and counted and the next change is told; a phone's write over a debt not yet taken cancels it, and the phone is told nothing; a reset, a phone's write and a `write` while a sending waits in the fake leave the bytes that were taken sent and the new value told; a phone that leaves, and one that comes, while a sending waits. Seeds: a driver that stores the first bytes of a long write; a phone's write stored into a lent span; a count read and cleared in two steps; a reset in two steps; a sending that reads the value after its wait; one that clears the debt at its end; one that tells on every `write`; a debt that outlives a phone's write. The phone's side has a fuzz target, with the bytes, the offset and the flags as Zephyr hands them.
- **The advertisement**, on the same host: both packets for each kind of admitted combination equal `spec/bluetooth`'s, with a list that names every service of its width marked complete and one that does not marked incomplete, no list of a width of which nothing is listed and none of 32 bits, and the flags of a board with a characteristic and of one without; an `advertise` of no bytes sends the field without data; a burst of `advertise` hands the fake the last data once; a reset while an update is under way is followed by an update without the data; a refused update, and a failure of the second of its two steps, stays outstanding in the report and is tried again whole after the pause, for which the thread sleeps. Seeds: a name cut to fit; an update for every call; an update's end that clears what the reset made outstanding; a list always marked complete; a retry with no pause.
- **Copies and steps**, counted at each boundary: a phone's stored write is one copy into the driver's storage; a `read` copies the value at most once inside the driver and once into the process, with one allocation; a `write` copies the caller's bytes once into the lent room, with at most one copy at its close and no allocation in the heap, its callback's closure lying in a region, counted from the Basis's function as compiled with each optional optimization off and on; a `count` is one exchange; a sending is one copy into the thread's storage and one into Zephyr's buffer. Seeds: a driver that keeps a further copy; a `read` that allocates twice.
- **The firmware given up**, against the fake and on the board: a second engine with other services and other storage after the first was made quiet, once while a sending waited and once after the radio failed to start; no callback, thread or row reaches the first one's storage. Seed: a quiet that leaves the thread with its copy.
- **The lamp on the board** (section 30's case), from a project file that restarts its process: a write from the peer changes the wave on the LED's pad; the process faults while a write that it has not read is in the characteristic; the peer's next read succeeds on the same link and answers no bytes; the restarted process reads no bytes and serves the next write. Seeds: a reset that drops the link; a reset that keeps the bytes, after which the new process shows the old brightness.
- **The sensor on the board**: the peer subscribes, is told of each change that stands alone and of no repeated value, and reads the same bytes; a fault while a sending waits leaves the restarted sensor's first value told. Seed: a sending that clears the debt at its end.
- **The broadcaster on the board**, which needs no connection: a peer that scans, asks, and shows every advertisement and not the first alone sees the name and the data under the derived identifier and a changed reading after it; after a fault, once the report shows no update outstanding and the advertisement then under way has passed, it sees no field of data until the restarted process advertises, ten seconds after its start; and it is refused a connection; a peer that only listens sees the data and no name. Seed: a reset that leaves the data wanted.
- **The battery and the button on the board**: the battery's service is found under `180F` with its level under `2A19`, whose one byte is 100 before the program's first write, the program's value after it, and 100 again after a fault; ten writes sent faster than the button's program runs are counted as ten. Seeds: a first value left out, which answers no bytes; a count that answers one for a burst.
- **Another program on the board**: after programs whose characteristics are reordered, removed, renamed and of one length in one row, the digest differs where what Bluetooth defines as its input differs, and is the same where only a bound, a first value or a description's text does; the peer that reads the table anew finds the new one, and a write to a remembered row is recorded for what it did; a peer tool that cannot write to a row it remembered is recorded as not having run that case. What the host's Bluetooth and each named phone app remember of an unpaired board, and how each is made to read again, is a record and no pass.
- **With a phone in hand**, recorded as a person's check and never as a pass: the board is found by its name in the apps the lamp's page names, on both phone systems; what each app shows of a description, of the advertised data and of a board that cannot be connected to; `80` gives half brightness.

## Costs

- **A `read`** is section 13's take and one copy more: the scoped call's steps and two calls of the driver, in which the driver copies at most the value's bytes into the span it lends; then one allocation of the value's length in the process's heap and one copy into it, which is the copy that isolation requires of a program that keeps bytes. The least is the take alone, which the form that lends has. **A `write`** is a fill: one copy of the caller's bytes into the lent room, and at the close at most one copy and one comparison of that length. Its callback captures the caller's bytes, and the Basis places that closure in a region, as section 19 does for a take's, so the function allocates nothing in the heap; the bytes that a program builds for it are an allocation of the program's. **A `count`** is one device step. The prices are provisional until the longest path of each operation is measured against the board's R (section 13).
- **A changed `write` or `advertise`** makes one signal to the driver's thread, a kernel call, whose masked stretch section 30 holds against what the controller allows, unmeasured as the others. **A sending** copies the value once into the thread's storage, and Zephyr copies it once into its buffer.
- **A characteristic's RAM** is unmeasured. The driver keeps twice its greatest length, the value and the span that is lent, with its first value, its two identifiers, its description and its count; the thread's one copy, as long as the longest value, once for the driver; Zephyr's table takes three rows for a characteristic, four where it notifies, and one for each service, some 20 bytes a row on a 32-bit core [H53, `include/zephyr/bluetooth/gatt.h` line 262]; the subscription's state and the driver's thread with its stack come on top. The count of places is provisional in `spec/bluetooth` until the firmware is linked with an empty and a full table, within section 24's RAM (tracker `bluetooth_values_unverified`).
- **A phone** costs Zephyr's connection with its buffers; section 30's figures are of a sample with other services and with pairing, and are neither the cost of one connection nor proof of one. The table's digest brings a cipher of Zephyr's into the firmware, whose flash and RAM are unmeasured too.
- **An image** holds a need and a request for each characteristic, with two identifiers of 16 bytes, its description and its first value, and one for the advertisement. A description repeats the field's name, which is the price of handing no driver a name. **Admission's check** is one pass over the bindings of the two kinds, whose count the places bound, and calls no driver.

## Alternatives considered

- **Kinds told apart by what the phone may do**, so that a `write` to a value that only the phone sets does not compile. Rejected: Bluetooth lets the board set any of its values, and the list in the project file could then contradict the field's type.
- **Values as numbers of a stated format**, a color or an integer that crosses in a call. Rejected by the owner (section 20) for what it cannot state: a value of Bluetooth's own with five bytes, text, two fields in one value. The bit syntax is the typed reader.
- **A `read` that lends the bytes to a function of the program's, and a `write` that builds in the lent room**, as section 13's take and fill are written. They copy and allocate nothing, and the library is made of them. Not public in 0.1: a beginner's first program would hold a function for the device to call, an option and a result around one byte; and a function of the program's that runs while a span is lent can ask the same characteristic again, an answer `Busy` that the simple call would have to hide or pass on. The copy it costs is of 20 bytes at most, and the form is one binding in the Basis when a program shows the need. **`Bluetooth.write (c, <<87:u8>>)`**, without `Bytes.buildHeap`: not a form of the language, whose builder names where it builds (section 7).
- **A read that is refused while nothing was written**, in place of a first value. Rejected: one state the more, whether a value was ever written, and a service that wants a value at any time has none still. A first value is a parameter and no state.
- **The table stated in the program**, as every surveyed library does. Rejected: it would exist only while a process runs and be made again at each restart, under a connected phone, and a device would be opened by the program, which section 13 excludes.
- **The table as a section of the image**, with kinds that name their row. Rejected: a format, rules of admission, a policy for products and a fake of its own, each written for Bluetooth, where a request already has them. The additions to section 13 serve any kind.
- **An identifier as four numbers of 32 bits, and no parameter of bytes.** Rejected: a name has no such form, and a rule that takes one apart and puts it together on both sides is a string of bytes written the long way.
- **The advertisement's need given to a class whose record does not name it**, in place of a setting. Rejected: it would tie the name to the life of whichever process the build chose. **Every driver handed the name of its need's field**, for the description. Rejected: a change of every kind's configuration for one consumer, and a text on the air that policy could not bind.
- **The build alone judging the table, or a board that advertises nothing where the lines do not fit.** Rejected: an image is input, and what Zephyr does with a row is native code's safety; and a board that falls silent takes a second app's characteristics off the air with it.
- **Identifiers derived by the firmware, or drawn at random by a tool.** Rejected: a stated one is needed anyway for what somebody else defined; and a drawn one is 36 characters that the person must not touch and that examples spread by copying.
- **Services as tables directly under `[bluetooth]`**, as `[bluetooth.lamp]`. Rejected: a service could not be called `name` or `advertisement`, and every key added later would take a name from somebody's project file.
- **The whole advertisement as bytes that the program builds.** Rejected: a person would count lengths and types by hand, and a wrong byte makes a board that nobody finds.
- **A company identifier for a desk**, as the `0xFFFF` that Zephyr's sample of a broadcaster sends [H53, `samples/bluetooth/broadcaster/src/main.c` line 17], or a default. Rejected: the documents read assign it to nobody and set it aside for nothing, and a beginner would put on the air a number that no rule gives them. Data under an identifier of one's own needs none.

## Risks and open questions

The owner's question, a tracker item: **the phone app** (`bluetooth_phone_app`), which the lamp's page names: the generic apps that show any device's table; a page of ours; or a maker's app. Recommended: the generic apps in 0.1. The owner accepted the calls and the project file's lines (section 20). The error `TooLong`, the entry `BLUETOOTH`, the advertisement's `services` and section 29's `Temperature.sensor` and `TEMPERATURE` were not among what was shown: they follow what was accepted and are this design's own choice.

Unverified or unbuilt, each with what settles it (tracker `bluetooth_values_unverified`): that the six programs compile as written, shown so far only behind stand-ins for the kinds; what a characteristic and a phone cost in RAM, and so the count of places; what the table's digest costs the firmware; the price and the masked stretch of a `write` that wakes the driver's thread; what the phone apps show of a description, of the advertised data and of a board that cannot be connected to; what a phone remembers of an unpaired board's table; that the color LED's library signals as section 29 states; and that the open controller on this board's silicon holds a connection at all (section 30). `spec/trace` does not have section 13's additions yet (tracker `trace_spec_lags_devices`).
