(* The contract is in the interface.  No intermediate leaves OCaml's integers
   of 63 bits: a sum is compared with [time_end] before it is made. *)

type ticks = int

let time_end = 0x3FFF_FFFF_FFFF_FFFF
let microseconds_per_second = 1_000_000
let missed_max = 0x7FFF_FFFF
let after clock duration = if duration > time_end - clock then time_end else clock + duration

(* The seconds and the rest are converted apart, so no product of the rest
   passes 10^15. *)
let ticks ~hz microseconds =
  let per_second = Exact.of_int microseconds_per_second in
  let small part = Option.bind part Exact.to_small_int in
  match
    ( small (Exact.floor_divide microseconds per_second),
      small (Exact.floor_modulo microseconds per_second) )
  with
  | Some seconds, Some rest ->
      if seconds > time_end / hz then time_end
      else
        let rounded_up = ((rest * hz) + microseconds_per_second - 1) / microseconds_per_second in
        after (seconds * hz) rounded_up
  | None, _ | _, None -> Internal_error.unlocated "Logical_time: a duration above 64 bits"

let period ~hz microseconds = max 1 (ticks ~hz microseconds)

let of_word word =
  if Exact.compare word (Exact.of_int time_end) >= 0 then time_end
  else Int64.to_int (Exact.low_bits word)

let late ~clock ~due ~period =
  let passed = (clock - due) / period in
  (passed + 1, after (due + (passed * period)) period)

let pending ~held ~more = if more > missed_max + 1 - held then missed_max + 1 else held + more
let missed ~count = count - 1

type receive_by = Takes | Waits | Times_out

let receive_by ~has_record ~clock ~deadline =
  if has_record then Takes else if clock < deadline then Waits else Times_out
