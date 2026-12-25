# Blink an LED

This page takes you from a board in its box to a blinking LED. You need to know
nothing about the language. It was tried on one computer, a Mac, with one board, an
Adafruit KB2040, and there as far as the messages go: the board said that it ran, but had no
LED wired to it.

## What you need

- An Adafruit KB2040 with its rows of pins soldered on, and a USB cable that carries
  data. Some cables only charge.
- An LED, a resistor between 220 and 1000 ohms, a breadboard and two wires.
- A terminal, and an editor for plain text.
- The program `smlm`, the file `smlmicro-0.1-kb2040.uf2` for the board, and the
  program `picotool`, which `smlm` uses to reach the board.

There is no download yet, so for now the first two are made from a copy of this
repository. That step, and only that one, is for somebody who has built programs from
source before: if you have not, ask such a person to do it for you. It takes the tools
under [Building and checking](../README.md#building-and-checking), the
[Arm Toolchain for Embedded](https://github.com/arm/arm-toolchain/releases) (here in
`~/toolchains/ATfE-23.1.0`), and, in the copy of the repository:

```sh
brew install picotool
eval $(opam env)
make fetch BUILD="$HOME/smlmicro"
make firmware BUILD="$HOME/smlmicro" CC="$(brew --prefix llvm)/bin/clang" \
    ARM_TOOLCHAIN="$HOME/toolchains/ATfE-23.1.0"
```

This makes the file for the board in `smlmicro/firmware` in your home directory, and
`smlm` in `smlmicro/bin`. So that your terminal finds `smlm`, type this in every new
terminal window; without it you get `command not found: smlm`:

```sh
export PATH="$HOME/smlmicro/bin:$PATH"
```

## 1. Put SMLMicro on the board, once

1. Unplug the board. Hold its button BOOT down, plug the board in, and let go. The board
   now waits for a file.
2. In the terminal, type:

```sh
picotool load -v -x ~/smlmicro/firmware/smlmicro-0.1-kb2040.uf2
```

It ends by saying that the board was restarted.

**Without picotool:** while the board waits, it also shows itself as a drive named `RPI-RP2`,
and dragging `smlmicro-0.1-kb2040.uf2` onto that drive is meant to do the same. We have not
seen that work yet. On our Mac the drive was refused and went away at once, with nothing
copied, so a drive that is gone does not yet mean success.

## 2. Wire the LED

Unplug the board first. Then make this chain, each part joined to the next:

```
 board, pin 7 ---- resistor ---- long leg [LED] short leg ---- board, ground (G or GND)
```

- An LED has a long leg and a short one. The long leg goes to the resistor.
- Never leave the resistor out: it protects the LED and the board.
- Push the board into the breadboard across the gap in its middle. The five holes in a
  row on one side of the gap are joined, and the gap parts them from the other side. So
  whatever is to be joined goes into one such row: a wire in the row of pin 7 is joined to
  pin 7.

```
 the row of pin 7     wire 1, one end
 a free row           wire 1, other end     resistor, one leg
 a second free row    resistor, other leg   LED, long leg
 a third free row     LED, short leg        wire 2, one end
 the row of ground    wire 2, other end
```

Plug the board in again, this time without holding a button.

## 3. Make it blink

In the terminal:

```sh
cd ~
smlm new blink
cd blink
smlm run
```

`smlm new` makes a directory with two files. `blink.sml` is the program, and
`blink.toml` says which pin the LED is on. `smlm run` puts the program on the board, and
says:

```
Built blink, 964 bytes.
Found a KB2040 running SMLMicro 0.1.
Running. led is D7. It starts by itself whenever the board has power.
Ctrl-C ends this command and leaves the program running.
```

The LED goes on and off again twice in every second. If it stays dark, turn the LED around: it works one way
only. Then check that the wire is in the row of pin 7.

Press Ctrl-C, that is, hold Control and press C. The LED goes on blinking. The
program stays on the board: it starts again whenever the board has power, from a phone
charger too. To take the program off the board, type
`smlm stop`.

## 4. Change the speed

Open `blink.sml` in your editor. This line is there twice:

```sml
   Process.sleep (Time.fromMilliseconds 250);
```

It waits for 250 thousandths of a second: once while the LED is on, and once while it is
off. Change both `250` to `100`, save the file, and type `smlm run` again, still in
the directory `blink`. The new program takes the place of the old one.

To keep the LED off for longer than it is on, write a larger number in the second line, the
one under `Pin.set (led, false);`.

For an exact rhythm, as of a clock, a pause is not enough: the time of the work between the
pauses is added to them. For that there are ticks, which `Process.sendEvery` asks for; see
[Waiting for messages](language/waiting.md).

## 5. Change the pin

Unplug the board, move the wire from the row of pin 7 to that of pin 5, and plug the board
in. Then open `blink.toml` and write `"D5"` for `"D7"`:

```toml
led = "D5"
```

Save the file and type `smlm run`. The names are those beside the pins: for pin 5 both
`"5"` and `"D5"` will do, and for A0 it is `"A0"`. The program itself does not change.

## What the messages mean

A message that begins with a file's name and a number, such as `blink.toml:2:`, is about that
line of that file. `smlmc`, which some begin with, is the part of SMLMicro that reads your
program; `smlm run` starts it.

**You wrote a pin that is not there:**

```
blink.toml:2: led = "D77": this board has no output pin D77. It has: ...
The board runs no program until this is put right.
```

Take one of the pins that it lists, and type `smlm run`.

**You wrote something that the language does not take.** The program that was on the board
before stays there and runs on. The second number is the place in the line.

- `blink.sml:8:4: this name is not bound`: there is nothing of that name. Capital letters
  count: `Pin.Set` is not `Pin.set`.
- `blink.sml:9:41: type mismatch in the argument of an application: expected int, found
  real`: a value of the wrong sort. You get this for 2.5 in place of 250, since the time must
  be a whole number (`int`), and 2.5 is not one (`real`).
- ``blink.sml:16:1: syntax error: `fun` is not expected here``: a parenthesis is missing
  above this place, sometimes several lines above: here the last one of line 12.
- `blink.sml:9:4: type mismatch in the applied expression, which must be a function: expected
  'a -> 'b, found unit`: a `;` is missing at the end of that line.
- Another `type mismatch`, or a `cyclic type`, that is long and makes no sense: look for a
  missing `;` at the end of that line or of one above it.

**`smlm` does not reach the board:**

- `No board found. Plug one in with a cable that carries data. If it does not run SMLMicro
  yet, hold BOOTSEL while you plug it in.` Try another cable. BOOTSEL is the button that the
  KB2040 calls BOOT.
- `This board does not run SMLMicro yet.` Do step 1.
- `Another command is using the board, such as an smlm run in another window.` Press Ctrl-C
  there.
- `picotool is missing. Get it with: brew install picotool` Type what it says.

## A board that does not answer

No program that you write can damage SMLMicro on the board. If yours fails or never ends,
correct it and type `smlm run`.

If `smlm run` still does not reach the board, try these in turn until one works:

1. Unplug the board, plug it in, and type `smlm run`.
2. Unplug it, hold BOOT while you plug it in, and type `smlm run`. This works whatever your
   program does.
3. Do step 1 of this page again. The board then has SMLMicro afresh and no program; your
   files on the computer are not touched, and `smlm run` puts the program back.

To use a pin for a relay or a motor, read first
[what a pin does when your app ends](language/devices.md).
