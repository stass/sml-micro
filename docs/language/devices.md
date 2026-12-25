# What a pin does when your app ends

Your program switches a pin, and one day it stops: it is finished, it made a
mistake, or the board was reset. This note says what the pin does then, how you
choose that, and when your choice does not count.

## Which pin, and what it does at the end

The app's project file names each device that the program takes, by the name
printed on the board. The short form names the pin and nothing else:

```toml
[devices]
led = "D7"
```

When the app ends, this pin is let go: the board no longer drives it. That is also
how the pin is each time the board starts, so whatever you wired to it meets
nothing new.

If something else is right for your part, say so with `end`. The pin's name then
stands under `at`:

```toml
[devices]
relay = { at = "D5", end = "high" }
```

| `end` | The pin after the app has ended |
|---|---|
| `"release"` | is let go, as in the short form |
| `"low"` | is driven low |
| `"high"` | is driven high |
| `"hold"` | stays as the program last set it |

Choose by what you wired. Many relay boards switch **on** when their input is low:
for one of those, `"high"` is off. `"hold"` keeps whatever a program that made a
mistake left behind, so it is right only where both levels are harmless.

Any other word is refused when you build the app, and the message lists the words
that you can write.

## When it happens

It happens whenever the process that has the pin ends: it returns, or it stops at a
mistake such as a division by zero.

A program that hangs has not ended, and its pin stays as it is.

## When it does not happen

**`end` does nothing when the chip itself resets.** When you press the reset button,
or when the power fails or dips, the pin is let go, whatever `end` says, and stays
so until your program runs again and sets it.

**It does nothing either when the firmware itself fails, or while you load new
firmware.** The pin can then stay as it was, even switched on, until the board is
reset.

So if your relay, motor or heater must be off at such a time, `end` is not enough.
Use a resistor that pulls its input to the level that means off (up to the supply or
down to ground): it holds that level whenever the board does not drive the pin. It
cannot win against a pin that is still driven, so for anything that can hurt somebody
or start a fire, use a protection that does not depend on the board at all.

## The firmware can say no

The firmware on the board has the last word:

- it can refuse an `end` for a pin that must not stay driven. The app is then not
  started, and the message names the pin;
- in a finished product, its maker may have fixed which pin your app gets and what
  the pin does at the end. Your line then changes nothing.
