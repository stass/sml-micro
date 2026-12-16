# 19 Walkthrough · receive to report

The parser process of the sensor app keeps one piece of state, a drop counter. The driver owns the receive ring and announces frames with a message. `Rx.take` hands the next frame to a non-retaining callback as a loan. The callback matches the frame in place and sends a three-field summary along a route to the reporting app.

```sml
datatype msg    = FrameReady | Stop
datatype report = Summary of {flags : u8, t : i16, peak : u32}
datatype status = Accepted | Dropped | Invalid

(* val Rx.notify : rx * msg mailbox * msg -> u32
   val Rx.take   : rx * local (local bytes -> status) -> status option *)

@noheap @nosuspend
fun consume (frame, out) =
  case frame of
    <<0xA7:u8, 1:u3, flags:u5, n:u16be, t:i16le,
      data:bytes(n)>> =>
      if n > 512 then Invalid
      else region r limit 128 in
        let
          val bins = Array.newIn (r, 16, 0w0 : u32)
          val _ = Histogram.fill (bins, data)
          val peak = Histogram.maximum bins
        in
          case Service.send (out, Summary {flags = flags, t = t, peak = peak}) of
            Ok () => Accepted
          | Err _ => Dropped
        end
      end
  | _ => Invalid

@noheap
fun loop (self, rx, out, drops) =
  case Process.receive self of
    Stop => ()
  | FrameReady =>
      let
        val taken =
          region r limit 192 in
            Rx.take (rx, (fn frame => consume (frame, out)) at r)
          end
        val _ = case taken of
            SOME Accepted => ()
          | SOME _ => Counter.record drops 0w1
          | NONE => ()
      in loop (self, rx, out, drops) end

fun main ((), self) =
  let
    val rx = Board.sensorRx
    val _ = Rx.notify (rx, self, FrameReady)
  in loop (self, rx, Routes.samples, Counter.create ()) end
```

The types carry the protocol. The callback parameter of `Rx.take` is `local`, so the closure may live in a region, and the frame it receives is `local`, so it cannot be kept. `msg` and `status` are enums, `report` and `status option` are flat sums, and `send` returns a flat sum, so none of them allocates. The outer limit of 192 bytes covers the 12-byte closure and the nested 128-byte region of `consume`, because a nested region is bounded by its parent's ceiling. `Rx.take` is a scoped import (section 13): the VM runs the callback itself, inside the region that the loan opens. The notification is level-triggered: if another frame is ready when `Rx.take` returns, `FrameReady` becomes pending again.

**Resource trace.** The process waits in `receive` with no region open and no loan. A frame arrives. The interrupt handler writes the completion and rings the doorbell, and the driver adapter fires the registration, which makes `FrameReady` pending. The process becomes ready and receives the message into a slot. It opens a region and places the 12-byte closure in it. `Rx.take` opens the loan's own region above that, with the loan descriptor in it, and calls the closure. The callback matches the frame in place, opens a third region, reserves 68 bytes for the histogram and increments 16 bins. If the process is paused, the loop index and region marks stay with it and other processes run. On resume it encodes the 7-byte summary into the reporter's mailbox in one step and leaves the histogram region. Returning from the callback leaves the loan's region and returns the buffer. Then the outer region is left. A full mailbox counts a drop without holding the input block. `loop` calls itself outside any region, so the call is a proper tail call and the frame stack does not grow. In steady state this path allocates zero collected bytes per frame. `@noheap` makes that a build-time fact, and the high-water marks confirm it at run time.

