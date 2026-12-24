(* Tests of Interval: every pair of intervals of a small signed and a
   small unsigned type, against every value in them. *)

let exact = Exact.of_int

let form ~signed : Types.integer_form = { bits = 3; signed }

let numbers ~signed = if signed then (-4, 3) else (0, 7)

let interval (least, greatest) =
  Interval.join (Interval.point (exact least)) (Interval.point (exact greatest))

let from least greatest = List.init (greatest - least + 1) (fun i -> least + i)

let intervals ~signed =
  let least, greatest = numbers ~signed in
  List.concat_map
    (fun low -> List.map (fun high -> (low, high)) (from low greatest))
    (from least greatest)

let every_pair ~signed test =
  let intervals = intervals ~signed in
  List.iter (fun left -> List.iter (fun right -> test left right) intervals) intervals

let values (least, greatest) = from least greatest

let holds range n = Interval.within (Interval.point (exact n)) range

let text (least, greatest) = Printf.sprintf "[%d, %d]" least greatest

let fail name left right what =
  Alcotest.failf "%s of %s and %s: %s" name (text left) (text right) what

(* Whether [n] is a bit pattern of the type, as a number of it. *)
let pattern ~signed n =
  let low = n land 7 in
  if signed && low > 3 then low - 8 else low

let floor_divide a b = if (a < 0) <> (b < 0) && a mod b <> 0 then (a / b) - 1 else a / b

(* [result a b] of every pair, where it has one, is in the interval; and
   where [tight], both ends of the interval are results. *)
let covers name ~tight left right range result =
  let results =
    List.concat_map (fun a -> List.filter_map (result a) (values right)) (values left)
  in
  match range with
  | None -> ()
  | Some range ->
      List.iter
        (fun n -> if not (holds range n) then fail name left right (Printf.sprintf "%d is out" n))
        results;
      if tight then
        let least = List.fold_left min max_int results
        and greatest = List.fold_left max min_int results in
        if not (Interval.within range (interval (least, greatest))) then
          fail name left right "an end is no result"

let arithmetic () =
  let operations : (string * Infix.arithmetic * bool * (int -> int -> int option)) list =
    [
      ("+", Add, true, fun a b -> Some (a + b));
      ("-", Subtract, true, fun a b -> Some (a - b));
      ("*", Multiply, true, fun a b -> Some (a * b));
      ("div", Floor_divide, true, fun a b -> if b = 0 then None else Some (floor_divide a b));
      ( "mod",
        Floor_modulo,
        false,
        fun a b -> if b = 0 then None else Some (a - (b * floor_divide a b)) );
    ]
  in
  List.iter
    (fun (name, operation, tight, result) ->
      List.iter
        (fun signed ->
          every_pair ~signed (fun left right ->
              let range = Interval.arithmetic operation (interval left) (interval right) in
              if tight && fst right > 0 && Option.is_none range then
                fail name left right "no bound";
              covers name ~tight left right range result))
        [ true; false ])
    operations

let bitwise () =
  let shift operate a b = if b < 0 then None else Some (operate a b) in
  let operations ~signed : (string * Core_ir.integer_operation * (int -> int -> int option)) list
      =
    let pattern = pattern ~signed in
    [
      ("quot", Quotient, fun a b -> if b = 0 then None else Some (a / b));
      ("rem", Remainder, fun a b -> if b = 0 then None else Some (a mod b));
      ("andb", And, fun a b -> Some (a land b));
      ("orb", Or, fun a b -> Some (a lor b));
      ("xorb", Xor, fun a b -> Some (a lxor b));
      ("low product", Low_product, fun a b -> Some (a * b));
      ("<<", Shift_left, shift (fun a b -> a * (1 lsl b)));
      (">>", Shift_right_logical, shift (fun a b -> pattern ((a land 7) lsr b)));
      ( "~>>",
        Shift_right_arithmetic,
        shift (fun a b ->
            let read = if a land 7 > 3 then (a land 7) - 8 else a land 7 in
            pattern (read asr b)) );
    ]
  in
  List.iter
    (fun signed ->
      List.iter
        (fun (name, operation, result) ->
          every_pair ~signed (fun left right ->
              let range =
                Interval.bitwise operation (form ~signed) (interval left) (interval right)
              in
              (* Of numbers that are never negative, and an arithmetic
                 shift's that are no pattern of a negative one. *)
              let bounded =
                fst left >= 0
                &&
                match operation with
                | Shift_left | Shift_right_logical -> fst right = snd right && fst right < 3
                | Shift_right_arithmetic ->
                    snd left <= 3 && fst right = snd right && fst right >= 0 && fst right < 3
                | Quotient | Remainder -> snd right > 0 && fst right >= 0
                | And | Or | Xor | Low_product -> fst right >= 0
              in
              if bounded && fst right >= 0 && Option.is_none range then
                fail name left right "no bound";
              covers name ~tight:false left right range result))
        (operations ~signed))
    [ true; false ]

let comparisons : (string * Infix.operation * (int -> int -> bool)) list =
  [
    ("<", Ordering Less_than, ( < ));
    (">", Ordering Greater_than, ( > ));
    ("<=", Ordering Less_or_equal, ( <= ));
    (">=", Ordering Greater_or_equal, ( >= ));
    ("=", Equality Equal_to, ( = ));
    ("<>", Equality Not_equal_to, ( <> ));
  ]

(* A comparison is decided exactly where every pair gives one answer, and
   the refined operands hold every pair that gives the answer. *)
let comparison () =
  List.iter
    (fun (name, operation, compare) ->
      every_pair ~signed:true (fun left right ->
          let pairs =
            List.concat_map (fun a -> List.map (fun b -> (a, b)) (values right)) (values left)
          in
          let answers =
            List.sort_uniq Bool.compare (List.map (fun (a, b) -> compare a b) pairs)
          in
          let expected = match answers with [ answer ] -> Some answer | _ -> None in
          if Interval.decided operation (interval left) (interval right) <> expected then
            fail name left right "decided wrongly";
          List.iter
            (fun answer ->
              let given = List.filter (fun (a, b) -> compare a b = answer) pairs in
              match Interval.refined operation answer (interval left) (interval right) with
              | None -> if given <> [] then fail name left right "refined to nothing"
              | Some (new_left, new_right) ->
                  List.iter
                    (fun (a, b) ->
                      if not (holds new_left a && holds new_right b) then
                        fail name left right (Printf.sprintf "refined without %d, %d" a b))
                    given)
            [ true; false ]))
    comparisons

let types () =
  let check name form ends =
    let range = Interval.of_form form in
    Alcotest.(check bool) name true
      (Interval.within range (interval ends) && Interval.within (interval ends) range)
  in
  check "i3" (form ~signed:true) (-4, 3);
  check "u3" (form ~signed:false) (0, 7)

let () =
  Alcotest.run "interval"
    [
      ( "every small interval",
        [
          Alcotest.test_case "arithmetic" `Quick arithmetic;
          Alcotest.test_case "bitwise operations" `Quick bitwise;
          Alcotest.test_case "comparisons" `Quick comparison;
          Alcotest.test_case "types" `Quick types;
        ] );
    ]
