(* Flat and scalar datatypes: the spec/layout cases u32_option,
   result_unit_send_error, left_right, enum, single_nullary, real_option,
   float_payload (its flat datatype), nested_option, nested_tag,
   summary_record and u64_payload (its flat datatype and tuple), and a
   writer, alone and in a flat datatype. *)

datatype sendError = Full | Closed | TooLarge
datatype ('a, 'b) outcome = Ok of 'a | Err of 'b
datatype leftRight = Left of u32 | Right of u32 * u32
datatype level = Low | Mid | High
datatype token = Token
datatype gain = Muted | Level of {gain : f32, offset : real}
datatype reading = Idle | Reading of u8 * u32 option
datatype summary = Summary of {flags : u8, t : i16, peak : u32}
datatype absent = Never | At of u64

fun any () = any ()
fun u1 (x : u32 option) = 1
fun u2 (x : (unit, sendError) outcome) = 1
fun u3 (x : leftRight) = 1
fun u4 (x : level) = 1
fun u5 (x : token option) = 1
fun u6 (x : real option) = 1
fun u7 (x : f32 option) = 1
fun u8 (x : gain) = 1
fun u9 (x : u32 option option) = 1
fun u10 (x : reading) = 1
fun u11 (x : summary) = 1
fun u12 (x : absent) = 1
fun u13 (x : (u64 * u64) option) = 1
fun u14 (x : (bool, char) outcome) = 1
fun u15 (x : Buffer.writer option) = 1
fun u16 (x : Buffer.writer * bool) = 1

fun main () =
  u1 (any ()) + u2 (any ()) + u3 (any ()) + u4 (any ()) + u5 (any ())
  + u6 (any ()) + u7 (any ()) + u8 (any ()) + u9 (any ()) + u10 (any ())
  + u11 (any ()) + u12 (any ()) + u13 (any ()) + u14 (any ())
  + u15 (any ()) + u16 (any ())
