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
datatype msg = Tick
fun blink (self, led, lit) : unit =
  case Process.receive self of
    Tick => ( Pin.set (led, lit) ; blink (self, led, not lit) )
fun main ({led : Pin.output}, self) =
  ( Process.sendEvery (self, Time.fromSeconds 1, Tick) ; blink (self, led, true) )
```

```toml
[devices]
led = "D7"
```

```
smlmc build blink.toml blink.sml blink.img
smlm-load blink.img
fan: power = "D7": D7 is in use by the app blink (led)
```

The two commands build the app and load it through the board's USB connector, after which the board starts its apps afresh; moving the LED to D9 is one edited line and the same two commands. The last line is what a second app, `fan`, gets if it is loaded later and asks for D7 too: where the firmware's selection has `blink` before `fan` and `fan` as an optional app, `fan` is left out at that start, and blink runs with its pin. The loading tool, named `smlm-load` here, and the firmware it talks to are planned and not designed (section 13, "Risks and open questions").
