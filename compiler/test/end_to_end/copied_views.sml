(* Builds that copy views and write zeros at computed sizes, in the heap
   and in a region: a source with no other reader is moved by the
   collection of the reserve that copies it, and a copy or a run of zeros
   longer than a chunk goes on after a pause. *)
fun frame (kind : u8, n : u16, body : bytes) =
  Bytes.buildHeap <<kind:u3, _:pad(5), n:u16le, body:bytes(n max 512), _:pad(8 * ((4 - (n + 3) mod 4) mod 4))>>

fun size (b : bytes, n : int) = case b of <<_:u8, rest:bytes>> => size (rest, n + 1) | _ => n

fun grown (n : int, body : bytes) =
  if n = 0 then body
  else grown (n - 1, frame (U8.fromInt n, U16.fromInt (size (body, 0)), body))

fun sum (b : bytes, h : int) =
  case b of <<x:u8, rest:bytes>> => sum (rest, (h * 31 + U8.toInt x) mod 65521) | _ => h

fun shifted (b : bytes, zeros : int) =
  case b of
    <<_:u3, tail:bits>> =>
      region r limit 512 in
        case Bits.buildIn (r, <<1:u5, tail:bits, _:pad(zeros), 1:u1>>) of
          <<_:u5, first:u16, _:bits>> => U16.toInt first
        | _ => ~1
      end
  | _ => ~2

fun main () =
  let val b = grown (7, Bytes.buildHeap <<1:u8, 2:u8, 3:u8>>)
  in (size (b, 0), sum (b, 7), shifted (b, 700)) end
