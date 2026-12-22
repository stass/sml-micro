(* Frames built in the heap and in a region, fields in both byte orders,
   with values live across each heap build, whose reserve may collect. *)
fun header (version : u8, kind : u8, sequence : u16, time : int) =
  Bytes.buildHeap <<version:u4, kind:u4, sequence:u16le, time:i32>>

fun frames (n : int, built : bytes list) =
  if n = 0 then built
  else frames (n - 1, header (0w1, 0w2, 0w772, n) :: header (0w1, 0w3, 0w5, ~n) :: built)

fun times (built : bytes list, sum : int) =
  case built of
    [] => sum
  | <<_:u8, _:u16, time:i32>> :: rest => times (rest, sum * 3 + time)
  | _ :: rest => times (rest, sum)

fun local_frame (x : u64, y : i16) =
  region r limit 64 in
    case Bits.buildIn (r, <<x:u40, y:i13>>) of
      <<_:u37, a:u3, b:i13>> => (a, b)
    | _ => (0w0, 0)
  end

fun main () = (times (frames (5, []), 0), local_frame (0wx1234567, ~4096))
