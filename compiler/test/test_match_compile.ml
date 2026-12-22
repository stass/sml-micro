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

(* [compiled_within ~limit choice typed] is the lowered program and the
   program match compilation makes of it under the work [limit], which
   Core_check accepts; [compiled] is it under the compiler's limit.  The
   lowered program has its bit patterns made code by the pass's own
   Bit_rule, so a comparison of the two judges the trees, never that
   code, which the differential suite and the counts of loads and cuts
   judge. *)
let compiled_within ~limit choice closed =
  match lowered closed with
  | Error message -> Error message
  | Ok (names, checked) -> (
      match Match_compile.program names choice ~limit checked with
      | Error error -> Error (Match_compile.describe_error error)
      | Ok program -> (
          match Core_check.check program with
          | Ok _ -> Ok (Bit_rule.program names (Core_check.program checked), program)
          | Error failure -> Error (refused failure program)))

let compiled choice closed =
  compiled_within ~limit:Match_compile.max_work choice closed

let compiled_exn ?(choice = Match_compile.Heuristic) ?basis text =
  match compiled choice (checked_exn ?basis text) with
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
            | Load_window _ | Reverse_bytes _ | Region_block _ ->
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
  | _, ([] | (Jump _ | Switch _ | Guard _ | Step _) :: _) ->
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

let work_limit choice () =
  let call _ = "f true" in
  ignore (compiled_exn ~choice (with_main (call 6) (pairs 6)));
  match compiled choice (checked_exn (with_main (call 12) (pairs 12))) with
  | Error message ->
      let prefix =
        Printf.sprintf "the match takes more than %d cells"
          Match_compile.max_work
      in
      Alcotest.(check bool) message true (String.starts_with ~prefix message)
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

(* [check_work ~text work] checks that the one match of [text] takes
   [work] by the compiler's count with the heuristic on and off: it compiles
   under a limit of [work] and is refused under one less. *)
let check_work ?basis ~text work =
  List.iter
    (fun choice ->
      let within limit =
        Result.is_ok (compiled_within ~limit choice (checked_exn ?basis text))
      in
      Alcotest.(check (pair bool bool))
        (Printf.sprintf "within %d, within %d" work (work - 1))
        (true, false)
        (within work, within (work - 1)))
    [ Match_compile.Heuristic; Match_compile.Leftmost ]

(* A rule whose guard matches bits.  The guard's copy holds the code of
   that match's checks, so its load and its comparison with 5 count: a
   copy that held the pattern itself would count 58. *)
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
  check_work 68 ~basis:true ~text:guarded_bits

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

(* [built objects value] is [value], or, for a constant object of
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
      | { contents = Elements _ | Closure _ | Byte_string _; _ } -> value)
  | Integer _ | Float _ | Bool _ | Char _ | Constructed _ -> value

(* The source of every comparison has its bit patterns made code. *)
let bits_left () = Alcotest.fail "a bit pattern left in a program without them"

(* [matches objects bound pattern value] is [bound] with what [pattern]
   binds, if [value] matches it. *)
let rec matches objects bound (pattern : Core_ir.pattern)
    (value : Core_ir.constant) =
  match (pattern, built objects value) with
  | Pat_wildcard, _ -> Some bound
  | Pat_bind { var; pattern }, _ ->
      matches objects ((var, value) :: bound) pattern value
  | Pat_constant constant, _ ->
      if equal_constant constant value then Some bound else None
  | Pat_constructor { constructor; payload }, Constructed built
    when Int.equal constructor.index built.constructor.index ->
      matches_all objects bound payload built.payload
  | Pat_constructor _, (Integer _ | Float _ | Bool _ | Char _ | Constructed _ | Object _) -> None
  | Pat_length { bound = length_bound; subject = _ }, Integer { value; _ } ->
      let holds =
        match length_bound with
        | Exactly length -> Exact.equal value (Exact.of_int length)
        | At_least length -> Exact.compare value (Exact.of_int length) >= 0
      in
      if holds then Some bound else None
  | Pat_length _, (Float _ | Bool _ | Char _ | Constructed _ | Object _) -> None
  | Pat_bits _, _ -> bits_left ()

and matches_all objects bound patterns values =
  List.fold_left2
    (fun bound pattern value ->
      Option.bind bound (fun bound -> matches objects bound pattern value))
    (Some bound) patterns values

(* [first_match objects ~passes rules values] is the index of the first rule
   [values] match whose guard, if it has one, [passes] (of the rule's
   index), and the values of its variables in the order they are
   written. *)
let first_match objects ~passes (rules : Core_ir.rule list) values =
  List.find_mapi
    (fun index (rule : Core_ir.rule) ->
      match matches_all objects [] rule.patterns values with
      | Some bound when Option.is_none rule.guard || passes index ->
          Some (index, List.rev_map snd bound)
      | Some _ | None -> None)
    rules

(* The rule a guard belongs to: the one its [pass] jumps to. *)
let guarded_rule (pass : Core_ir.tree) =
  match pass with
  | Jump { join; _ } -> join
  | Switch _ | Guard _ | Step _ -> Alcotest.fail "a guard that passes selects no rule"

let lookup env var =
  match List.find_opt (fun (v, _) -> Core_name.same_var v var) env with
  | Some (_, value) -> value
  | None -> Alcotest.fail ("unbound " ^ Core_name.var_text var)

let value env (operand : Core_ir.operand) =
  match operand with Var var -> lookup env var | Constant c -> c

(* The subjects of a match that are the length leaves of views: those
   some rule's pattern holds a length pattern for. *)
let length_leaves subjects (rules : Core_ir.rule list) =
  let rec is_length (pattern : Core_ir.pattern) =
    match pattern with
    | Pat_length _ -> true
    | Pat_bind { pattern; _ } -> is_length pattern
    | Pat_wildcard | Pat_constant _ | Pat_constructor _ -> false
    | Pat_bits _ -> bits_left ()
  in
  List.filteri
    (fun index _ ->
      List.exists
        (fun (rule : Core_ir.rule) -> is_length (List.nth rule.patterns index))
        rules)
    subjects
  |> List.filter_map (function Core_ir.Var var -> Some var | Constant _ -> None)

(* The pass's own two-way test of a view's length, where [guard] is one:
   a guard that gives nothing and whose test is one comparison, [=] or
   [>=], of a leaf for which [lengths] holds with an integer constant.
   It is [Some (leaf, passes)], [passes value] whether the length [value]
   passes the test.  Any other guard is a copy of a rule's guard. *)
let length_comparison lengths (guard : Core_ir.guard) =
  let compared (operation : Infix.operation) =
    match operation with
    | Equality Equal_to -> Some Exact.equal
    | Ordering Greater_or_equal ->
        Some (fun value length -> Exact.compare value length >= 0)
    | Equality Not_equal_to
    | Ordering (Less_than | Greater_than | Less_or_equal)
    | Arithmetic _ ->
        None
  in
  let leaf (operand : Core_ir.operand) =
    match operand with
    | Var var when lengths var -> Some var
    | Var _ | Constant _ -> None
  in
  let integer (operand : Core_ir.operand) =
    match operand with
    | Constant (Integer { value; _ }) -> Some value
    | Constant (Float _ | Bool _ | Char _ | Constructed _ | Object _) | Var _ ->
        None
  in
  let as_length_test operation left right =
    match (compared operation, leaf left, integer right) with
    | Some compared, Some leaf, Some length ->
        let passes (value : Core_ir.constant) =
          match value with
          | Integer { value; _ } -> compared value length
          | Float _ | Bool _ | Char _ | Constructed _ | Object _ ->
              Alcotest.fail "a length that is not an integer"
        in
        Some (leaf, passes)
    | (Some _ | None), (Some _ | None), (Some _ | None) -> None
  in
  let is_result matched (operand : Core_ir.operand) =
    match operand with
    | Var result -> Core_name.same_var matched result
    | Constant _ -> false
  in
  match guard with
  | {
   gives = [];
   test =
     {
       bindings = [ { defined = [ matched ]; computation; _ } ];
       result = [ result ];
     };
  }
    when is_result matched result -> (
      match computation with
      | Operation { operation; left; right; _ } ->
          as_length_test operation left right
      | Integer_operation _ | Convert _ | Fault _ | Call _ | Construct _
      | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _
      | Freeze _ | Read_element _ | Write_element _ | Length _ | Load_window _
      | Reverse_bytes _ | Match _ | Decide _ | Fn _ | Call_value _
      | Call_with_environment _ | Region_block _ ->
          None)
  | { gives = _; test = _ } -> None

(* [run objects ~lengths ~passes env tree] is the join point the tree
   jumps to and the values it passes: the pass's length test of a leaf
   for which [lengths] holds by its comparison, and a copy of the guard
   of rule [i] giving [passes i]. *)
let rec run objects ~lengths ~passes env (tree : Core_ir.tree) =
  let run = run objects ~lengths ~passes in
  match tree with
  | Guard { guard; pass; fail } -> (
      match length_comparison lengths guard with
      | Some (leaf, passes_test) ->
          run env (if passes_test (lookup env leaf) then pass else fail)
      | None -> run env (if passes (guarded_rule pass) then pass else fail))
  | Jump { join; arguments } -> (join, List.map (value env) arguments)
  | Step _ -> Alcotest.fail "a step, which no match of these programs makes"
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
  | Pat_length _ -> acc
  | Pat_bits _ -> bits_left ()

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
  | Ref _ | Array _ | Vector _ | Owner -> []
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
  let rec named (pattern : Core_ir.pattern) =
    match pattern with
    | Pat_length { bound = Exactly length | At_least length; subject } ->
        let unit = match subject with Bytes_view -> 8 | Bits_view -> 1 in
        [ length - unit; length; length + unit ]
    | Pat_bind { pattern; _ } -> named pattern
    | Pat_wildcard | Pat_constant _ | Pat_constructor _ -> []
    | Pat_bits _ -> bits_left ()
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
                  (* A leaf of a type no constant has, a view's owner, which
                     no pattern tests: any value stands for it. *)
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
  let attempt _ =
    let env, values = List.fold_left2 draw ([], []) subjects candidates in
    let values = List.rev values in
    let outcomes = Array.init (List.length rules) (fun _ -> Random.State.bool random) in
    let passes index = outcomes.(index) in
    let objects = program.Core_ir.objects in
    let join, passed = run objects ~lengths ~passes env tree in
    match first_match objects ~passes rules values with
    | Some (rule, bound)
      when Int.equal rule join && List.equal equal_constant bound passed ->
        false
    | Some _ | None -> true
  in
  List.exists attempt (List.init 200 Fun.id)

(* The counting tests of one decision: no path tests a variable twice
   unless the match names it as two subjects; a case reads only payload
   leaves its subtree uses; the tree jumps to every join point. *)
let rec tested_twice path (tree : Core_ir.tree) =
  match tree with
  | Guard { pass; fail; _ } -> tested_twice path pass || tested_twice path fail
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
  match tree with
  | Guard _ | Step _ ->
      (* What a guard's or a step's block reads is lowering's code, which this test
         does not walk: it is taken to use every leaf. *)
      true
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
  | Guard { pass; fail; _ } -> reads_unused pass || reads_unused fail
  | Step { next; _ } -> reads_unused next
  | Jump _ -> false
  | Switch { cases; default; _ } ->
      List.exists case_reads_unused cases
      || Option.fold ~none:false ~some:reads_unused default

let rec jumps acc (tree : Core_ir.tree) =
  match tree with
  | Guard { pass; fail; _ } -> jumps (jumps acc pass) fail
  | Step { next; _ } -> jumps acc next
  | Jump { join; _ } -> join :: acc
  | Switch { cases; default; _ } ->
      let acc =
        List.fold_left (fun acc case -> jumps acc (case_tree case)) acc cases
      in
      Option.fold ~none:acc ~some:(jumps acc) default

(* The guard copies of a tree, each with the rule it belongs to: every
   guard but a two-way test of one of [lengths]. *)
let rec guard_copies ~lengths acc (tree : Core_ir.tree) =
  let guard_copies = guard_copies ~lengths in
  match tree with
  | Guard { guard; pass; fail } ->
      let acc =
        match length_comparison lengths guard with
        | Some _ -> acc
        | None -> (guarded_rule pass, guard) :: acc
      in
      guard_copies (guard_copies acc pass) fail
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
   above. *)
let compare_programs (source : Core_ir.program) (compiled : Core_ir.program) =
  let problem = ref None in
  let report text = if Option.is_none !problem then problem := Some text in
  (* [~renamed]: [b] is a guard's copy, whose variables are new, so
     first-match selection over [a]'s names cannot be run on its trees. *)
  let rec block ~renamed (a : Core_ir.block) (b : Core_ir.block) =
    if List.compare_lengths a.bindings b.bindings <> 0 then
      report "a block's bindings changed"
    else List.iter2 (binding ~renamed) a.bindings b.bindings
  and binding ~renamed (a : Core_ir.binding) (b : Core_ir.binding) =
    match (a.computation, b.computation) with
    | Match { subjects; rules }, Decide { joins; tree } ->
        decision ~renamed subjects rules joins tree
    | _, Match _ -> report "a match is left"
    | Match _, (Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
    | Load_window _ | Reverse_bytes _ | Fn _ | Call_value _ | Call_with_environment _ | Region_block _) ->
        report "a match became another computation"
    | (Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
    | Load_window _ | Reverse_bytes _ | Fn _ | Call_value _ | Call_with_environment _ | Decide _ | Region_block _), _ -> ()
  and decision ~renamed subjects rules joins tree =
    (* In a guard's copy every variable is new and [subjects] names none
       of them, so there every guard shaped as the pass's length test is
       taken for one: a rule's guard of that shape inside the copy then
       escapes the comparison with its rule's guard. *)
    let lengths =
      if renamed then fun _ -> true
      else
        let lengths = length_leaves subjects rules in
        fun leaf -> List.exists (Core_name.same_var leaf) lengths
    in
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
        (guard_copies ~lengths [] tree);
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
      | Load_window _ | Reverse_bytes _ | Region_block _ -> sum)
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
      | Load_window _ | Reverse_bytes _ | Fn _ | Call_value _ | Call_with_environment _ | Region_block _ -> acc)
    acc block.bindings

let copies_in (program : Core_ir.program) =
  List.concat_map
    (fun (func : Core_ir.func) ->
      List.concat_map
        (guard_copies ~lengths:(fun _ -> false) [])
        (decisions_of [] func.body))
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
            | Load_window _ | Reverse_bytes _ | Fn _ | Call_value _ | Call_with_environment _ | Region_block _ ->
                None)
          func.body.bindings)
      p.functions
  in
  let constant (operand : Core_ir.operand) =
    match operand with
    | Constant c -> c
    | Var _ -> Alcotest.fail "a variable subject"
  in
  match (decision source, decision program) with
  | Some (`Match (subjects, rules)), Some (`Decide tree) ->
      let passes _ = true in
      Alcotest.(check (option int))
        "first match" (Some 1)
        (Option.map fst
           (first_match source.objects ~passes rules
              (List.map constant subjects)));
      Alcotest.(check int)
        "the tree" 1
        (fst (run source.objects ~lengths:(fun _ -> false) ~passes [] tree));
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
    | Load_window _ | Reverse_bytes _ | Region_block _ ->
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
  | Jump _ | Guard _ | Step _ -> tree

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
      | (Jump _ | Switch _ | Guard _ | Step _), _ ->
          Alcotest.fail "the sample's first case reads no field")

(* Bit patterns *)

(* The decision trees of [text]'s functions over a view, built with
   [choice], one for each, in program order. *)
let view_decisions ?choice text =
  let _, program = compiled_exn ?choice ~basis:true text in
  List.concat_map
    (fun (func : Core_ir.func) ->
      List.filter_map
        (fun (binding : Core_ir.binding) ->
          match binding.computation with
          | Decide { tree; _ } -> Some tree
          | Match _ | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
          | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
          | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
          | Load_window _ | Reverse_bytes _ | Region_block _ | Fn _ | Call_value _
          | Call_with_environment _ ->
              None)
        func.body.bindings)
    program.functions

let both_choices check =
  List.iter
    (fun choice -> check (view_decisions ~choice))
    [ Match_compile.Heuristic; Leftmost ]

(* A two-way test of a view's length: a guard that gives nothing. *)
let length_guard (tree : Core_ir.tree) =
  match tree with
  | Guard { guard = { gives = []; _ }; pass; fail } -> Some (pass, fail)
  | Guard _ | Jump _ | Switch _ | Step _ -> None

let jumps_to join (tree : Core_ir.tree) =
  match tree with
  | Jump { join = target; _ } -> Int.equal target join
  | Switch _ | Guard _ | Step _ -> false

let one_decision what = function
  | [ tree ] -> tree
  | [] | _ :: _ :: _ -> Alcotest.fail (what ^ ": not one decision")

(* The loop over a bytes value compares the length once on each path:
   where the first clause's comparison fails, the length is below 8 and
   a whole number of bytes, so it is 0 and the second clause matches. *)
let bytes_loop () =
  both_choices (fun decisions ->
      let tree =
        one_decision "the loop"
          (decisions
             "val frame = Bytes.buildHeap <<1:u8, 2:u8>>\n\
              fun count (b : bytes, n : int) =\n\
             \  case b of <<_:u8, rest:bytes>> => count (rest, n + 1) | <<>> => n\n\
              fun main () = count (frame, 0)\n")
      in
      match length_guard tree with
      | Some (pass, fail) when jumps_to 0 pass && jumps_to 1 fail -> ()
      | Some _ | None -> Alcotest.fail "the loop is not one comparison of its length")

(* Lengths decided by what several comparisons established: after the
   length is found to be neither 8 nor 16 nor at least 24, a bytes value
   can only be empty, so the last clause is taken without a test. *)
let lengths_add_up () =
  both_choices (fun decisions ->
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
        match (expected, length_guard tree) with
        | join :: rest, Some (pass, fail) when jumps_to join pass -> chain rest fail
        | [ last ], None when jumps_to last tree -> ()
        | ([] | _ :: _), (Some _ | None) ->
            Alcotest.fail "not one comparison for each of the first three clauses"
      in
      chain [ 0; 1; 2; 3 ] tree)

(* Over a bits value, a length below 8 is not yet 0: the second clause's
   length is compared, and its failure leaves the last clause. *)
let bits_lengths () =
  both_choices (fun decisions ->
      let compared_twice tree =
        match length_guard tree with
        | Some (pass, fail) when jumps_to 0 pass -> (
            match length_guard fail with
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
           (fun choice ->
             match compiled choice (checked_exn ~basis:true text) with
             | Error message -> QCheck2.Test.fail_report message
             | Ok (source, program) -> (
                 match compare_programs source program with
                 | None -> true
                 | Some problem ->
                     QCheck2.Test.fail_reportf "%s:\n%s" problem
                       (Core_print.program program)))
           [ Match_compile.Heuristic; Leftmost ]))

(* A rule's guard that reads the fields its body reads gives the body the
   offset it cut, and each copy of the guard gives its own: the jump
   where the copy passed passes what the copy gave. *)
let guard_gives_to_join () =
  both_choices (fun decisions ->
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
        | Guard _ | Jump _ | Switch _ | Step _ -> None
      in
      let passes_last given (tree : Core_ir.tree) =
        match tree with
        | Jump { join = 0; arguments } -> (
            match List.rev arguments with
            | Var last :: _ -> Core_name.same_var last given
            | Constant _ :: _ | [] -> false)
        | Jump _ | Switch _ | Guard _ | Step _ -> false
      in
      match Option.map (fun (pass, fail) -> (rule_guard pass, fail)) (length_guard tree) with
      | Some (Some (given, pass, fail), outer_fail)
        when passes_last given pass && jumps_to 1 fail && jumps_to 1 outer_fail ->
          ()
      | Some (Some _, _) | Some (None, _) | None ->
          Alcotest.fail "not a length test, then the rule's guard passing what it gave")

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
