# 19 Walkthrough · receive to report

The parser process of the sensor app keeps one piece of state, a drop counter. The driver owns the bytes it receives and announces them with a message. `Stream.take` lends the bytes received and not yet used to a non-retaining callback, which returns how many it used. The callback parses one frame in place and sends a three-field summary along a route to the reporting app.

```sml
datatype msg    = Arrived | Stop
datatype report = Summary of {flags : u8, t : i16, peak : u32}

(* val Process.watch : 'k Process.device * 'm Process.mailbox * local 'm
                       -> Process.token
   val Stream.take   : Stream.reader * local (local bytes -> int)
                       -> (int, Stream.Take.error) result *)

(* The bytes used: a frame, one byte of noise, or none of a frame that
   is incomplete and can still fit. *)
@noheap @nosuspend
fun consume (input, out, room, drops) =
  parse input with
    <<0xA7:u8, 1:u3, flags:u5, n:u16be, t:i16le,
      data:bytes(n max 512)>> of
    Done bits =>
      region r limit 128 in
        let
          val bins = Array.newIn (r, 16, 0w0 : u32)
          val _ = Histogram.fill (bins, data)
          val peak = Histogram.maximum bins
          val _ =
            case Service.send (out, Summary {flags = flags, t = t, peak = peak}) of
              Ok () => ()
            | Err _ => Counter.record drops 0w1
        in bits div 8 end
      end
  | Need k => if (k + 7) div 8 <= room - Bytes.length input then 0 else 1
  | Bad (_, _) => 1

@noheap
fun loop (self, rx, out, room, drops) =
  case Process.receive self of
    Stop => ()
  | Arrived =>
      ( region r limit 192 in
          ignore (Stream.take (rx,
            (fn input => consume (input, out, room, drops)) at r))
        end
      ; loop (self, rx, out, room, drops) )

fun main ({rx : Stream.reader}, self) =
  ( Process.watch (rx, self, Arrived)
  ; loop (self, rx, Routes.samples, Stream.room rx, Counter.create ()) )
```

The types carry the protocol. The process is handed its reader in the record its entry takes (section 13). The callback parameter of `Stream.take` is `local`, so the closure may live in a region, and the bytes it receives are `local`, so they cannot be kept. `msg` is an enum, `report` is a flat sum, and `send` and `take` return flat sums, so none of them allocates. The outer limit of 192 bytes covers the closure and the nested 128-byte region of `consume`, because a nested region is bounded by its parent's ceiling. `Stream.take` is a scoped call (section 13): the VM runs the callback itself, inside the region that the scope opens. `Need` is held to the transport's bound, which `Stream.room` gives (section 7, "Fragmented input"): a frame that is incomplete and still fits uses nothing and is lent again with the bytes that follow. One message handles one frame in one operation, because the count the callback returns is the take's commit, and the watch owes another attempt whenever a take took input and more remains (section 13).

**Resource trace.** The process waits in `receive` with no region open and no scope. A frame arrives. The driver publishes its bytes, sets its ready flag and wakes the host loop; at its next observation the engine clears the flag and owes the delivery, and a service tranche, in a service turn within the service allowance (section 11), makes `Arrived` pending. The process becomes ready and receives the message into a slot. It opens a region and places the closure in it. `Stream.take` opens the scope's own region above that, with the descriptor in it, and calls the closure. The callback parses the frame in place, opens a third region, reserves 68 bytes for the histogram and increments 16 bins. If the process is paused, the loop index and region marks stay with it and other processes run. On resume it encodes the 7-byte summary into the reporter's mailbox in one step and leaves the histogram region. The closing instruction hands the driver the count used and leaves the scope's region. Then the outer region is left. A full mailbox counts a drop, and the frame is used all the same, so the driver's room is not held for it. `loop` calls itself outside any region, so the call is a proper tail call and the frame stack does not grow. In steady state this path allocates zero collected bytes per frame. `@noheap` makes that a build-time fact, and the high-water marks confirm it at run time.

## A light on any pin

Someone connects an LED to the pin marked D7 of a board that runs its ready-made firmware. The program names a kind, and the `[devices]` table of the app's project file names the pin (section 13, "Choosing a device"):

```sml
fun blink led =
  (Pin.set (led, true);
   Process.sleep (Time.fromMilliseconds 250);
   Pin.set (led, false);
   Process.sleep (Time.fromMilliseconds 250);
   blink led)

fun main ({led : Pin.output}, _) = blink led
```

```toml
[devices]
led = "D7"
```

```
$ smlm new blink
Made blink/blink.sml, the program, and blink/blink.toml, which names the LED's pin.
To put it on your board: cd blink && smlm run
$ cd blink
$ smlm run
Built blink, 964 bytes.
Found a KB2040 running SMLMicro 0.1.
Running. led is D7. It starts by itself whenever the board has power.
Ctrl-C ends this command and leaves the program running.
^C
The program runs on. To stop it: smlm stop
$ smlm run                           # with led = "D77"
blink.toml:2: led = "D77": this board has no output pin D77. It has: D0 D1 D2 D3 D4 D5 D6 D7 D8 D9 D10 SDA SCL SCK MOSI MISO A0 A1 A2 A3 TX RX 2 3 4 5 6 7 8 9 10 CLK MO MI
The board runs no program until this is put right.
$ smlm run                           # with a division by zero in line 6
Running. led is D7.
blink.sml:6: the process main stopped: it divided by zero (DivideByZero).
The program stopped. The board is ready: fix the program and run it again.
$ smlm run                           # with List.nth (shades, 9) in line 5, of four
Running. led is D7.
blink.sml:5: the process main stopped: it went past the end of something (Bounds), in nth, basis/list.sml:181, reached from blink.
The program stopped. The board is ready: fix the program and run it again.
$ smlm run                           # with a list that grows at every tick
Running. led is D7.
blink.sml:6: the process main stopped: it ran out of heap (HeapLimit).
Its heap is 88480 bytes, the default for 1 process. To try more, if the board has room, add to blink.toml:
    [[process]]
    heap_space_bytes = 176960
The program stopped. The board is ready: fix the program and run it again.
$ smlm stop
Stopped. The board has no program and starts none at power on.
```

What `smlm run` says when it cannot do that:

```
No board found. Plug one in with a cable that carries data. If it does not run SMLMicro yet, hold BOOTSEL while you plug it in.
2 boards found. Unplug all but one.
This board does not run SMLMicro yet. Hold BOOTSEL, plug it in, and drag the file for your board, such as smlmicro-0.1-kb2040.uf2, onto the drive that appears.
The board is in its loader and holds no SMLMicro. Drag the file for your board, such as smlmicro-0.1-kb2040.uf2, onto its drive, RPI-RP2.
The board did not go into its loader. Hold BOOTSEL, plug it in, and run this again.
The write did not finish. What the board holds is not known until it reports: run this again.
blink.toml:2: led = "D7": lamp has D7 already, on line 3. Give each its own.
blink.toml:9: heap_space_bytes = 300000: the program needs more memory than this board has, and this is its largest size.
The board was unplugged. The program starts again when the board has power.
There is no project file, a file NAME.toml, in this directory. Run smlm run where the project is.
There are 2 project files in this directory: blink.toml lamp.toml. Keep one project in a directory.
blink.toml needs its program, blink.sml, beside it, and there is none.
The board has no program. Run it again.
The program on the board is damaged. Run it again.
The board runs SMLMicro 0.1 and this smlm builds for 0.2. Drag the file for your board, such as smlmicro-0.2-kb2040.uf2, onto the board, or use smlm 0.1.
The board went back to its loader instead of starting. If no button was held, SMLMicro itself failed: please report it.
picotool is missing. Get it with: brew install picotool
```

A board that is loaded over its serial port, as the nRF54L15's is, needs no `picotool`; about its port `smlm run` says:

```
No board found.
The serial port /dev/cu.usbmodem1 is there, and nothing on it says SMLMicro.
Press the board's reset button and run this again. If a serial terminal is open, close it first. A new board needs SMLMicro installed before its first program.
```

or, of the port, that it `is in use by another program, such as a serial terminal. Close that program and run this again.`, and later

```
The board does not answer. Press its reset button and run this again. If that does not help, install SMLMicro on it again. Nothing was written.
The connection to the board was lost. Check the cable, plug the board in and run this again. What the board holds is not known until it reports: run this again.
```

`smlm run` builds the app, writes it into the board's app slot through the board's USB connector and restarts the board, which then starts the program at every power on; moving the LED to D9 is one edited line and the same command. The firmware judges the pin's name at each start and reports the refusal in numbers, and `smlm` words it from the project file and the names the board gave. A fault is reported the same way, as a code offset that `smlm` turns into a file and a line from the image it built. The project file is those two lines: every size of the app is written by the build, and a size that runs out is reported with the key that states it (section 12, "Manifest"). The lines are examples; the slot, the firmware and what each command does are section 28's.
