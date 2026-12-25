# Reading a voltage

An analog input answers the voltage on a pin, for example that of a potentiometer
wired between the 3.3 V supply and ground with its middle leg on `A0`. Never put
more than 3.3 V on such a pin.

A program names the input in what its entry takes, `{knob : Analog.input}`, and
the project file says which pin that is:

```toml
[devices]
knob = "A0"
```

Two functions read it, and each measures once:

- `Analog.read knob` answers from 0 to 65535: 0 at ground, 65535 at the supply.
  Use it for a potentiometer, where only the part counts.
- `Analog.microvolts knob` answers millionths of a volt: 1650000 is 1.65 V. It is
  as true as the board's 3.3 V supply, whose real voltage the board does not
  measure.

## A broken converter reads as 0 V

The part of the chip that measures can fail. If it does not answer in its time,
both functions answer 0, and your program cannot tell that from an input at
ground. There is no error to handle, and no report says so. This is a limit of
version 0.1.

It takes a broken chip, so most programs need do nothing about it. If a wrong 0
could do harm, for example by switching a heater on, wire the sensor so that a
good reading is never 0, and treat 0 as a fault.
