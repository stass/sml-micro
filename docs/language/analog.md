# Reading a voltage

An analog input answers the voltage on a pin, for example that of a potentiometer
wired between the board's supply and ground with its middle leg on `A0`. Never put
more than the board's supply on such a pin.

| Board | Analog inputs | Supply | `65535` is |
|---|---|---|---|
| KB2040 | `A0` to `A3` | 3.3 V | 3.3 V |
| Pico | `A0` to `A2` | 3.3 V | 3.3 V |
| nRF54L15-PDK, firmware built with Zephyr | `P1.12` | 1.8 V as delivered | 1.8 V |

If you have set the nRF54L15-PDK's supply above 1.8 V, every voltage from 1.8 V up
reads as `65535`.

A program names the input in what its entry takes, `{knob : Analog.input}`, and
the project file says which pin that is:

```toml
[devices]
knob = "A0"
```

Two functions read it, and each measures once:

- `Analog.read knob` answers from 0 to 65535: 0 at ground, 65535 at the supply, or up
  to a hundredth or two beside them.
  Use it for a potentiometer, where only the part counts.
- `Analog.microvolts knob` answers millionths of a volt: 1650000 is 1.65 V. On the
  KB2040 and the Pico it is as true as the 3.3 V supply, whose real voltage the board
  does not measure. The nRF54L15 compares with a voltage of its own, true to about one or two hundredths.

## A broken converter reads as 0 V

The part of the chip that measures can fail. If it does not answer in its time,
both functions answer 0, and your program cannot tell that from an input at
ground. There is no error to handle, and no report says so. This is a limit of
version 0.1.

It takes a broken chip, so most programs need do nothing about it. If a wrong 0
could do harm, for example by switching a heater on, wire the sensor so that a
good reading is never 0, and treat 0 as a fault.
