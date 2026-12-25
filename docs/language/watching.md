# When a device has something to say

A color LED takes a moment to pass a picture on: while it does, `ColorLed.set` and
`ColorLed.show` answer `Busy` and change nothing. A program that draws at each tick of a
timer needs no more than that, since its next tick draws again. One that draws only when
something happens would keep the old color. It **watches** the LED:

```sml
datatype message = Show of u32 | Ready

fun draw (led, color) =
  ( ColorLed.set (led, 0, color)
  ; ColorLed.show led )

fun light (led, inbox, color) =
  case Process.receive inbox of
    Show next => (draw (led, next); light (led, inbox, next))
  | Ready => (draw (led, color); light (led, inbox, color))

fun main ({led : ColorLed.strip}, inbox) =
  ( Process.watch (led, inbox, Ready)
  ; light (led, inbox, Color.rgb (255, 0, 0)) )
```

`Process.watch (device, inbox, message)` puts the message into the process's own mailbox
once at the start, and then each time when an operation that the device refused is worth
another attempt. So the last color that arrived is always shown in the end, and once it
is, nothing more comes. The rule is short: **who draws at a tick needs no watch; who
draws at an event watches the device.**

* It works for a device of any kind. For a [button](buttons.md) the message says that
  the pin has changed since the program last read it. A device that never refuses or
  changes anything, such as a pin that is only an output, sends the first message and
  no other.
* The message says only "try again". What there is, the operation tells.
* Messages of one watch that wait in the mailbox are one.
* A device has one watch. A second `Process.watch` of it takes the place of the first.
* `Process.watch` answers a token, with which `Process.cancel` ends the watch.

Each watch needs one of the process's `registrations`. A project file that does not
mention them gets one for each device that the process could watch, beside those for its
timers and answers. One that states fewer is told at the build, since a process that
watches them all would stop with the fault `Quota`:

```
lamp.toml:7:1: [[process]] registrations is 1, and the class is handed 2 of a kind of device
that the program watches, each watch taking one: a process that watches them all stops with
Quota; write registrations = 2, and one more for each timer and reply target, or remove the
line and the build writes it
```
