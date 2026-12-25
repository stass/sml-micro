(* Tests of match compilation (Match_compile): the decisions of small programs,
   one for each kind of pattern, listed exactly as Core_print writes them and
   accepted by Core_check, each worked out by hand; the column heuristic and its
   off switch; the work count of hand-worked matches, ordinary matches far
   below the limit and the refusal over it, guard copies and their own
   matches counted in it; a forbidden sample for each
   rule Core_check gives decisions; and, over the programs of the
   generator (Program_gen), with the heuristic on and off: every program
   compiles to one Core_check accepts, the same each time, with no match
   left, no rule body copied, no column tested twice on a path, no
   payload leaf read that its subtree does not use, and a tree that
   selects for every sampled subject value the rule first-match
   selection on the source patterns selects, with the same leaves bound,
   each guard's result drawn at random per rule; and a match whose guard
   the tree reaches on several paths, a copy of it on each, counted
   exactly for a small one.
   No oracle of rule selection over the core IR exists, so the
   first-match selection and the tree's run are small functions here. *)

let parse_exn text =
  match Parse.program ~path:"test.sml" text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

let checked_exn ?(basis = false) text =
  let closed =
    match
      if basis then Basis_fixture.closed (parse_exn text)
      else Infer.program ~basis:[] (parse_exn text)
    with
    | Ok closed -> closed
    | Error error -> Alcotest.fail (Type_error.describe error)
  in
  match Match_check.closed closed with
  | Ok checked -> checked
  | Error errors ->
      Alcotest.fail
        (String.concat "\n" (List.map Match_check.describe errors))

let refused (failure : Core_check.failure) program =
  Printf.sprintf "Core_check refuses (%s: %s):\n%s"
    (Core_check.invariant_name failure.invariant)
    failure.what (Core_print.program program)

(* The lowered program of a typed one, validated, with its supply. *)
let lowered (closed : Match_check.checked) =
  let written =
    match Write_back.program closed with
    | Ok written -> written
    | Error stopped -> Alcotest.fail (Eval.describe_stop stopped)
  in
  let names, authority = Core_name.program_names () in
  let mono =
    match Mono.program names written [ { qualifiers = []; name = "main" } ] with
    | Error (Entry _ as error) -> Error (Mono.describe_error error)
    | Error (Walk _ as error) ->
        Error ("monomorphization: " ^ Mono.describe_error error)
    | Ok mono -> Ok mono
  in
  match mono with
  | Error message -> Error message
  | Ok mono -> (
      match Lower.program authority
          (Combinator_expansion.of_checked closed)
          mono with
      | Error error -> Error ("lowering: " ^ Lower.describe_error error)
      | Ok program -> (
          match Core_check.check program with
          | Ok checked -> Ok (names, checked)
          | Error failure -> Error (refused failure program)))

(* A lowered program before match compilation, with what the rules of each
   match may take of their bit patterns: one of [takings], the choice of the
   pass at each match apart.  [names] numbers what the rules so made
   define. *)
type source = {
  lowered : Core_ir.program;
  names : Core_name.supply;
  takings : Bit_rule.taken list;
}

(* [compiled_within ~limit choice typed] is the lowered program and the
   program match compilation makes of it under the work [limit], which
   Core_check accepts; [compiled] is it under the compiler's limit. *)
let compiled_within ~limit ?(bit_tests = Match_compile.Shared) choice closed =
  match lowered closed with
  | Error message -> Error message
  | Ok (names, checked) -> (
      match Match_compile.program names choice bit_tests ~limit checked with
      | Error error -> Error (Match_compile.describe_error error)
      | Ok program -> (
          match Core_check.check program with
          | Ok _ ->
              let takings : Bit_rule.taken list =
                match bit_tests with
                | Shared -> [ Late_fields; Every_field ]
                | Each_rule -> [ Every_field ]
              in
              Ok ({ lowered = Core_check.program checked; names; takings }, program)
          | Error failure -> Error (refused failure program)))

let compiled ?bit_tests choice closed =
  compiled_within ~limit:Match_compile.max_work ?bit_tests choice closed

let compiled_exn ?(choice = Match_compile.Heuristic) ?bit_tests ?basis text =
  match compiled ?bit_tests choice (checked_exn ?basis text) with
  | Ok pair -> pair
  | Error message -> Alcotest.fail message

(* [with_main call text] is [text] with the app's entry after it. *)
let with_main call text = text ^ "fun main () = " ^ call ^ "\n"

let check_listing ?choice ~call text expected =
  let _, program = compiled_exn ?choice (with_main call text) in
  Alcotest.(check string)
    "listing"
    (String.concat "\n" expected ^ "\n")
    (Core_print.program program)

(* Listings *)

let scalar () =
  check_listing ~call:"f 0"
    "fun f (n : int) = case n of 0 => 10 | 1 => 20 | _ => 30\n"
    [
      "fun main.0 () : (int) =";
      "  let t.2 : int = call f.1 (0:int)";
      "  in (t.2)";
      "fun f.1 (n.3 : int) : (int) =";
      "  let t.4 : int = decide";
      "    switch n.3";
      "      | 0:int => jump 0 ()";
      "      | 1:int => jump 1 ()";
      "      | _ => jump 2 ()";
      "    join 0 () =";
      "      in (10:int)";
      "    join 1 () =";
      "      in (20:int)";
      "    join 2 () =";
      "      in (30:int)";
      "  in (t.4)";
    ]

let enumeration () =
  check_listing ~call:"f Red"
    "datatype color = Red | Green | Blue\n\
     fun f c = case c of Blue => 3 | Red => 1 | Green => 2\n"
    [
      "datatype color.0 =";
      "  | Red";
      "  | Green";
      "  | Blue";
      "fun main.0 () : (int) =";
      "  let t.2 : int = call f.1 (Red)";
      "  in (t.2)";
      "fun f.1 (c.3 : color.0) : (int) =";
      "  let t.4 : int = decide";
      "    switch c.3";
      "      | Red => jump 1 ()";
      "      | Green => jump 2 ()";
      "      | Blue => jump 0 ()";
      "    join 0 () =";
      "      in (3:int)";
      "    join 1 () =";
      "      in (1:int)";
      "    join 2 () =";
      "      in (2:int)";
      "  in (t.4)";
    ]

let tuple () =
  check_listing ~call:"f (true, true)"
    "fun f (a : bool, b : bool) =\n\
    \  case (a, b) of (true, true) => 1 | (false, _) => 2 | (_, false) => 3\n"
    [
      "fun main.0 () : (int) =";
      "  let t.2 : int = call f.1 (true, true)";
      "  in (t.2)";
      "fun f.1 (a.3 : bool, b.4 : bool) : (int) =";
      "  let t.5 : int = decide";
      "    switch a.3";
      "      | false => jump 1 ()";
      "      | true =>";
      "        switch b.4";
      "          | false => jump 2 ()";
      "          | true => jump 0 ()";
      "    join 0 () =";
      "      in (1:int)";
      "    join 1 () =";
      "      in (2:int)";
      "    join 2 () =";
      "      in (3:int)";
      "  in (t.5)";
    ]

let nested () =
  check_listing ~call:"f Empty"
    "datatype shape = Circle of int | Square of int * int | Empty\n\
     fun f s = case s of Circle 0 => 0 | Square (w, 1) => w \
     | Square (_, h) => h | Circle r => r | Empty => 5\n"
    [
      "datatype shape.0 =";
      "  | Circle of int";
      "  | Square of int, int";
      "  | Empty";
      "fun main.0 () : (int) =";
      "  let t.2 : int = call f.1 (Empty)";
      "  in (t.2)";
      "fun f.1 (s.3 : shape.0) : (int) =";
      "  let t.7 : int = decide";
      "    switch s.3";
      "      | Circle (field.8) =>";
      "        switch field.8";
      "          | 0:int => jump 0 ()";
      "          | _ => jump 3 (field.8)";
      "      | Square (field.9, field.10) =>";
      "        switch field.10";
      "          | 1:int => jump 1 (field.9)";
      "          | _ => jump 2 (field.10)";
      "      | Empty => jump 4 ()";
      "    join 0 () =";
      "      in (0:int)";
      "    join 1 (w.4 : int) =";
      "      in (w.4)";
      "    join 2 (h.5 : int) =";
      "      in (h.5)";
      "    join 3 (r.6 : int) =";
      "      in (r.6)";
      "    join 4 () =";
      "      in (5:int)";
      "  in (t.7)";
    ]

let literal () =
  check_listing ~call:"f #\"a\""
    "fun f (c : char) = case c of #\"b\" => 2 | #\"a\" => 1 | _ => 3\n"
    [
      "fun main.0 () : (int) =";
      "  let t.2 : int = call f.1 (#\"a\")";
      "  in (t.2)";
      "fun f.1 (c.3 : char) : (int) =";
      "  let t.4 : int = decide";
      "    switch c.3";
      "      | #\"a\" => jump 1 ()";
      "      | #\"b\" => jump 0 ()";
      "      | _ => jump 2 ()";
      "    join 0 () =";
      "      in (2:int)";
      "    join 1 () =";
      "      in (1:int)";
      "    join 2 () =";
      "      in (3:int)";
      "  in (t.4)";
    ]

(* The first rule tests both columns; the second column is tested by all
   three rules, so the heuristic switches on it first. *)
let heuristic_text =
  "fun f (a : bool, b : bool) =\n\
  \  case (a, b) of (true, true) => 1 | (_, true) => 2 | (_, false) => 3\n"

let heuristic () =
  check_listing ~call:"f (true, true)" heuristic_text
    [
      "fun main.0 () : (int) =";
      "  let t.2 : int = call f.1 (true, true)";
      "  in (t.2)";
      "fun f.1 (a.3 : bool, b.4 : bool) : (int) =";
      "  let t.5 : int = decide";
      "    switch b.4";
      "      | false => jump 2 ()";
      "      | true =>";
      "        switch a.3";
      "          | true => jump 0 ()";
      "          | _ => jump 1 ()";
      "    join 0 () =";
      "      in (1:int)";
      "    join 1 () =";
      "      in (2:int)";
      "    join 2 () =";
      "      in (3:int)";
      "  in (t.5)";
    ]

let leftmost () =
  check_listing ~choice:Match_compile.Leftmost ~call:"f (true, true)" heuristic_text
    [
      "fun main.0 () : (int) =";
      "  let t.2 : int = call f.1 (true, true)";
      "  in (t.2)";
      "fun f.1 (a.3 : bool, b.4 : bool) : (int) =";
      "  let t.5 : int = decide";
      "    switch a.3";
      "      | true =>";
      "        switch b.4";
      "          | false => jump 2 ()";
      "          | true => jump 0 ()";
      "      | _ =>";
      "        switch b.4";
      "          | false => jump 2 ()";
      "          | true => jump 1 ()";
      "    join 0 () =";
      "      in (1:int)";
      "    join 1 () =";
      "      in (2:int)";
      "    join 2 () =";
      "      in (3:int)";
      "  in (t.5)";
    ]

(* [every_value ~guarded]: a match naming every value of [ty], one rule
   per value; with [guarded], a guarded wildcard follows the first rule.
   No value reaches the default, so the last value's subtree becomes it:
   the last value's rule, or behind the guarded wildcard. *)
let every_value ?(guarded = false) ~ty ~literal ~call () =
  let rules = List.init 256 (fun i -> Printf.sprintf "%s => %d" (literal i) i) in
  let rules =
    if guarded then List.hd rules :: "_ if false => 42" :: List.tl rules
    else rules
  in
  let text =
    Printf.sprintf "fun f (x : %s) = case x of %s\n" ty (String.concat " | " rules)
  in
  let _, program = compiled_exn (with_main call text) in
  let decisions =
    List.concat_map
      (fun (func : Core_ir.func) ->
        List.filter_map
          (fun (binding : Core_ir.binding) ->
            match binding.computation with
            | Decide { tree; _ } -> Some tree
            | Fn _ | Call_value _ | Call_with_environment _ ->
                invalid_arg "Test_Match_Compile: a function value is not compiled yet"
            | Match _ | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
            | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Region_block _ | Scoped_call _ ->
                None)
          func.body.bindings)
      program.functions
  in
  match (guarded, decisions) with
  | false, [ Switch { cases; default = Some (Jump { join = 255; _ }); _ } ]
  | ( true,
      [
        Switch
          {
            cases;
            default =
              Some
                (Guard
                   {
                     pass = Jump { join = 1; _ };
                     fail = Jump { join = 256; _ };
                     _;
                   });
            _;
          };
      ] ) ->
      Alcotest.(check int) "cases" 255 (List.length cases)
  | _, ([] | (Jump _ | Switch _ | Guard _ | Test _ | Step _) :: _) ->
      Alcotest.fail "the default is not the last value's subtree"

let every_u8 ?guarded () =
  every_value ?guarded ~ty:"u8" ~literal:(Printf.sprintf "%d") ~call:"f 0" ()

let every_char ?guarded () =
  every_value ?guarded ~ty:"char"
    ~literal:(fun i -> Printf.sprintf "#\"\\%03d\"" i)
    ~call:"f #\"a\"" ()

(* The work limit.  Rule [i] of [pairs n] tests its own pair of the
   subject's [2 n] booleans, so every rule's subtree is copied under both
   branches of the rule before it, and the tree doubles with each rule. *)
let pairs n =
  let column i = Printf.sprintf "x%d" i in
  let rule i =
    List.init (2 * n) (fun c -> if c / 2 = i then "true" else "_")
    |> String.concat ", "
    |> Printf.sprintf "(%s) => %d" |> fun f -> f i
  in
  (* The columns are computed in the body, since 2n parameters would pass
     the 12 argument words of a call. *)
  Printf.sprintf "fun f (b : bool) = let %s in case (%s) of %s | _ => %d end\n"
    (String.concat " "
       (List.init (2 * n) (fun c -> "val " ^ column c ^ " = b = true")))
    (String.concat ", " (List.init (2 * n) column))
    (String.concat " | " (List.init n rule))
    n

let refused_by_limit message =
  let prefix = Printf.sprintf "the match takes more than %d cells" Match_compile.max_work in
  Alcotest.(check bool) message true (String.starts_with ~prefix message)

let work_limit choice () =
  let call _ = "f true" in
  ignore (compiled_exn ~choice (with_main (call 6) (pairs 6)));
  match compiled choice (checked_exn (with_main (call 12) (pairs 12))) with
  | Error message -> refused_by_limit message
  | Ok _ -> Alcotest.fail "a tree over the work limit was compiled"

(* Matches an ordinary program writes, far below the limit in Match_compile's
   work count: a list of seven elements, a list of at least seven, and two
   rules over 36 booleans. *)
let numbered prefix n =
  List.init n (fun i -> Printf.sprintf "%s%d" prefix (i + 1))

let list_pattern k =
  Printf.sprintf
    "fun f (l : int list) = case l of [%s] => x1 | _ => 0\n\
     fun main () = f [%s]\n"
    (String.concat ", " (numbered "x" k))
    (String.concat ", " (List.init k string_of_int))

let cons_prefix k =
  Printf.sprintf
    "fun f (l : int list) = case l of %s :: rest => b1 | _ => 0\n\
     fun main () = f [%s]\n"
    (String.concat " :: " (numbered "b" k))
    (String.concat ", " (List.init k string_of_int))

(* The booleans are computed in the body, since [n] parameters would pass
   the 12 argument words of a call. *)
let booleans n =
  let xs = numbered "x" n in
  let trues = String.concat ", " (List.map (fun _ -> "true") xs) in
  Printf.sprintf
    "fun f (b : bool) = let %s in case (%s) of (%s) => 1 | _ => 0 end\n\
     fun main () = f true\n"
    (String.concat " " (List.map (fun x -> "val " ^ x ^ " = b = true") xs))
    (String.concat ", " xs) trues

let ordinary choice () =
  List.iter
    (fun text -> ignore (compiled_exn ~choice text))
    [ list_pattern 7; cons_prefix 7; booleans 36 ]

(* The least limit every match of [closed], which the compiler's limit
   admits, compiles under. *)
let least_limit ?bit_tests choice closed =
  let within limit = Result.is_ok (compiled_within ~limit ?bit_tests choice closed) in
  let rec least refused compiles =
    if compiles - refused = 1 then compiles
    else
      let middle = (refused + compiles) / 2 in
      if within middle then least refused middle else least middle compiles
  in
  least 0 Match_compile.max_work

(* [check_work ~text work] checks that the one match of [text] takes
   [work] by the compiler's count with the heuristic on and off. *)
let check_work ?basis ?bit_tests ~text work =
  List.iter
    (fun choice ->
      Alcotest.(check int) "the work" work
        (least_limit ?bit_tests choice (checked_exn ?basis text)))
    [ Match_compile.Heuristic; Match_compile.Leftmost ]

(* A rule whose guard matches bits.  Where each rule makes its bit tests,
   the guard's copy holds the code of that match's checks, so its load and
   its comparison with 5 count: a copy that held the pattern itself would
   count 58.  Where the tree makes them, the copy holds the pattern, 22
   bindings, operands and pattern nodes with the rest of the guard, and
   the tree of its match counts its own work after it: rows of 9, three
   cells with four fields and two tests, and of 3; the length's comparison
   3, and for its two outcomes 3 each and the first row's 4 where it
   passed, one test left; the load and the cut 1 each; and the first row
   looked at in the case and the default, 2, and written in the case, 3.
   With the outer match's three cells, 57. *)
let guarded_bits =
  with_main "case frame of <<b:bits>> => f (1, b)"
    "val frame = Bytes.buildHeap <<1:u8>>\n\
     fun f (a : int, b : bits) =\n\
    \  case a of\n\
    \    0 => 0\n\
    \  | _ if (case b of <<_:u8, 5:u8, _:u8, _:bits>> => true | _ => false) => 1\n\
    \  | _ => 2\n"

(* The count worked out by hand.  [case n of 0 | 1 | _]: three rows of one
   cell, then a row of none for each case and the default, and jumps of
   no arguments: 3.  [case l of x :: _ => x | [] => 0]: two rows of one
   cell, the row of [x :: _] with the two fields of [::], and a jump of
   one argument: 5.  Two rules over [n] booleans, all [true] and all
   [_]: [2 n] cells at first, then at each of the [n] switches, with [k]
   columns left after it, the case [true] holds two rows of [k] cells and
   the default one, whose jump takes no argument: [2 n + 3 n (n - 1) / 2],
   1,962 for 36.  [b1 :: ... :: b7 :: rest | _]: two rows of one cell;
   then at the switch on the [k]th tail ([k] from 1 to 7, the matrix [k]
   columns wide), the case [::] two rows of [k + 1] cells and the case
   [[]] one of [k - 1]; and the jump of eight arguments: 2 + 91 + 8 =
   101.  [[x1, ..., x7] | _] goes on to switch on the eighth tail, whose
   case [[]] holds two rows of seven cells and default one, and jumps
   with seven: 2 + 91 + 21 + 7 = 121. *)
let work_count () =
  check_work 3
    ~text:
      (with_main "f 0"
         "fun f (n : int) = case n of 0 => 10 | 1 => 20 | _ => 30\n");
  check_work 5
    ~text:
      (with_main "f [1]"
         "fun f (l : int list) = case l of x :: _ => x | [] => 0\n");
  check_work 1_962 ~text:(booleans 36);
  check_work 121 ~text:(list_pattern 7);
  check_work 101 ~text:(cons_prefix 7);
  check_work 68 ~basis:true ~bit_tests:Each_rule ~text:guarded_bits;
  check_work 57 ~basis:true ~bit_tests:Shared ~text:guarded_bits

(* Guard copies count toward the limit.  [guarded_pairs ~depth ~size]:
   [pairs 8]'s rules, then a guarded wildcard row the tree reaches on
   each of the 256 paths that fail every pair, then a wildcard.  The
   guard is a chain of [size] comparisons, wrapped [depth] times in a
   match of the same shape whose own guard is the one inside, so the
   copies multiply by 256 with each level of depth. *)
let guarded_pairs ~depth ~size =
  let column c = Printf.sprintf "x%d" c in
  let subject = String.concat ", " (List.init 16 column) in
  let rules guard yes no =
    let pair i =
      List.init 16 (fun c -> if c / 2 = i then "true" else "_")
      |> String.concat ", "
      |> fun cells -> Printf.sprintf "(%s) => %s" cells no
    in
    String.concat " | "
      (List.init 8 pair
      @ [ Printf.sprintf "_ if (%s) => %s" guard yes; "_ => " ^ no ])
  in
  let chain =
    String.concat " andalso "
      (List.init size (fun i -> Printf.sprintf "z <> %d" (i + 1)))
  in
  let rec wrap depth guard =
    if depth = 0 then guard
    else
      wrap (depth - 1)
        (Printf.sprintf "case (%s) of %s" subject (rules guard "true" "false"))
  in
  Printf.sprintf
    "fun f (b : bool, z : int) = let %s in case (%s) of %s end\n\
     fun main () = f (false, 0)\n"
    (String.concat " "
       (List.init 16 (fun c -> "val " ^ column c ^ " = b = true")))
    subject
    (rules (wrap depth chain) "1" "0")

(* A match whose guard copies, its own and its nested matches', pass the
   limit is refused, and in bounded time: at depth 4 the copies, were
   they not counted, would number 256 to the fifth.  The same shape with
   a small guard and no nesting compiles. *)
let guard_work choice () =
  ignore
    (compiled_exn ~choice (guarded_pairs ~depth:0 ~size:1));
  List.iter
    (fun depth ->
      let started = Sys.time () in
      (match compiled choice (checked_exn (guarded_pairs ~depth ~size:20)) with
      | Error message ->
          let prefix =
            Printf.sprintf "the match takes more than %d cells"
              Match_compile.max_work
          in
          Alcotest.(check bool) message true (String.starts_with ~prefix message)
      | Ok _ -> Alcotest.fail "guard copies over the work limit were compiled");
      let seconds = Sys.time () -. started in
      Alcotest.(check bool)
        (Printf.sprintf "refused at depth %d in %.1f s" depth seconds)
        true (seconds < 10.))
    [ 2; 4 ]

(* Values, first-match selection and the tree's run *)

let rec equal_constant (a : Core_ir.constant) (b : Core_ir.constant) =
  match (a, b) with
  | Integer a, Integer b -> Exact.equal a.value b.value
  | Bool a, Bool b -> Bool.equal a b
  | Char a, Char b -> Source_text.compare_character a b = 0
  | Float a, Float b -> Int64.equal (Float_pattern.bits a) (Float_pattern.bits b)
  | Constructed a, Constructed b ->
      Int.equal a.constructor.index b.constructor.index
      && List.equal equal_constant a.payload b.payload
  | Object a, Object b -> Int.equal a.object_id b.object_id
  | (Integer _ | Float _ | Bool _ | Char _ | Constructed _ | Object _), _ -> false

(* [built objects value] is [value], a sampled owner among them, or, for a constant object of
   [objects] that holds a construction, that construction: the form a
   sampled value takes, so a pattern or a case tests either form alike. *)
let built (objects : Core_ir.constant_object list) (value : Core_ir.constant) =
  match value with
  | Object { object_id; _ } -> (
      match
        List.find
          (fun (o : Core_ir.constant_object) -> Int.equal o.object_id object_id)
          objects
      with
      | { contents = Construction { constructor; payload }; _ } ->
          Core_ir.Constructed { constructor; payload }
      (* The samples reach only a nullary constructor's singleton, whose
         construction has no payload. *)
      | { contents = Singleton constructor; _ } ->
          Core_ir.Constructed { constructor; payload = [] }
      | { contents = Elements _ | Closure _ | Byte_string _; _ } -> value
      | exception Not_found -> value)
  | Integer _ | Float _ | Bool _ | Char _ | Constructed _ -> value

(* The owners that views are sampled over, each a constant of a number no
   object of a program has: bytes that the literals and pins of the tests'
   matches often name, and some whose sign or whose place in a field
   shows. *)
let owners =
  let random = Random.State.make [| 46 |] in
  let bytes = [| 0; 1; 2; 0; 1; 2; 0x10; 0x80; 0xFF |] in
  Array.init 64 (fun _ ->
      String.init 256 (fun _ -> Char.chr bytes.(Random.State.int random (Array.length bytes))))

let owner index : Core_ir.constant = Object { object_id = -1 - index; object_type = Owner }

(* The bits [at] to [at + width - 1] of the owner [value], as a number. *)
let owner_bits (value : Core_ir.constant) ~at ~width =
  match value with
  | Object { object_id; object_type = _ } when object_id < 0 ->
      let bytes = Bit_string.of_bytes owners.(-1 - object_id) in
      List.fold_left
        (fun bits i -> Exact.add (Exact.shift_left bits 1) (Exact.of_int (Bit_string.bit bytes (at + i))))
        Exact.zero (List.init width Fun.id)
  | Object _ | Integer _ | Float _ | Bool _ | Char _ | Constructed _ ->
      Alcotest.fail "a load of other than a sampled owner"

let integer_exn (value : Core_ir.constant) =
  match value with
  | Integer { value; _ } -> value
  | Float _ | Bool _ | Char _ | Constructed _ | Object _ ->
      Alcotest.fail "a value that is no integer"

let int_exn value = Int64.to_int (Exact.low_bits (integer_exn value))

let lookup env var =
  match List.find_opt (fun (v, _) -> Core_name.same_var v var) env with
  | Some (_, value) -> value
  | None -> Alcotest.fail ("unbound " ^ Core_name.var_text var)

let value env (operand : Core_ir.operand) =
  match operand with Var var -> lookup env var | Constant c -> c

(* [bits_match env bound bits]: [bound] with what the fields of [bits] at
   constant positions, and a last one that takes the rest, bind, if the
   view they are over reaches them and each holds its literal or pin.
   Read one bit at a time, from the pattern alone: a judge apart from the
   pass's windows, runs and relation between rows. *)
let bits_match env bound (bits : Core_ir.bit_pattern) =
  let value operand = value (bound @ env) operand in
  let owner = value bits.owner in
  let offset = int_exn (value bits.offset) and length = int_exn (value bits.length) in
  let int n : Core_ir.constant = Integer { integer = I32; value = Exact.of_int n } in
  let view bound (named : Core_ir.bit_field) ~start ~width =
    match named with
    | View { offset = at; length } ->
        let bind var value bound =
          Option.fold ~none:bound ~some:(fun var -> (var, int value) :: bound) var
        in
        bind length width (bind at (offset + start) bound)
    | No_leaf | Value _ | Pinned _ -> bound
  in
  let field_value ~signed ~width ~(endian : Ast.endian) at =
    let bits = owner_bits owner ~at:(offset + at) ~width in
    let bits =
      match endian with
      | Little_endian when width >= 16 ->
          List.fold_left
            (fun value i ->
              Exact.add value
                (Exact.shift_left (owner_bits owner ~at:(offset + at + (8 * i)) ~width:8) (8 * i)))
            Exact.zero
            (List.init (width / 8) Fun.id)
      | Little_endian | Big_endian -> bits
    in
    if signed && Exact.compare bits (Exact.shift_left (Exact.of_int 1) (width - 1)) >= 0 then
      Exact.subtract bits (Exact.shift_left (Exact.of_int 1) width)
    else bits
  in
  let rec fields bound start j written named =
    match (written, named) with
    | [], _ -> if start = length then Some bound else None
    | ({ term; format; _ } : Bit_pattern.field) :: written, named_here :: named -> (
        match (Bit_layout_check.static_width bits.layout.schedule j, format) with
        | None, Bit_run { size = None; _ } ->
            if start <= length then Some (view bound named_here ~start ~width:(length - start))
            else None
        | None, (Bit_run { size = Some _; _ } | Bit_integer _) ->
            if start <= length then Some bound else None
        | Some width, _ when start + width > length -> None
        | Some width, Bit_run _ ->
            fields (view bound named_here ~start ~width) (start + width) (j + 1) written named
        | Some width, Bit_integer { signed; width = _; endian } -> (
            let held = field_value ~signed ~width ~endian start in
            let next bound = fields bound (start + width) (j + 1) written named in
            let required =
              match (term, named_here) with
              | Bit_literal { negative; magnitude }, _ ->
                  let value = Exact.of_unsigned_int64 magnitude in
                  Some (if negative then Exact.negate value else value)
              | Bit_pin _, Pinned pin -> Some (integer_exn (value pin))
              | (Bit_bind _ | Bit_skip | Bit_pin _), (No_leaf | Value _ | View _ | Pinned _) ->
                  None
            in
            match (required, named_here) with
            | Some required, _ -> if Exact.equal required held then next bound else None
            | None, Value var ->
                let integer = Bit_layout_check.field_integer ~signed ~width in
                next ((var, Core_ir.Integer { integer; value = held }) :: bound)
            | None, (No_leaf | View _ | Pinned _) -> next bound))
    | _ :: _, [] -> Alcotest.fail "a pattern that names fewer fields than it has"
  in
  fields bound 0 0 bits.layout.fields bits.fields

(* [matches objects env bound pattern value] is [bound] with what
   [pattern] binds, if [value] matches it; [env] gives the variables from
   outside the match. *)
let rec matches objects env bound (pattern : Core_ir.pattern)
    (value : Core_ir.constant) =
  match (pattern, built objects value) with
  | Pat_wildcard, _ -> Some bound
  | Pat_bind { var; pattern }, _ ->
      matches objects env ((var, value) :: bound) pattern value
  | Pat_constant constant, _ ->
      if equal_constant constant value then Some bound else None
  | Pat_constructor { constructor; payload }, Constructed built
    when Int.equal constructor.index built.constructor.index ->
      matches_all objects env bound payload built.payload
  | Pat_constructor _, (Integer _ | Float _ | Bool _ | Char _ | Constructed _ | Object _) -> None
  | Pat_length { bound = length_bound; subject = _ }, Integer { value; _ } ->
      let holds =
        match length_bound with
        | Exactly length -> Exact.equal value (Exact.of_int length)
        | At_least length -> Exact.compare value (Exact.of_int length) >= 0
      in
      if holds then Some bound else None
  | Pat_length _, (Float _ | Bool _ | Char _ | Constructed _ | Object _) -> None
  | Pat_bits bits, _ -> bits_match env bound bits

and matches_all objects env bound patterns values =
  List.fold_left2
    (fun bound pattern value ->
      Option.bind bound (fun bound -> matches objects env bound pattern value))
    (Some bound) patterns values

(* [first_match objects ~passes rules values] is the index of the first rule
   [values] match whose guard, if it has one, [passes] (of the rule's
   index), and the values of its variables in the order they are
   written. *)
let first_match objects ~passes env (rules : Core_ir.rule list) values =
  List.find_mapi
    (fun index (rule : Core_ir.rule) ->
      match matches_all objects env [] rule.patterns values with
      | Some bound when Option.is_none rule.guard || passes index ->
          Some (index, List.rev_map snd bound)
      | Some _ | None -> None)
    rules

(* The rule a guard belongs to: the one its [pass] jumps to. *)
let rec guarded_rule (pass : Core_ir.tree) =
  match pass with
  | Jump { join; _ } -> join
  | Step { next; _ } -> guarded_rule next
  | Switch _ | Guard _ | Test _ -> Alcotest.fail "a guard that passes selects no rule"

(* The subjects of a match that are the length leaves of views: those
   some rule's pattern holds a length pattern for. *)
let length_leaves subjects (rules : Core_ir.rule list) =
  let rec is_length (pattern : Core_ir.pattern) =
    match pattern with
    | Pat_length _ | Pat_bits _ -> true
    | Pat_bind { pattern; _ } -> is_length pattern
    | Pat_wildcard | Pat_constant _ | Pat_constructor _ -> false
  in
  List.filteri
    (fun index _ ->
      List.exists
        (fun (rule : Core_ir.rule) -> is_length (List.nth rule.patterns index))
        rules)
    subjects
  |> List.filter_map (function Core_ir.Var var -> Some var | Constant _ -> None)

let integer_operated (operation : Core_ir.integer_operation) at left right =
  match operation with
  | And -> Integer_arithmetic.bitwise at And left right
  | Or -> Integer_arithmetic.bitwise at Or left right
  | Shift_left -> Integer_arithmetic.shift at Left left right
  | Shift_right_logical -> Integer_arithmetic.shift at Right_logical left right
  | Shift_right_arithmetic -> Integer_arithmetic.shift at Right_arithmetic left right
  | Quotient | Remainder | Xor | Low_product ->
      Alcotest.fail "an operation no bit code makes"

let integer_type (leaf : Core_type.leaf) =
  match leaf with
  | Integer integer -> integer
  | Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _ | Owner | Writer
  | Function _ ->
      Alcotest.fail "bit code on other than an integer"

let compared (operation : Infix.operation) at left right : Core_ir.constant =
  let order = Exact.compare left right in
  match operation with
  | Equality Equal_to -> Bool (order = 0)
  | Equality Not_equal_to -> Bool (order <> 0)
  | Ordering Less_than -> Bool (order < 0)
  | Ordering Greater_than -> Bool (order > 0)
  | Ordering Less_or_equal -> Bool (order <= 0)
  | Ordering Greater_or_equal -> Bool (order >= 0)
  | Arithmetic operation -> (
      match Integer_arithmetic.arithmetic at operation left right with
      | Ok value -> Integer { integer = at; value }
      | Error _ -> Alcotest.fail "the tree's arithmetic faults")

(* [results objects ~passes env block]: what [block], a step or a test of
   the tree or a block of one, results in. *)
let rec results objects ~passes env (block : Core_ir.block) =
  let run env ({ defined; computation; span = _ } : Core_ir.binding) =
    let integer operand = integer_exn (value env operand) in
    let given : Core_ir.constant list =
      match computation with
      | Operation { operation; left; right; at } ->
          [ compared operation (integer_type at) (integer left) (integer right) ]
      | Integer_operation { operation; at; left; right } ->
          let value = integer_operated operation at (integer left) (integer right) in
          [ Integer { integer = at; value } ]
      | Convert { into; misfit; operand; from = _ } ->
          if misfit <> Keep_low_bits then Alcotest.fail "a conversion that can fail";
          let integer_into = integer_type into in
          let value = Integer_arithmetic.truncate integer_into (integer operand) in
          [ Integer { integer = integer_into; value } ]
      | Load_window { owner; offset; counted = In_bits; width; displacement } ->
          let at = int_exn (value env offset) + displacement in
          [
            Integer
              {
                integer = Core_ir.window_integer width;
                value = owner_bits (value env owner) ~at ~width;
              };
          ]
      | Reverse_bytes { at; count; operand } ->
          let byte i =
            Integer_arithmetic.bitwise at And
              (Integer_arithmetic.shift at Right_logical (integer operand) (Exact.of_int (8 * i)))
              (Exact.of_int 255)
          in
          let value =
            List.fold_left
              (fun reversed i -> Exact.add (Exact.shift_left reversed 8) (byte i))
              Exact.zero (List.init count Fun.id)
          in
          [ Integer { integer = at; value } ]
      | Decide { joins; tree } ->
          let join, arguments = run_tree objects ~passes env tree in
          let { Core_ir.join_parameters; join_body } = List.nth joins join in
          results objects ~passes (List.combine join_parameters arguments @ env) join_body
      | Fault _ | Call _ | Construct _ | New_ref _ | Read_ref _
      | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _
      | Write_element _ | Length _ | Match _ | Fn _ | Call_value _ | Call_with_environment _
      | Region_block _ | Scoped_call _ | Check_field _ | Build _ | Build_step _ | Message_step _
      | Load_window { counted = In_bytes; _ } ->
          Alcotest.fail "a step or a test of the tree does more than read bits"
    in
    List.combine defined given @ env
  in
  List.map (value (List.fold_left run env block.bindings)) block.result

(* [run_tree objects ~passes env tree] is the join point the tree jumps to
   and the values it passes: a test or a step of the tree's own by what it
   computes, a copy of the guard of rule [i] giving [passes i]. *)
and run_tree objects ~passes env (tree : Core_ir.tree) =
  let run = run_tree objects ~passes in
  match tree with
  | Test { test; pass; fail } -> (
      match results objects ~passes env test with
      | [ Bool holds ] -> run env (if holds then pass else fail)
      | []
      | (Integer _ | Float _ | Bool _ | Char _ | Constructed _ | Object _) :: _ ->
          Alcotest.fail "a test of other than one bool")
  | Step { step; gives; next } ->
      run (List.combine gives (results objects ~passes env step) @ env) next
  | Guard { guard = { test = _; gives }; pass; fail } ->
      (* What the guard gives is not computed here; [Bool false] stands for
         it, and [differs] does not compare it. *)
      let given = List.map (fun var -> (var, Core_ir.Bool false)) gives in
      if passes (guarded_rule pass) then run (given @ env) pass else run env fail
  | Jump { join; arguments } -> (join, List.map (value env) arguments)
  | Switch { subject; cases; default } -> (
      let subject = value env subject in
      match (List.find_map (selects objects env subject) cases, default) with
      | Some (env, tree), _ -> run env tree
      | None, Some tree -> run env tree
      | None, None -> Alcotest.fail "no case of a total switch selected")

and selects objects env subject (case : Core_ir.case) =
  match (case, built objects subject) with
  | Value_case { value; tree }, _ when equal_constant value subject ->
      Some (env, tree)
  | Constructor_case { constructor; fields; tree }, Constructed built
    when Int.equal constructor.index built.constructor.index ->
      let read env field value =
        match field with Some var -> (var, value) :: env | None -> env
      in
      Some (List.fold_left2 read env fields built.payload, tree)
  | ( (Value_case _ | Constructor_case _),
      (Integer _ | Float _ | Bool _ | Char _ | Constructed _ | Object _) ) ->
      None

(* Sample subject values: for each leaf type, 0 and the scalars the match
   names with their successors, both booleans, positive zero for a float,
   which no pattern tests (a float is no equality type), and the
   constructors of a datatype over sampled payloads two levels deep. *)
let rec scalars acc (pattern : Core_ir.pattern) =
  match pattern with
  | Pat_wildcard -> acc
  | Pat_bind { pattern; _ } -> scalars acc pattern
  | Pat_constructor { payload; _ } -> List.fold_left scalars acc payload
  | Pat_constant constant -> constant_scalars acc constant
  | Pat_length { bound; subject } -> length_scalars bound subject @ acc
  | Pat_bits { layout; subject; _ } ->
      let bound : Core_ir.length_bound =
        match Bit_test.lengths (Bit_test.read layout) with
        | Exactly length -> Exactly length
        | At_least length -> At_least length
      in
      length_scalars bound subject @ acc

(* The length a pattern names and the next, for a view in a payload. *)
and length_scalars (Exactly length | At_least length) subject =
  let unit = match (subject : Core_ir.view_type) with Bytes_view -> 8 | Bits_view -> 1 in
  let int n : Core_ir.constant = Integer { integer = I32; value = Exact.of_int n } in
  [ int length; int (length + unit) ]

and constant_scalars acc (constant : Core_ir.constant) =
  match constant with
  | Constructed { payload; _ } -> List.fold_left constant_scalars acc payload
  | Integer { integer; value } ->
      let next = Exact.add value (Exact.of_int 1) in
      let more : Core_ir.constant list =
        if Integer_arithmetic.fits integer next then
          [ constant; Integer { integer; value = next } ]
        else [ constant ]
      in
      more @ acc
  | Float _ | Bool _ | Char _ -> constant :: acc
  | Object _ -> acc

let take n list = List.filteri (fun i _ -> i < n) list

let rec samples (program : Core_ir.program) named depth (leaf : Core_type.leaf)
    : Core_ir.constant list =
  match leaf with
  | Bool -> [ Bool false; Bool true ]
  | Integer integer ->
      Integer { integer; value = Exact.of_int 0 }
      :: List.filter
           (fun (named : Core_ir.constant) ->
             match named with
             | Integer i -> i.integer = integer
             | Float _ | Bool _ | Char _ | Constructed _ | Object _ -> false)
           named
  | Char ->
      Char (Source_text.character '\000')
      :: List.filter
           (fun (named : Core_ir.constant) ->
             match named with
             | Char _ -> true
             | Integer _ | Float _ | Bool _ | Constructed _ | Object _ -> false)
           named
  | Float format -> [ Float (Float_pattern.of_bits format 0L) ]
  | Owner -> List.init (Array.length owners) owner
  | Ref _ | Array _ | Vector _ | Writer -> []
  | Function _ ->
      invalid_arg "Test_Match_Compile: a function type is not compiled yet"
  | Datatype datatype ->
      let declaration =
        List.find
          (fun (d : Core_ir.datatype_declaration) ->
            Core_type.same_datatype d.declared datatype)
          program.datatypes
      in
      List.concat
        (List.mapi
           (fun index (c : Core_ir.constructor_declaration) ->
             if depth = 0 && c.payload_types <> [] then []
             else
               payloads program named (depth - 1) c.payload_types
               |> take 6
               |> List.map (fun payload : Core_ir.constant ->
                      Constructed
                        { constructor = { datatype; index }; payload }))
           declaration.constructors)

and payloads program named depth leaves =
  List.fold_right
    (fun leaf rest ->
      let values = samples program named depth leaf in
      List.concat_map (fun v -> List.map (fun r -> v :: r) rest) values
      |> take 36)
    leaves [ [] ]

(* The lengths sampled for the length leaf [leaf] among the [subjects] of
   [rules]: 0, and each length a row's pattern names at any subject that
   is [leaf], with the lengths one unit either side of it, a byte for a
   [bytes] and a bit for a [bits], none negative.  Every sample is a
   length the view's type admits, since the match check refuses a
   pattern over a [bytes] whose length is not whole bytes. *)
let length_samples subjects (rules : Core_ir.rule list) leaf :
    Core_ir.constant list =
  let around length (subject : Core_ir.view_type) =
    let unit = match subject with Bytes_view -> 8 | Bits_view -> 1 in
    [ length - unit; length; length + unit ]
  in
  let rec named (pattern : Core_ir.pattern) =
    match pattern with
    | Pat_length { bound = Exactly length | At_least length; subject } -> around length subject
    | Pat_bits { layout; subject; _ } ->
        let (Exactly length | At_least length) = Bit_test.lengths (Bit_test.read layout) in
        around length subject
    | Pat_bind { pattern; _ } -> named pattern
    | Pat_wildcard | Pat_constant _ | Pat_constructor _ -> []
  in
  let at_leaf (subject : Core_ir.operand) pattern =
    match subject with
    | Var var when Core_name.same_var var leaf -> named pattern
    | Var _ | Constant _ -> []
  in
  List.concat_map
    (fun (rule : Core_ir.rule) ->
      List.concat (List.map2 at_leaf subjects rule.patterns))
    rules
  |> List.cons 0
  |> List.filter (fun length -> length >= 0)
  |> List.sort_uniq Int.compare
  |> List.map (fun length : Core_ir.constant ->
         Integer { integer = I32; value = Exact.of_int length })

(* [differs program subjects rules decision] is a sampled subject value
   for which the decision's tree and first-match selection disagree. *)
let differs program subjects (rules : Core_ir.rule list) tree =
  let named =
    List.fold_left
      (fun acc (rule : Core_ir.rule) -> List.fold_left scalars acc rule.patterns)
      [] rules
  in
  let length_vars = length_leaves subjects rules in
  let lengths leaf = List.exists (Core_name.same_var leaf) length_vars in
  let candidates =
    List.map
      (fun subject ->
        Array.of_list
          (match (subject : Core_ir.operand) with
          | Constant c -> [ c ]
          | Var var when lengths var -> length_samples subjects rules var
          | Var var -> (
              match samples program named 2 (Core_name.var_type var) with
              | [] ->
                  (* A leaf of a type no constant has, which no pattern
                     tests: any value stands for it. *)
                  [ Integer { integer = I32; value = Exact.zero } ]
              | values -> values)))
      subjects
  in
  let random = Random.State.make [| List.length rules |] in
  (* A variable named as two subjects has one value. *)
  let draw (env, values) (subject : Core_ir.operand) candidates =
    let fresh () = candidates.(Random.State.int random (Array.length candidates)) in
    match subject with
    | Constant c -> (env, c :: values)
    | Var var -> (
        match List.find_opt (fun (v, _) -> Core_name.same_var v var) env with
        | Some (_, value) -> (env, value :: values)
        | None ->
            let value = fresh () in
            ((var, value) :: env, value :: values))
  in
  let pins =
    List.concat_map
      (fun (rule : Core_ir.rule) ->
        List.concat_map
          (fun (bits : Core_ir.bit_pattern) ->
            List.filter_map
              (fun (field : Core_ir.bit_field) ->
                match field with
                | Pinned (Var var) -> Some var
                | Pinned (Constant _) | No_leaf | Value _ | View _ -> None)
              bits.fields)
          (Core_tree.bit_patterns rule.patterns))
      rules
    |> List.sort_uniq Core_name.compare_var
  in
  (* A pin's value: one the sampled bytes often hold, or one past the
     range of a field of four bits. *)
  let pinned var : Core_name.var * Core_ir.constant =
    match Core_name.var_type var with
    | Integer integer ->
        let value = [| 0; 1; 2; 0x12 |].(Random.State.int random 4) in
        (var, Integer { integer; value = Exact.of_int value })
    | Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _ | Owner
    | Writer | Function _ ->
        Alcotest.fail "a pin of other than an integer"
  in
  let attempt _ =
    let outside = List.map pinned pins in
    let env, values = List.fold_left2 draw (outside, []) subjects candidates in
    let values = List.rev values in
    let outcomes = Array.init (List.length rules) (fun _ -> Random.State.bool random) in
    let passes index = outcomes.(index) in
    let objects = program.Core_ir.objects in
    let join, passed = run_tree objects ~passes env tree in
    match first_match objects ~passes env rules values with
    | Some (rule, bound)
      when Int.equal rule join
           (* What the rule's guard gave follows what its patterns bind. *)
           && List.equal equal_constant bound (take (List.length bound) passed) ->
        false
    | Some _ | None -> true
  in
  List.exists attempt (List.init 200 Fun.id)

(* The counting tests of one decision: no path tests a variable twice
   unless the match names it as two subjects; a case reads only payload
   leaves its subtree uses; the tree jumps to every join point. *)
let rec tested_twice path (tree : Core_ir.tree) =
  match tree with
  | Guard { pass; fail; _ } | Test { pass; fail; _ } ->
      tested_twice path pass || tested_twice path fail
  | Step { next; _ } -> tested_twice path next
  | Jump _ -> false
  | Switch { subject; cases; default } ->
      let path, again =
        match subject with
        | Var var -> (var :: path, List.exists (Core_name.same_var var) path)
        | Constant _ -> (path, false)
      in
      again
      || List.exists (fun case -> tested_twice path (case_tree case)) cases
      || Option.fold ~none:false ~some:(tested_twice path) default

and case_tree (case : Core_ir.case) =
  match case with Value_case { tree; _ } | Constructor_case { tree; _ } -> tree

let rec uses var (tree : Core_ir.tree) =
  let is_var = function
    | Core_ir.Var used -> Core_name.same_var used var
    | Constant _ -> false
  in
  let read_in block = List.exists (fun (operand, _) -> is_var operand) (Core_tree.uses block) in
  match tree with
  | Guard { guard = { test = block; gives = _ }; pass; fail } | Test { test = block; pass; fail } ->
      read_in block || uses var pass || uses var fail
  | Step { step; gives = _; next } -> read_in step || uses var next
  | Jump { arguments; _ } -> List.exists is_var arguments
  | Switch { subject; cases; default } ->
      is_var subject
      || List.exists (fun case -> uses var (case_tree case)) cases
      || Option.fold ~none:false ~some:(uses var) default

let rec reads_unused (tree : Core_ir.tree) =
  let case_reads_unused (case : Core_ir.case) =
    match case with
    | Value_case { tree; _ } -> reads_unused tree
    | Constructor_case { fields; tree; _ } ->
        List.exists
          (function Some var -> not (uses var tree) | None -> false)
          fields
        || reads_unused tree
  in
  match tree with
  | Guard { pass; fail; _ } | Test { pass; fail; _ } ->
      reads_unused pass || reads_unused fail
  | Step { next; _ } -> reads_unused next
  | Jump _ -> false
  | Switch { cases; default; _ } ->
      List.exists case_reads_unused cases
      || Option.fold ~none:false ~some:reads_unused default

let rec jumps acc (tree : Core_ir.tree) =
  match tree with
  | Guard { pass; fail; _ } | Test { pass; fail; _ } ->
      jumps (jumps acc pass) fail
  | Step { next; _ } -> jumps acc next
  | Jump { join; _ } -> join :: acc
  | Switch { cases; default; _ } ->
      let acc =
        List.fold_left (fun acc case -> jumps acc (case_tree case)) acc cases
      in
      Option.fold ~none:acc ~some:(jumps acc) default

(* The guard copies of a tree, each with the rule it belongs to. *)
let rec guard_copies acc (tree : Core_ir.tree) =
  match tree with
  | Guard { guard; pass; fail } ->
      guard_copies (guard_copies ((guarded_rule pass, guard) :: acc) pass) fail
  | Test { test = _; pass; fail } -> guard_copies (guard_copies acc pass) fail
  | Step { next; _ } -> guard_copies acc next
  | Jump _ -> acc
  | Switch { cases; default; _ } ->
      let acc =
        List.fold_left (fun acc case -> guard_copies acc (case_tree case)) acc cases
      in
      Option.fold ~none:acc ~some:(guard_copies acc) default

let aliased subjects =
  let vars =
    List.filter_map
      (function Core_ir.Var var -> Some var | Constant _ -> None)
      subjects
  in
  List.length (List.sort_uniq Core_name.compare_var vars) < List.length vars

(* [compare_programs source compiled] walks the program before and after
   match compilation side by side and answers the first problem: a match
   left, a binding added or lost, or a decision that fails a check
   above.  What a rule takes of its bit patterns itself is made code by the
   pass's own Bit_rule, so the comparison judges the trees, never that
   code, which the differential suite and the counts of loads and cuts
   judge; a decision holds where it does for one of the [takings], and
   where it holds for none, the problem is that of the first. *)
let compare_programs { lowered = source; names; takings } (compiled : Core_ir.program) =
  let problem = ref None in
  let report text = if Option.is_none !problem then problem := Some text in
  (* [~renamed]: [b] is a guard's copy, whose variables are new, so
     first-match selection over [a]'s names cannot be run on its trees, and
     what [a]'s rules take is made code with the guard. *)
  let rec block ~renamed (a : Core_ir.block) (b : Core_ir.block) =
    if List.compare_lengths a.bindings b.bindings <> 0 then
      report "a block's bindings changed"
    else List.iter2 (binding ~renamed) a.bindings b.bindings
  and binding ~renamed (a : Core_ir.binding) (b : Core_ir.binding) =
    match (a.computation, b.computation) with
    | Match { subjects; rules }, Decide { joins; tree } ->
        if renamed then decision ~renamed subjects rules joins tree
        else taken_as takings subjects rules joins tree
    | _, Match _ -> report "a match is left"
    | Match _, (Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
    | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Fn _ | Call_value _ | Call_with_environment _ | Region_block _ | Scoped_call _) ->
        report "a match became another computation"
    | (Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
    | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Fn _ | Call_value _ | Call_with_environment _ | Decide _ | Region_block _ | Scoped_call _), _ -> ()
  and taken_as takings subjects rules joins tree =
    let holds taken =
      let take (rule : Core_ir.rule) = Bit_rule.rule names taken rule ~body:rule.body in
      problem := None;
      decision ~renamed:false subjects (List.map take rules) joins tree;
      Option.is_none !problem
    in
    if Option.is_none !problem then
      match takings with
      | [] -> ()
      | first :: others ->
          if not (holds first) then (
            let found = !problem in
            if not (List.exists holds others) then problem := found)
  and decision ~renamed subjects rules joins tree =
    if List.compare_lengths rules joins <> 0 then report "a rule lost or copied"
    else (
      List.iter2
        (fun (rule : Core_ir.rule) (join : Core_ir.join) ->
          block ~renamed rule.body join.join_body)
        rules joins;
      List.iter
        (fun (index, copy) ->
          match (List.nth rules index : Core_ir.rule).guard with
          | Some guard -> block ~renamed:true guard.test copy.Core_ir.test
          | None -> report "a guard of a rule that has none")
        (guard_copies [] tree);
      if (not (aliased subjects)) && tested_twice [] tree then
        report "a path tests a variable twice";
      if reads_unused tree then report "a case reads a leaf it does not use";
      if List.length (List.sort_uniq Int.compare (jumps [] tree))
         <> List.length joins
      then report "a join point no jump reaches";
      if (not renamed) && differs source subjects rules tree then
        report "the tree selects another rule than first match")
  in
  List.iter2
    (fun (a : Core_ir.func) (b : Core_ir.func) ->
      block ~renamed:false a.body b.body)
    source.functions compiled.functions;
  !problem

let generated_typed (generated : Program_gen.t) =
  match Infer.program ~basis:[] generated.program with
  | Error error -> QCheck2.Test.fail_report (Type_error.describe error)
  | Ok closed -> (
      match Match_check.closed closed with
      | Ok checked -> checked
      | Error errors ->
          QCheck2.Test.fail_report
            (String.concat "\n" (List.map Match_check.describe errors)))

let decisions_made = ref 0

let rec count_decisions (block : Core_ir.block) =
  List.fold_left
    (fun sum (binding : Core_ir.binding) ->
      match binding.computation with
      | Decide { joins; _ } ->
          List.fold_left
            (fun sum (join : Core_ir.join) -> sum + count_decisions join.join_body)
            (sum + 1) joins
      | Fn _ | Call_value _ | Call_with_environment _ ->
          invalid_arg "Test_Match_Compile: a function value is not compiled yet"
      | Match _ | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
      | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Region_block _ | Scoped_call _ -> sum)
    0 block.bindings

let compiles_and_selects choice generated =
  let typed = generated_typed generated in
  match (Eval.program (Match_check.closed_program typed).typed).stopped with
  | Some _ -> true
  | None when Result.is_error (lowered typed) ->
      (* a refusal of lowering, which test_lower covers *)
      true
  | None -> (
      let once () =
        match compiled choice typed with
        | Error message -> QCheck2.Test.fail_report message
        | Ok pair -> pair
      in
      let source, program = once () in
      let _, again = once () in
      List.iter
        (fun (func : Core_ir.func) ->
          decisions_made := !decisions_made + count_decisions func.body)
        program.functions;
      if Core_print.program program <> Core_print.program again then
        QCheck2.Test.fail_report "two compilations differ"
      else
        match compare_programs source program with
        | None -> true
        | Some problem ->
            QCheck2.Test.fail_reportf "%s:\n%s" problem
              (Core_print.program program))

(* A guarded rule whose first column is a wildcard, after a rule that
   tests that column: the guard is on several paths of the tree, one copy
   on each.  A guard calls a function that holds a match, and a guard
   reads a constructor's payload and holds a match of its own. *)
let guarded_text =
  {|datatype t = A of int | B of bool | C
fun pos (x : t) = case x of A n => n > 0 | B b => b | C => false
fun f (x : t, y : bool) =
  case (x, y) of
    (A 0, true) => 0
  | (_, true) if pos x => 1
  | (A n, _) => n
  | (B b, false) if b orelse y => 2
  | _ => 3
fun main () = f (A 1, true) + f (B true, false) + f (C, true)|}

let rec decisions_of acc (block : Core_ir.block) =
  List.fold_left
    (fun acc (binding : Core_ir.binding) ->
      match binding.computation with
      | Decide { joins; tree } ->
          List.fold_left
            (fun acc (join : Core_ir.join) -> decisions_of acc join.join_body)
            (tree :: acc) joins
      | Match _ | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
      | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Fn _ | Call_value _ | Call_with_environment _ | Region_block _ | Scoped_call _ -> acc)
    acc block.bindings

let copies_in (program : Core_ir.program) =
  List.concat_map
    (fun (func : Core_ir.func) ->
      List.concat_map (guard_copies []) (decisions_of [] func.body))
    program.functions

(* The guard's code appears once on each path that reaches its rule:
   whichever column the tree tests first, two paths fail [(true, true)],
   one on each column's [false], so the guard has exactly two copies. *)
let guard_copy_count choice () =
  let text =
    "fun f (x : bool, y : bool, z : int) =\n\
    \  case (x, y) of (true, true) => 0 | _ if z > 0 => 1 | _ => 2\n\
     fun main () = f (true, false, 1)\n"
  in
  match compiled choice (checked_exn text) with
  | Error message -> Alcotest.fail message
  | Ok (_, program) ->
      Alcotest.(check int) "copies of the guard" 2 (List.length (copies_in program))

let guarded choice () =
  match compiled choice (checked_exn guarded_text) with
  | Error message -> Alcotest.fail message
  | Ok (source, program) ->
      Option.iter (fun problem -> Alcotest.fail problem)
        (compare_programs source program);
      let copies = copies_in program in
      let of_rule index =
        List.length (List.filter (fun (rule, _) -> Int.equal rule index) copies)
      in
      Alcotest.(check bool)
        "the second rule's guard on several paths" true
        (of_rule 1 >= 2 && of_rule 3 >= 1)

let generated name choice =
  QCheck_alcotest.to_alcotest
    ~rand:(Random.State.make [| 44 |])
    (QCheck2.Test.make ~name ~count:2_000
       ~print:(fun (generated : Program_gen.t) ->
         Pretty.program generated.program)
       (Program_gen.generate ~floats:true ~objects:false)
       (compiles_and_selects choice))

(* A match whose subject is a constant object, a boxed value the image
   holds: first-match selection and the tree both read the object as its
   construction and select the rule its contents match, not the
   wildcard a test of the reference alone would reach. *)
let constant_subject () =
  let text =
    with_main "f ()"
      "datatype t = Leaf | Node of t * int * t\n\
       val tree = Node (Leaf, 1, Node (Leaf, 2, Leaf))\n\
       fun f () = case tree of Node (Node _, n, _) => n \
       | Node (_, n, Node (_, m, _)) => n + m | _ => 0\n"
  in
  let source, program = compiled_exn text in
  let decision (p : Core_ir.program) =
    List.find_map
      (fun (func : Core_ir.func) ->
        List.find_map
          (fun (binding : Core_ir.binding) ->
            match binding.computation with
            | Match { subjects; rules } -> Some (`Match (subjects, rules))
            | Decide { tree; _ } -> Some (`Decide tree)
            | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
            | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
            | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _
            | Length _
            | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Fn _ | Call_value _ | Call_with_environment _ | Region_block _ | Scoped_call _ ->
                None)
          func.body.bindings)
      p.functions
  in
  let constant (operand : Core_ir.operand) =
    match operand with
    | Constant c -> c
    | Var _ -> Alcotest.fail "a variable subject"
  in
  match (decision source.lowered, decision program) with
  | Some (`Match (subjects, rules)), Some (`Decide tree) ->
      let passes _ = true in
      Alcotest.(check (option int))
        "first match" (Some 1)
        (Option.map fst
           (first_match source.lowered.objects ~passes [] rules
              (List.map constant subjects)));
      Alcotest.(check int)
        "the tree" 1
        (fst (run_tree source.lowered.objects ~passes [] tree));
      Alcotest.(check (option string))
        "compared" None
        (compare_programs source program)
  | ( (None | Some (`Match _ | `Decide _)),
      (None | Some (`Match _ | `Decide _)) ) ->
      Alcotest.fail "no match and its decision"

(* Forbidden samples: one compiled program, each changed to break one
   rule Core_check gives decisions, refused with that rule. *)

let sample_text =
  "datatype shape = Circle of int | Square of int * int | Empty\n\
   fun f (s, n : int) = case (s, n) of (Circle r, 0) => r \
   | (Square (w, _), _) => w | (_, m) => m\n"

let map_first_decision change (program : Core_ir.program) =
  let changed = ref false in
  let binding (binding : Core_ir.binding) =
    match binding.computation with
    | Decide { joins; tree } when not !changed ->
        changed := true;
        let joins, tree = change joins tree in
        { binding with computation = Decide { joins; tree } }
    | Fn _ | Call_value _ | Call_with_environment _ ->
        invalid_arg "Test_Match_Compile: a function value is not compiled yet"
    | Decide _ | Match _ | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
    | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Region_block _ | Scoped_call _ ->
        binding
  in
  let func (func : Core_ir.func) =
    Core_ir.updated func
      ~bindings:(List.map binding func.body.bindings)
  in
  { program with functions = List.map func program.functions }

let refused_by expected change =
  let _, program = compiled_exn (with_main "f (Empty, 0)" sample_text) in
  match Core_check.check (map_first_decision change program) with
  | Ok _ -> Alcotest.fail "a broken decision was accepted"
  | Error failure ->
      Alcotest.(check string)
        "invariant"
        (Core_check.invariant_name expected)
        (Core_check.invariant_name failure.invariant)

let first_switch change (tree : Core_ir.tree) : Core_ir.tree =
  match tree with
  | Switch { subject; cases; default } -> change subject cases default
  | Jump _ | Guard _ | Test _ | Step _ -> tree

let no_default () =
  refused_by Total_switch (fun joins tree ->
      ( joins,
        first_switch
          (fun subject cases _ -> Switch { subject; cases; default = None })
          tree ))

let repeated_case () =
  refused_by Total_switch (fun joins tree ->
      ( joins,
        first_switch
          (fun subject cases default ->
            (* The first constructor again, reading nothing, to the
               default's tree, so only the repetition is wrong. *)
            match (cases, default) with
            | Constructor_case c :: _, Some tree ->
                let fields = List.map (fun _ -> None) c.fields in
                let again = Core_ir.Constructor_case { c with fields; tree } in
                Switch { subject; cases = cases @ [ again ]; default }
            | (Constructor_case _ | Value_case _) :: _, _ | [], _ ->
                Alcotest.fail "the sample's switch is not on a datatype")
          tree ))

let missing_join () =
  refused_by Declared (fun joins _ ->
      (joins, Jump { join = List.length joins; arguments = [] }))

let jump_arguments () =
  refused_by Exact_leaves (fun joins _ -> (joins, Jump { join = 2; arguments = [] }))

(* A join point's block uses a payload variable the tree read. *)
let field_out_of_scope () =
  refused_by Scope (fun joins tree ->
      let field =
        first_switch
          (fun _ cases _ ->
            match cases with
            | Constructor_case { fields = Some var :: _; _ } :: _ ->
                Jump { join = 0; arguments = [ Var var ] }
            | (Constructor_case _ | Value_case _) :: _ | [] -> tree)
          tree
      in
      match (field, joins) with
      | Jump { arguments; _ }, (join : Core_ir.join) :: rest ->
          ( { join with join_body = { join.join_body with result = arguments } }
            :: rest,
            tree )
      | (Jump _ | Switch _ | Guard _ | Test _ | Step _), _ ->
          Alcotest.fail "the sample's first case reads no field")

(* Bit patterns *)

(* The decision trees of [text]'s functions over a view, built with
   [choice], one for each, in program order. *)
let view_decisions ?choice ?bit_tests text =
  let _, program = compiled_exn ?choice ?bit_tests ~basis:true text in
  List.concat_map
    (fun (func : Core_ir.func) ->
      List.filter_map
        (fun (binding : Core_ir.binding) ->
          match binding.computation with
          | Decide { tree; _ } -> Some tree
          | Match _ | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
          | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
          | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
          | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Region_block _ | Scoped_call _ | Fn _ | Call_value _
          | Call_with_environment _ ->
              None)
        func.body.bindings)
    program.functions

(* The two settings of each switch of the pass. *)
let settings : (Match_compile.column_choice * Match_compile.bit_tests) list =
  [ (Heuristic, Shared); (Leftmost, Shared); (Heuristic, Each_rule); (Leftmost, Each_rule) ]

let every_setting check =
  List.iter (fun (choice, bit_tests) -> check (view_decisions ~choice ~bit_tests)) settings

(* The outcomes of a two-way test of the tree. *)
let two_way (tree : Core_ir.tree) =
  match tree with
  | Test { test = _; pass; fail } -> Some (pass, fail)
  | Guard _ | Jump _ | Switch _ | Step _ -> None

(* [tree] tests nothing more and jumps to [join]. *)
let rec jumps_to join (tree : Core_ir.tree) =
  match tree with
  | Jump { join = target; _ } -> Int.equal target join
  | Step { next; _ } -> jumps_to join next
  | Switch _ | Guard _ | Test _ -> false

let one_decision what = function
  | [ tree ] -> tree
  | [] | _ :: _ :: _ -> Alcotest.fail (what ^ ": not one decision")

(* The loop over a bytes value compares the length once on each path:
   where the first clause's comparison fails, the length is below 8 and
   a whole number of bytes, so it is 0 and the second clause matches. *)
let bytes_loop () =
  every_setting (fun decisions ->
      let tree =
        one_decision "the loop"
          (decisions
             "val frame = Bytes.buildHeap <<1:u8, 2:u8>>\n\
              fun count (b : bytes, n : int) =\n\
             \  case b of <<_:u8, rest:bytes>> => count (rest, n + 1) | <<>> => n\n\
              fun main () = count (frame, 0)\n")
      in
      match two_way tree with
      | Some (pass, fail) when jumps_to 0 pass && jumps_to 1 fail -> ()
      | Some _ | None -> Alcotest.fail "the loop is not one comparison of its length")

(* Lengths decided by what several comparisons established: after the
   length is found to be neither 8 nor 16 nor at least 24, a bytes value
   can only be empty, so the last clause is taken without a test. *)
let lengths_add_up () =
  every_setting (fun decisions ->
      let tree =
        one_decision "the frames"
          (decisions
             "val frame = Bytes.buildHeap <<1:u8, 2:u8>>\n\
              fun f (b : bytes) =\n\
             \  case b of\n\
             \    <<_:u8>> => 1\n\
             \  | <<_:u16>> => 2\n\
             \  | <<_:u24, _:bytes>> => 3\n\
             \  | <<>> => 4\n\
              fun main () = f frame\n")
      in
      let rec chain expected (tree : Core_ir.tree) =
        match (expected, two_way tree) with
        | join :: rest, Some (pass, fail) when jumps_to join pass -> chain rest fail
        | [ last ], None when jumps_to last tree -> ()
        | ([] | _ :: _), (Some _ | None) ->
            Alcotest.fail "not one comparison for each of the first three clauses"
      in
      chain [ 0; 1; 2; 3 ] tree)

(* Over a bits value, a length below 8 is not yet 0: the second clause's
   length is compared, and its failure leaves the last clause. *)
let bits_lengths () =
  every_setting (fun decisions ->
      let compared_twice tree =
        match two_way tree with
        | Some (pass, fail) when jumps_to 0 pass -> (
            match two_way fail with
            | Some (pass, fail) -> jumps_to 1 pass && jumps_to 2 fail
            | None -> false)
        | Some _ | None -> false
      in
      if
        not
          (List.exists compared_twice
             (decisions
                "val frame = Bytes.buildHeap <<1:u8>>\n\
                 fun f (b : bits) =\n\
                \  case b of <<_:u8, _:bits>> => 1 | <<>> => 2 | _ => 3\n\
                 fun main () = case frame of <<b:bits>> => f b\n"))
      then Alcotest.fail "the empty bits value is not compared")

(* Random matches of length patterns over one view: each row exactly or at
   least a count of units, a byte over [bytes] and a bit over [bits], some
   with a guard, the rows an earlier unguarded one covers left out and a
   last [_] where the rows leave a length uncovered, so the match check
   accepts every match drawn.  A guard that fails takes the path past a
   length test its row passed, so what a passed test established decides
   later rows.  The oracle compares each tree with first-match selection
   over the lengths around every one a row names. *)
type length_row = { exactly : bool; units : int; guarded : bool }

let length_match ~bytes rows =
  let view = if bytes then "bytes" else "bits" in
  (* [covered_from exact least units]: every count from [units] up is
     covered by [exact], the counts of the exact rows kept, and [least],
     the smallest lower bound kept. *)
  let covered_from exact least units =
    match least with
    | None -> false
    | Some least ->
        least <= units
        || List.for_all
             (fun u -> List.mem u exact)
             (List.init (least - units) (( + ) units))
  in
  let kept, exact, least =
    List.fold_left
      (fun (kept, exact, least) row ->
        let covered =
          (row.exactly && List.mem row.units exact)
          || covered_from exact least row.units
        in
        if covered then (kept, exact, least)
        else if row.guarded then (row :: kept, exact, least)
        else if row.exactly then (row :: kept, row.units :: exact, least)
        else
          let least =
            Option.fold ~none:row.units ~some:(Int.min row.units) least
          in
          (row :: kept, exact, Some least))
      ([], [], None) rows
  in
  let pattern { exactly; units; guarded } =
    (match (exactly, units) with
    | true, 0 -> "<<>>"
    | false, 0 -> Printf.sprintf "<<_:%s>>" view
    | true, units -> Printf.sprintf "<<_:%s(%d)>>" view units
    | false, units -> Printf.sprintf "<<_:%s(%d), _:%s>>" view units view)
    ^ if guarded then " if k > 0" else ""
  in
  let last = if covered_from exact least 0 then [] else [ "_" ] in
  let rules =
    List.mapi
      (fun i pattern -> Printf.sprintf "%s => %d" pattern i)
      (List.rev_map pattern kept @ last)
  in
  let entry =
    if bytes then "f (frame, 1)" else "case frame of <<b:bits>> => f (b, 1)"
  in
  String.concat "\n"
    [
      "val frame = Bytes.buildHeap <<1:u8>>";
      Printf.sprintf "fun f (b : %s, k : int) =" view;
      "  case b of";
      "    " ^ String.concat "\n  | " rules;
      "fun main () = " ^ entry;
      "";
    ]

let length_rows =
  QCheck2.Gen.(
    pair bool
      (list_size (int_range 1 6)
         (map3
            (fun exactly units guarded -> { exactly; units; guarded })
            bool (int_range 0 4) (map (fun n -> n = 0) (int_range 0 2)))))

let lengths_select =
  QCheck_alcotest.to_alcotest
    ~rand:(Random.State.make [| 45 |])
    (QCheck2.Test.make ~name:"length patterns select as first match"
       ~count:150
       ~print:(fun (bytes, rows) -> length_match ~bytes rows)
       length_rows
       (fun (bytes, rows) ->
         let text = length_match ~bytes rows in
         List.for_all
           (fun (choice, bit_tests) ->
             match compiled ~bit_tests choice (checked_exn ~basis:true text) with
             | Error message -> QCheck2.Test.fail_report message
             | Ok (source, program) -> (
                 match compare_programs source program with
                 | None -> true
                 | Some problem ->
                     QCheck2.Test.fail_reportf "%s:\n%s" problem
                       (Core_print.program program)))
           settings))

(* Written matches over views: in a constructor's payload, where the length
   and contents are tested, and the fields read, as a subject's are, in the
   case that reads it; and rows whose fields differ in byte order, sign or
   place alone, which share no value. *)
let written_views () =
  List.iter
    (fun text ->
      List.iter
        (fun (choice, bit_tests) ->
          let source, program = compiled_exn ~choice ~bit_tests ~basis:true text in
          match compare_programs source program with
          | None -> ()
          | Some problem -> Alcotest.fail (problem ^ ":\n" ^ Core_print.program program))
        settings)
    [
      "val frame = Bytes.buildHeap <<1:u8>>\n\
       fun f (ob : bytes option) =\n\
      \  case ob of SOME <<_:bytes(1)>> => 0 | SOME _ => 1 | NONE => 2\n\
       fun main () = f (SOME frame)\n";
      "val frame = Bytes.buildHeap <<1:u8>>\n\
       fun f (ob : bytes option, k : int) =\n\
      \  case (ob, k) of\n\
      \    (SOME <<1:u8, x:u16le, _:bytes>>, 1) => U16.toInt x\n\
      \  | (SOME <<1:u8, 2:u8, y:u8>>, _) if k > 2 => U8.toInt y\n\
      \  | (SOME <<t:u8, r:bytes>>, _) => (case r of <<>> => U8.toInt t | _ => 7)\n\
      \  | _ => 2\n\
       fun main () = f (SOME frame, 1)\n";
      "val frame = Bytes.buildHeap <<1:u8>>\n\
       fun f (b : bytes, k : int) =\n\
      \  case b of\n\
      \    <<x:u16, y:u8, _:bytes>> if U16.toInt x + U8.toInt y > k => U16.toInt x + U8.toInt y\n\
      \  | <<x:u16le, y:i8, _:bytes>> if I8.toInt y > k => U16.toInt x + I8.toInt y\n\
      \  | <<x:u8, y:u8, 1:u8, _:bytes>> => U8.toInt x + U8.toInt y\n\
      \  | <<x:i8, 1:u8, _:bytes>> => I8.toInt x\n\
      \  | <<x:u16, _:bytes>> => U16.toInt x\n\
      \  | _ => 2\n\
       fun main () = f (frame, 1)\n";
    ]

(* No path loads a bit of a view twice: the loads of the steps on a path,
   each as its owner, its offset and the bits it holds from there.  It is
   asked of matches whose fields are all of one format, so that a bit of a
   field with a value is a bit of the same field in every row; the
   subject's own offset is the base of every load of theirs. *)
let rec loads_twice path (tree : Core_ir.tree) =
  match tree with
  | Jump _ -> false
  | Test { pass; fail; _ } | Guard { pass; fail; _ } ->
      loads_twice path pass || loads_twice path fail
  | Switch { cases; default; _ } ->
      List.exists (fun case -> loads_twice path (case_tree case)) cases
      || Option.fold ~none:false ~some:(loads_twice path) default
  | Step { step; next; _ } ->
      let loaded =
        List.filter_map
          (fun (binding : Core_ir.binding) ->
            match binding.computation with
            | Load_window { owner; offset; counted = In_bits; width; displacement } ->
                Some (owner, offset, displacement, displacement + width)
            | Match _ | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
            | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
            | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
            | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Decide _ | Region_block _ | Scoped_call _ | Fn _ | Call_value _
            | Call_with_environment _
            | Load_window { counted = In_bytes; _ } ->
                None)
          step.bindings
      in
      let overlap (owner, offset, first, last) (owner', offset', first', last') =
        Core_tree.same_operand owner owner'
        && Core_tree.same_operand offset offset'
        && first < last' && first' < last
      in
      List.exists (fun load -> List.exists (overlap load) path) loaded
      || loads_twice (loaded @ path) next

(* Random matches over the contents of one view: rows of up to nine fields,
   so of several windows, each a literal, a pin, a binder or skipped, of
   formats that differ in width, byte order and signedness or, for [grid],
   all of one byte; the rest of the view taken or not, some rows with a
   guard, a last [_].  The literals are small, so rows agree and differ on
   them often.  A match the match check refuses, a row of it covered by
   those before, is drawn again with a guard on every row, which no row
   covers. *)
type content_row = { segments : (int * int) list; rest : bool; row_guarded : bool }

(* A field's format: its width, a pin of the type it binds and its value
   as an [int]. *)
type content_format = {
  format : string;
  width : int;
  signed : bool;
  pin : string option;
  to_int : string;
}

let content_formats =
  let format ?pin ?(signed = false) format width to_int = { format; width; signed; pin; to_int } in
  [|
    format "u8" 8 ~pin:"p" "U8.toInt ";
    format "u8" 8 ~pin:"p" "U8.toInt ";
    format "u4" 4 ~pin:"p" "U8.toInt ";
    format "i8" 8 ~pin:"s" ~signed:true "I8.toInt ";
    format "u16" 16 ~pin:"q" "U16.toInt ";
    format "u16le" 16 ~pin:"q" "U16.toInt ";
    format "i16le" 16 ~signed:true "I16.toInt ";
    format "i24le" 24 ~pin:"k" ~signed:true "";
    format "u32" 32 "U32.toInt ";
    format "u64le" 64 "U64.toInt ";
  |]

let content_match ~grid ~all_guarded rows =
  let formats = if grid then [| content_formats.(0) |] else content_formats in
  let row index { segments; rest; row_guarded } =
    let field i (bits, values) (term, format) =
      let { format; width; signed; pin; to_int } = formats.(format mod Array.length formats) in
      (* A field that must start on a byte takes the next one. *)
      let bits, before =
        if width mod 8 = 0 && bits mod 8 <> 0 then (bits + 4, [ "_:u4" ]) else (bits, [])
      in
      let name = Printf.sprintf "x%d" i in
      let term, value =
        match term with
        | 0 | 1 | 2 -> (string_of_int term, [])
        | 3 -> (Option.fold ~none:"1" ~some:(fun pin -> "^" ^ pin) pin, [])
        | 4 -> ((if signed then "~1" else "1"), [])
        | 5 | 6 -> (name, [ to_int ^ name ])
        | _ -> ("_", [])
      in
      ((bits + width, values @ value), before @ [ Printf.sprintf "%s:%s" term format ])
    in
    let (bits, values), written =
      List.fold_left
        (fun (state, written, i) segment ->
          let state, more = field i state segment in
          (state, written @ more, i + 1))
        ((0, []), [], 0) segments
      |> fun (state, written, _) -> (state, written)
    in
    let written = if bits mod 8 = 0 then written else written @ [ "_:u4" ] in
    let written = if rest then written @ [ "r:bytes" ] else written in
    let values = if rest then values @ [ "(case r of <<_:u8, _:bytes>> => 1 | _ => 0)" ] else values in
    let guard =
      match (row_guarded || all_guarded, values) with
      | false, _ -> ""
      | true, value :: _ -> Printf.sprintf " if %s > k" value
      | true, [] -> " if k > 0"
    in
    Printf.sprintf "<<%s>>%s => %s" (String.concat ", " written) guard
      (String.concat " + " (string_of_int index :: values))
  in
  String.concat "\n"
    [
      "val frame = Bytes.buildHeap <<1:u8>>";
      "fun f (b : bytes, k : int, p : u8, q : u16, s : i8) =";
      "  case b of";
      "    " ^ String.concat "\n  | " (List.mapi row rows @ [ "_ => 99" ]);
      "fun main () = f (frame, 1, 0, 1, 2)";
      "";
    ]

let content_checked ~grid rows =
  let checked ~all_guarded =
    let text = content_match ~grid ~all_guarded rows in
    match Basis_fixture.closed (parse_exn text) with
    | Error error -> QCheck2.Test.fail_reportf "%s\n%s" (Type_error.describe error) text
    | Ok closed -> (text, Match_check.closed closed)
  in
  match checked ~all_guarded:false with
  | text, Ok closed -> (text, closed)
  | _, Error _ -> (
      match checked ~all_guarded:true with
      | text, Ok closed -> (text, closed)
      | text, Error errors ->
          QCheck2.Test.fail_reportf "%s\n%s"
            (String.concat "\n" (List.map Match_check.describe errors))
            text)

let contents_select =
  let row =
    QCheck2.Gen.(
      map3
        (fun segments rest guarded -> { segments; rest; row_guarded = guarded = 0 })
        (list_size (int_range 0 9) (pair (int_range 0 7) (int_range 0 9)))
        bool (int_range 0 3))
  in
  QCheck_alcotest.to_alcotest
    ~rand:(Random.State.make [| 47 |])
    (QCheck2.Test.make ~name:"contents of bit patterns select as first match" ~count:250
       ~print:(fun (grid, rows) -> content_match ~grid ~all_guarded:false rows)
       QCheck2.Gen.(pair bool (list_size (int_range 1 6) row))
       (fun (grid, rows) ->
         let text, closed = content_checked ~grid rows in
         List.for_all
           (fun (choice, bit_tests) ->
             match compiled ~bit_tests choice closed with
             | Error message -> QCheck2.Test.fail_reportf "%s\n%s" message text
             | Ok (source, program) -> (
                 let trees =
                   List.concat_map
                     (fun (func : Core_ir.func) -> decisions_of [] func.body)
                     program.functions
                 in
                 match compare_programs source program with
                 | None when grid && List.exists (loads_twice []) trees ->
                     QCheck2.Test.fail_reportf "a path loads a field twice:\n%s"
                       (Core_print.program program)
                 | None -> true
                 | Some problem ->
                     QCheck2.Test.fail_reportf "%s:\n%s\n%s" problem text
                       (Core_print.program program)))
           settings))

(* The fallback.  [own_bytes ~pairs n]: rule [i] of [n] tests bytes [i] and
   [n + i] of the subject alone, so with the tests shared every rule is
   copied under both outcomes of the first test of the one before it, and
   the tree doubles with each rule, where the code of each rule for itself
   is two checks.  With [pairs], the rules test the pairs of the work
   limit's match as well, which double the tree whatever is shared. *)
let own_bytes ?(pairs = false) n =
  let column i = Printf.sprintf "x%d" i in
  let columns = if pairs then List.init (2 * n) column else [] in
  let tuple cells =
    match cells with [ cell ] -> cell | [] | _ :: _ -> "(" ^ String.concat ", " cells ^ ")"
  in
  let rule i =
    let byte j = if j mod n = i then "1:u8" else "_:u8" in
    Printf.sprintf "%s => %d"
      (tuple
         (("<<" ^ String.concat ", " (List.init (2 * n) byte) ^ ">>")
         :: List.mapi (fun c _ -> if c / 2 = i then "true" else "_") columns))
      i
  in
  let values = List.map (fun column -> "val " ^ column ^ " = c = true") columns in
  with_main "f (frame, true)"
    (Printf.sprintf
       "val frame = Bytes.buildHeap <<1:u8>>\n\
        fun f (b : bytes, c : bool) = let %s in case %s of %s | _ => %d end\n"
       (String.concat " " values)
       (tuple ("b" :: columns))
       (String.concat " | " (List.init n rule))
       n)

(* Rules that test bytes of their own as those of [own_bytes] do, each with
   what else a rule can hold: a binder its guard, its block and the match
   inside the block read, a field whose width is read from the input, a
   guard that matches bits, and a block whose own match has such rules. *)
let nested_own_bytes n =
  let bytes i = List.init (2 * n) (fun j -> if j mod n = i then "1:u8" else "_:u8") in
  let clauses clause = String.concat " | " (List.init n clause) in
  let inner i =
    Printf.sprintf "<<%s, z:u8, _:bytes>> => U8.toInt a + U8.toInt z + %d"
      (String.concat ", " (bytes i)) i
  in
  let outer i =
    Printf.sprintf
      "<<%s, a:u8, m:u8, p:bytes(m), r:bytes>>\n\
      \    if (case r of <<5:u8, _:bytes>> => U8.toInt a > 0 | _ => false) =>\n\
      \    (case p of %s | _ => %d)"
      (String.concat ", " (bytes i)) (clauses inner) i
  in
  with_main "f frame"
    (Printf.sprintf
       "val frame = Bytes.buildHeap <<1:u8>>\nfun f (b : bytes) = case b of %s | _ => 99\n"
       (clauses outer))

(* One clause of [n] literals, no two adjacent, before a [_]. *)
let spread_literals n =
  with_main "f frame"
    (Printf.sprintf
       "val frame = Bytes.buildHeap <<1:u8>>\n\
        fun f (b : bytes) = case b of <<%s>> => 1 | _ => 0\n"
       (String.concat ", " (List.init n (fun _ -> "1:u4, _:u4"))))

(* The listing of [program] with its variables numbered in the order they
   first stand there, so two builds of one program give one text. *)
let renumbered program =
  let numbers = Hashtbl.create 64 in
  let number digits =
    match Hashtbl.find_opt numbers digits with
    | Some number -> number
    | None ->
        let number = string_of_int (Hashtbl.length numbers) in
        Hashtbl.add numbers digits number;
        number
  in
  (* [part] follows a dot, where a variable's number stands. *)
  let part text =
    let digits = String.to_seq text |> Seq.take_while Char.Ascii.is_digit |> String.of_seq in
    let length = String.length digits in
    if length = 0 then text
    else number digits ^ String.sub text length (String.length text - length)
  in
  match String.split_on_char '.' (Core_print.program program) with
  | [] -> ""
  | first :: parts -> String.concat "." (first :: List.map part parts)

type by = Sharing | Fallback

(* What compiled the matches of [closed] under [limit] with the bit tests
   shared, a limit that admits the program with each rule making its own:
   the fallback, where the program is the one that setting gives, or the
   tree that shares the tests, which selects as first match. *)
let compiled_by ~limit choice closed =
  let at bit_tests =
    match compiled_within ~limit ~bit_tests choice closed with
    | Ok pair -> pair
    | Error message -> Alcotest.fail (Printf.sprintf "limit %d: %s" limit message)
  in
  let _, each_rule = at Match_compile.Each_rule in
  let source, shared = at Match_compile.Shared in
  if String.equal (renumbered each_rule) (renumbered shared) then Fallback
  else
    match compare_programs source shared with
    | None -> Sharing
    | Some problem -> Alcotest.fail (problem ^ ":\n" ^ Core_print.program shared)

(* A match whose tree with its bit tests shared passes the limit, or twice
   the work of the tree in which each rule makes its own, compiles as that
   tree, and one that passes the limit both ways is refused by the limit's
   diagnostic, with the tests shared or not.  Two rules over bytes of their
   own share at 1.26 times the work, three at 2.05. *)
let fallback () =
  let closed text = checked_exn ~basis:true text in
  List.iter
    (fun choice ->
      List.iter
        (fun (name, by, text) ->
          Alcotest.(check bool) name true
            (compiled_by ~limit:Match_compile.max_work choice (closed text) = by))
        [
          ("rules of two bytes each", Fallback, own_bytes 14);
          ("ten rules within the limit", Fallback, own_bytes 10);
          ("three rules", Fallback, own_bytes 3);
          ("two rules", Sharing, own_bytes 2);
          ("rules with guards, late fields and matches", Fallback, nested_own_bytes 12);
          ("40 literals", Sharing, spread_literals 40);
          ("200 literals", Fallback, spread_literals 200);
          ("1,000 literals", Fallback, spread_literals 1_000);
        ];
      List.iter
        (fun bit_tests ->
          match compiled ~bit_tests choice (closed (own_bytes ~pairs:true 12)) with
          | Error message -> refused_by_limit message
          | Ok _ -> Alcotest.fail "a match past the limit both ways was compiled")
        [ Match_compile.Shared; Match_compile.Each_rule ])
    [ Match_compile.Heuristic; Match_compile.Leftmost ]

(* Every limit that admits a program where each rule makes its own bit
   tests admits it with them shared: at the least such limit some matches
   are compiled by the fallback and others by sharing. *)
let shared_within_each_rule () =
  let row =
    QCheck2.Gen.(
      let segment = pair (oneof_weighted [ (2, int_range 0 6); (3, pure 7) ]) (int_range 0 9) in
      map3
        (fun segments rest guarded -> { segments; rest; row_guarded = guarded = 0 })
        (list_size (int_range 3 8) segment)
        bool (int_range 0 5))
  in
  let seen = ref [] in
  let admitted (grid, rows) =
    let _, closed = content_checked ~grid rows in
    List.iter
      (fun choice ->
        let limit = least_limit ~bit_tests:Each_rule choice closed in
        seen := compiled_by ~limit choice closed :: !seen)
      [ Match_compile.Heuristic; Match_compile.Leftmost ];
    true
  in
  QCheck2.Test.check_exn
    ~rand:(Random.State.make [| 53 |])
    (QCheck2.Test.make ~count:60
       ~print:(fun (grid, rows) -> content_match ~grid ~all_guarded:false rows)
       QCheck2.Gen.(pair bool (list_size (int_range 3 9) row))
       admitted);
  Alcotest.(check (pair bool bool))
    "some by the fallback, some by sharing" (true, true)
    (List.mem Fallback !seen, List.mem Sharing !seen)

(* A rule's guard that reads the fields its body reads gives the body the
   offset it cut, and each copy of the guard gives its own: the jump
   where the copy passed passes what the copy gave. *)
let guard_gives_to_join () =
  List.iter
    (fun choice ->
      let decisions = view_decisions ~choice ~bit_tests:Each_rule in
      let tree =
        one_decision "the guarded frame"
          (decisions
             "val frame = Bytes.buildHeap <<1:u8, 2:u8, 3:u8>>\n\
              fun g (b : bytes) = 1\n\
              fun f (b : bytes) =\n\
             \  case b of\n\
             \    <<_:u8, x:bytes(1), _:bytes(1)>> if g x = 1 => g x\n\
             \  | _ => 0\n\
              fun main () = f frame\n")
      in
      let rule_guard (tree : Core_ir.tree) =
        match tree with
        | Guard { guard = { gives = [ given ]; _ }; pass; fail } -> Some (given, pass, fail)
        | Guard _ | Jump _ | Switch _ | Test _ | Step _ -> None
      in
      let passes_last given (tree : Core_ir.tree) =
        match tree with
        | Jump { join = 0; arguments } -> (
            match List.rev arguments with
            | Var last :: _ -> Core_name.same_var last given
            | Constant _ :: _ | [] -> false)
        | Jump _ | Switch _ | Guard _ | Test _ | Step _ -> false
      in
      match Option.map (fun (pass, fail) -> (rule_guard pass, fail)) (two_way tree) with
      | Some (Some (given, pass, fail), outer_fail)
        when passes_last given pass && jumps_to 1 fail && jumps_to 1 outer_fail ->
          ()
      | Some (Some _, _) | Some (None, _) | None ->
          Alcotest.fail "not a length test, then the rule's guard passing what it gave")
    [ Match_compile.Heuristic; Leftmost ]

let () =
  Alcotest.run "match_compile"
    [
      ( "listings",
        [
          Alcotest.test_case "scalar" `Quick scalar;
          Alcotest.test_case "the loop over bytes" `Quick bytes_loop;
          Alcotest.test_case "lengths decided by arithmetic" `Quick lengths_add_up;
          Alcotest.test_case "the lengths of bits" `Quick bits_lengths;
          lengths_select;
          contents_select;
          Alcotest.test_case "written matches over views" `Quick written_views;
          Alcotest.test_case "a guard gives its join point leaves" `Quick guard_gives_to_join;
          Alcotest.test_case "enumeration" `Quick enumeration;
          Alcotest.test_case "tuple" `Quick tuple;
          Alcotest.test_case "nested" `Quick nested;
          Alcotest.test_case "literal" `Quick literal;
          Alcotest.test_case "heuristic" `Quick heuristic;
          Alcotest.test_case "leftmost" `Quick leftmost;
          Alcotest.test_case "every u8" `Quick (every_u8 ~guarded:false);
          Alcotest.test_case "every char" `Quick (every_char ~guarded:false);
          Alcotest.test_case "every u8 past a guarded wildcard" `Quick
            (every_u8 ~guarded:true);
          Alcotest.test_case "every char past a guarded wildcard" `Quick
            (every_char ~guarded:true);
          Alcotest.test_case "constant object subject" `Quick constant_subject;
          Alcotest.test_case "guards, leftmost" `Quick
            (guarded Match_compile.Leftmost);
          Alcotest.test_case "guards, heuristic" `Quick
            (guarded Match_compile.Heuristic);
        ] );
      ( "work",
        [
          Alcotest.test_case "ordinary matches, heuristic" `Quick
            (ordinary Match_compile.Heuristic);
          Alcotest.test_case "ordinary matches, leftmost" `Quick
            (ordinary Match_compile.Leftmost);
          Alcotest.test_case "work count" `Quick work_count;
          Alcotest.test_case "past the limit with bit tests shared" `Quick fallback;
          Alcotest.test_case "a limit that admits each rule's own tests" `Quick
            shared_within_each_rule;
          Alcotest.test_case "work limit, heuristic" `Quick
            (work_limit Match_compile.Heuristic);
          Alcotest.test_case "work limit, leftmost" `Quick
            (work_limit Match_compile.Leftmost);
          Alcotest.test_case "guard copies, heuristic" `Quick
            (guard_work Match_compile.Heuristic);
          Alcotest.test_case "guard copies, leftmost" `Quick
            (guard_work Match_compile.Leftmost);
          Alcotest.test_case "guard copy count, heuristic" `Quick
            (guard_copy_count Match_compile.Heuristic);
          Alcotest.test_case "guard copy count, leftmost" `Quick
            (guard_copy_count Match_compile.Leftmost);
        ] );
      ( "checker",
        [
          Alcotest.test_case "no default" `Quick no_default;
          Alcotest.test_case "repeated case" `Quick repeated_case;
          Alcotest.test_case "missing join point" `Quick missing_join;
          Alcotest.test_case "jump arguments" `Quick jump_arguments;
          Alcotest.test_case "field out of scope" `Quick field_out_of_scope;
        ] );
      ( "generated",
        [
          generated "generated programs, heuristic" Match_compile.Heuristic;
          generated "generated programs, leftmost" Match_compile.Leftmost;
          (* The property proves little if few programs hold decisions. *)
          Alcotest.test_case "generated programs hold decisions" `Quick
            (fun () ->
              Alcotest.(check bool)
                (Printf.sprintf "%d decisions" !decisions_made)
                true
                (!decisions_made >= 2_000));
        ] );
    ]
