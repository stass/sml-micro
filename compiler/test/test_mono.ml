(* Tests of monomorphization (Mono): the instances of small programs
   reached from their entries, listed exactly, each listing worked out by
   hand from the rules of monomorphization: one function instance for each
   distinct leaf instantiation, nested functions inside the instance of
   the function they are nested in, value instances of polymorphic local
   values, datatype instances in dependency order with their exemption,
   and nothing an entry does not reach, in the Basis or the program; the entries refused when
   they are not unit functions; the two bounds on a type and the cap on
   instances refused at their spans with their paths, each just past its
   bound and accepted at it; the refusals of what the core IR cannot hold
   yet; that lowering's questions find the settled instances and make
   none; and that the same program gives the same listing twice. *)

let parse_exn text =
  match Parse.program ~path:"test.sml" text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

(* A program as the elaboration stage leaves it: typed and match-checked,
   around the Basis, or around [basis] where a test gives one. *)
let checked_exn ?basis text =
  let closed =
    match basis with
    | None -> Basis_fixture.closed (parse_exn text)
    | Some basis -> Infer.program ~basis:(parse_exn basis) (parse_exn text)
  in
  match closed with
  | Error error -> Alcotest.fail (Type_error.describe error)
  | Ok closed -> (
      match Match_check.closed closed with
      | Ok checked -> checked
      | Error errors ->
          Alcotest.fail
            (String.concat "\n" (List.map Match_check.describe errors)))

let long_name text =
  match List.rev (String.split_on_char '.' text) with
  | name :: qualifiers -> { Ast.qualifiers = List.rev qualifiers; name }
  | [] -> Alcotest.fail "an empty name"

let settle ?basis ?(entries = [ "main" ]) text =
  let closed = checked_exn ?basis text in
  let written =
    match Write_back.program closed with
    | Ok written -> written
    | Error stopped -> Alcotest.fail (Eval.describe_stop stopped)
  in
  ( closed,
    Mono.program (fst (Core_name.program_names ())) written (List.map long_name entries) )

let settled_exn ?basis ?entries text =
  match settle ?basis ?entries text with
  | _, Ok t -> t
  | _, Error error -> Alcotest.fail (Mono.describe_error error)

let listing ?basis ?entries text =
  Mono.describe (settled_exn ?basis ?entries text)

let refusal ?basis text =
  match settle ?basis text with
  | _, Ok t -> Alcotest.fail ("accepted:\n" ^ Mono.describe t)
  | _, Error (Walk error) -> error
  | _, Error (Entry _ as error) -> Alcotest.fail (Mono.describe_error error)

let check_listing ?basis ?entries text expected =
  Alcotest.check Alcotest.string
    "listing"
    (String.concat "\n" expected ^ "\n")
    (listing ?basis ?entries text)

(* A refusal's message, with its path, and the line and column its span
   starts at. *)
let check_refusal ?basis text ~line ~column expected =
  let error = refusal ?basis text in
  Alcotest.(check string) "message" expected (Mono.describe_error (Walk error));
  Alcotest.(check (pair int int))
    "start" (line, column)
    (error.span.start.line, error.span.start.column)

(* Entries *)

let entries_refusal text entries =
  match settle ~entries text with
  | _, Ok _ -> Alcotest.fail "accepted the entries"
  | _, Error (Entry _ as error) -> Mono.describe_error error
  | _, Error (Walk _ as error) ->
      Alcotest.fail ("refused past the entries: " ^ Mono.describe_error error)

let entry_refusal text name = entries_refusal text [ name ]

(* An entry is found in the environment the program leaves, inside a
   structure too, and only a top-level unit function that quantifies no
   variable is one. *)
let entries () =
  let text =
    "structure S = struct fun start () = 1 end\n\
     fun f (x : int) = x\n\
     fun p () = []\n\
     fun g () = 0 and h x = (g (); x)\n\
     val v = if true then fn () => 1 else fn () => 2\n\
     val w = fn () => 1\n\
     datatype d = D\n\
     local fun hidden () = 2 in end\n"
  in
  check_listing text ~entries:[ "S.start" ] [ "function start.0 = start" ];
  check_listing text ~entries:[ "w" ] [ "function w.0 = w" ];
  let check name expected =
    Alcotest.(check string) name expected (entry_refusal text name)
  in
  check "nope" "the entry nope names no value";
  check "S.nope" "the entry S.nope names no value";
  check "T.start" "the entry T.start names no value";
  check "hidden" "the entry hidden names no value";
  check "f" "the entry f does not have a type unit -> t";
  Alcotest.check Alcotest.string
    "curried" "the entry c does not have a type unit -> t"
    (entry_refusal "fun c () (x : int) = x + 1\n" "c");
  check "p"
    "the entry p is polymorphic: an entry's fun group quantifies no type \
     variable";
  check "g"
    "the entry g is polymorphic: an entry's fun group quantifies no type \
     variable";
  check "v" "the entry v is not a function a top-level fun declares";
  check "D" "the entry D is not a function a top-level fun declares"

(* A bit pattern with a field that reads its input reaches
   monomorphization typed, and is refused as not compiled: an integer
   field bound, a literal, a size read from an earlier field. *)
let bit_pattern_refused () =
  List.iter
    (fun text ->
      Alcotest.(check string)
        text
        "a bit pattern field that reads its input (an integer field bound \
         or compared, a literal, a pin, or a size read from the input) is \
         not compiled yet; instantiation path: main.0 -> f.2 (used at \
         test.sml:2:22)"
        (Mono.describe_error (Walk (refusal text))))
    [ "fun f (s : bytes) = case s of <<x:u8, _:bytes>> => x | _ => \
       0w0\nfun main () = ignore f\n";
      "fun f (s : bytes) = case s of <<7:u8, _:bytes>> => 1 | _ => \
       0\nfun main () = ignore f\n";
      "fun f (s : bytes) = case s of <<n:u8, b:bytes(n), _:bytes>> => b | _ \
       => s\nfun main () = ignore f\n" ]

(* A build reaches monomorphization typed, and is refused as not compiled,
   also where its type is no bit string, and so is a value of the types of
   writing to an output block. *)
let build_refused () =
  Alcotest.(check string)
    "a build"
    "a build, a writer or a `Buffer.buildError` is not compiled yet; \
     instantiation path: main.0"
    (Mono.describe_error
       (Walk
          (refusal
             "fun f (w : Buffer.writer) = Buffer.buildInto (w, <<1:u8>>)\n\
              fun main () = ignore f\n")));
  Alcotest.(check string)
    "a buildError"
    "a build, a writer or a `Buffer.buildError` is not compiled yet; \
     instantiation path: main.0"
    (Mono.describe_error
       (Walk (refusal "fun main () = ignore Buffer.Full\n")));
  (* Also behind an abstract type. *)
  List.iter
    (fun text ->
      Alcotest.(check string)
        text
        "a build, a writer or a `Buffer.buildError` is not compiled yet; \
         instantiation path: main.0"
        (Mono.describe_error (Walk (refusal text))))
    [ "structure S :> sig type t val e : t option end = struct type t = \
       Buffer.writer val e = NONE end\nfun main () = ignore S.e\n";
      "structure S :> sig type t val x : t end = struct type t = \
       Buffer.buildError val x = Buffer.Full end\nfun main () = ignore S.x\n" ]

(* A parse form and its reason reach monomorphization typed, and are
   refused as not compiled. *)
let parse_refused () =
  List.iter
    (fun (text, path) ->
      Alcotest.(check string)
        text
        ("a parse form or a `Parse.failure` is not compiled yet; \
          instantiation path: " ^ path)
        (Mono.describe_error (Walk (refusal text))))
    [ ( "fun f (b : bytes) = parse b with <<x:u8>> of Done n => n | Need k \
         => k | Bad (_, i) => i\nfun main () = ignore f\n",
        "main.0 -> f.2 (used at test.sml:2:22)" );
      ("fun main () = ignore Parse.Length\n", "main.0");
      ( "structure S :> sig type t val x : t end = struct type t = \
         Parse.failure val x = Parse.Alignment end\nfun main () = ignore S.x\n",
        "main.0" ) ]

(* Every entry is checked before any walk: the first refused in the order
   given stops the build, even past an entry whose walk would refuse. *)
let entry_before_walk () =
  let text = "fun main () = \"s\"\nfun f (x : int) = x\n" in
  Alcotest.(check string)
    "the walk alone"
    "a string value is not compiled yet; instantiation path: main.0"
    (Mono.describe_error (Walk (refusal text)));
  Alcotest.(check string)
    "after a refused walk" "the entry nope names no value"
    (entries_refusal text [ "main"; "nope" ]);
  Alcotest.(check string)
    "first in order" "the entry f does not have a type unit -> t"
    (entries_refusal text [ "f"; "nope" ])

(* Only what an entry reaches has instances: an unused function, even one
   that would be refused, is neither walked nor refused; two entries are
   two roots, in the order given, and an entry named twice is one. *)
let reached_from_entries () =
  let text =
    "fun unused x = x\n\
     fun debug (s : string) = s\n\
     fun even (n : int) = if n = 0 then true else odd (n - 1)\n\
     and odd n = if n = 0 then false else even (n - 1)\n\
     local fun hidden (c : char) = c in fun shown () = hidden #\"a\" end\n\
     fun main () = even 4\n"
  in
  check_listing text
    [ "function main.0 = main"; "function even.1 = even"; "function odd.2 = odd" ];
  check_listing text ~entries:[ "shown"; "main"; "shown" ]
    [
      "function shown.0 = shown";
      "function main.1 = main";
      "function hidden.2 = hidden";
      "function even.3 = even";
      "function odd.4 = odd";
    ]

(* The Basis is reached by use like the program: a monomorphic Basis
   function the program does not use, even one Mono would refuse, has no
   instance, and a refusal inside the Basis names the program's use. *)
let basis_by_use () =
  let basis =
    "fun debug (s : string) = s\n\
     fun applied (x : int) = #1 (x, applied)\n\
     fun twice x = (x, x)\n"
  in
  check_listing ~basis "fun main () = twice 1\n"
    [ "function main.0 = main"; "function twice.1 = twice [int]" ];
  check_listing ~basis "fun main () = (1, applied 2)\n"
    [ "function main.0 = main"; "function applied.1 = applied" ];
  check_listing "fun main () = List.length [1, 2]\n"
    [
      "datatype list.0 = list [int]: nil | :: of int, list.0";
      "function main.0 = main";
      "function length.1 = length [int]";
      "function count.2 = count [int]";
    ]

(* Instantiation *)

let polymorphic_function () =
  check_listing
    "fun id x = x\n\
     fun main () = let val (a, b) = (1, true) in\n\
    \  (id a, id b, id (a, b), id {p = a, q = b}, id a, id (b, a)) end\n"
    [
      "function main.0 = main";
      "function id.1 = id [int]";
      "function id.2 = id [bool]";
      "function id.3 = id [int, bool]";
      "function id.4 = id [bool, int]";
    ]

(* A function used as a value takes the marks expected of it, but its
   instance is picked by its type arguments alone: uses at one type with
   different marks share an instance. *)
let instances_by_type () =
  check_listing
    "fun pair x = (x, x)\n\
     fun main () =\n\
    \  (fn (f : int ref -> int ref * int ref) => 0) pair\n\
    \  + (fn (f : local int ref -> local (int ref * int ref)) => 0) pair\n\
    \  + (fn (f : bool -> bool * bool) => 0) pair\n"
    [
      "function main.0 = main";
      "function pair.1 = pair [int ref]";
      "function pair.2 = pair [bool]";
    ]

(* A function nested in a polymorphic one has an instance inside each
   instance of it; a group's variable the use's type does not fix stands
   for unit. *)
let nested_and_unfixed () =
  check_listing
    "fun twice x = let fun both y = (x, y) in both x end\n\
     fun f () = 0 and g x = (f (); x)\n\
     fun main () = let val (a, b) = (1, true) in\n\
    \  (twice a, twice b, twice a, g a) end\n"
    [
      "function main.0 = main";
      "function twice.1 = twice [int]";
      "function twice.2 = twice [bool]";
      "function g.3 = g [int]";
      "function both.4 = both [int] in twice.1";
      "function both.5 = both [bool] in twice.2";
      "function f.6 = f []";
    ]

(* Three levels of nesting, and a nested function called from its
   sibling: the callee is inside the caller's enclosing instance. *)
let nested_siblings () =
  check_listing ~entries:[ "outer" ]
    "fun outer () =
      let val a = 1 fun middle b =
            let fun inner c = (a, b, c) fun next d = inner d in next b end
      in (middle true, middle #\"c\") end
"
    [
      "function outer.0 = outer";
      "function middle.1 = middle [bool] in outer.0";
      "function middle.2 = middle [char] in outer.0";
      "function next.3 = next [bool] in middle.1";
      "function next.4 = next [char] in middle.2";
      "function inner.5 = inner [bool] in middle.1";
      "function inner.6 = inner [char] in middle.2";
    ]

(* A parameterized datatype at two arguments, one nested in another and a
   recursive one: each instance after the instances its payloads name. *)
let datatype_order () =
  check_listing
    "datatype 'a box = Box of 'a\n\
     datatype 'a pair = Pair of 'a box * 'a box\n\
     fun main () =\n\
    \  (NONE : int pair option, NONE : bool box option, NONE : int list option)\n"
    [
      "datatype box.6 = box [int]: Box of int";
      "datatype pair.0 = pair [int]: Pair of box.6, box.6";
      "datatype option.1 = option [pair.0]: NONE | SOME of pair.0";
      "datatype box.2 = box [bool]: Box of bool";
      "datatype option.3 = option [box.2]: NONE | SOME of box.2";
      "datatype list.4 = list [int]: nil | :: of int, list.4";
      "datatype option.5 = option [list.4]: NONE | SOME of list.4";
      "function main.0 = main";
    ]

(* A float is a leaf as an integer is: f32 option and real option are two
   instances, each with its float leaf, and f64 names real. *)
let float_instances () =
  check_listing
    "fun main () = (NONE : f32 option, NONE : real option, NONE : f64 option)\n"
    [
      "datatype option.0 = option [f32]: NONE | SOME of f32";
      "datatype option.1 = option [real]: NONE | SOME of real";
      "function main.0 = main";
    ]

(* Each instance carries its declaration's exemption from boxing on a cycle,
   read before specialization: payloads that reach a datatype only through the
   declaration's own type parameters, through tuples and records, are exempt
   (option, result, w, a record wrapper); one naming a datatype is not,
   whatever its type arguments (list, nat, tagged around int, which names
   option). *)
let exemption () =
  let t =
    settled_exn
      "datatype 'a w = W of 'a * int * int\n\
       datatype 'a r = R of {first : 'a, count : int}\n\
       datatype 'a tagged = Tagged of 'a option * int\n\
       datatype nat = Zero | Succ of nat\n\
       datatype level = Low | High\n\
       fun main () =\n\
      \  (NONE : int list option, W (1, 2, 3), R {first = true, count = 1},\n\
      \   Tagged (NONE : bool option, 1), Zero, Low, (Ok 1 : (int, bool) result))\n"
  in
  let exempt =
    List.map
      (fun (declaration : Core_ir.datatype_declaration) ->
        ( Core_type.datatype_text declaration.declared
          |> String.split_on_char '.' |> List.hd,
          declaration.exempt ))
      (Mono.datatypes t)
  in
  List.iter
    (fun (name, expected) ->
      Alcotest.(check (list bool))
        name [ expected ]
        (List.sort_uniq Bool.compare
           (List.filter_map
              (fun (instance, flag) ->
                if String.equal instance name then Some flag else None)
              exempt)))
    [
      ("option", true);
      ("list", false);
      ("w", true);
      ("r", true);
      ("tagged", false);
      ("nat", false);
      ("level", true);
      ("result", true);
    ]

(* Instances made are exactly the distinct instantiations: the counting
   test of the compiler's costs.  Many uses at few instantiations, a record
   and a tuple of the same leaves, and the same datatype from many
   places. *)
let counting () =
  let uses = 40 in
  let calls =
    List.init uses (fun index ->
        match index mod 4 with
        | 0 -> "id a"
        | 1 -> "id [a]"
        | 2 -> "id (a, b)"
        | _ -> "id {x = a, y = b}")
  in
  let text =
    "fun id x = x\nfun main () = let val (a, b) = (1, true) in ("
    ^ String.concat ", " calls
    ^ ") end\n"
  in
  let t = settled_exn text in
  Alcotest.(check int) "function instances" 4 (List.length (Mono.functions t));
  Alcotest.(check int) "datatype instances" 1 (List.length (Mono.datatypes t))

let deterministic () =
  let text =
    "datatype 'a tree = Leaf | Node of 'a tree * 'a * 'a tree\n\
     fun size t = case t of Leaf => 0 | Node (l, _, r) => size l + 1 + size r\n\
     fun pick (x, y) = if size x < size y then x else y\n\
     fun main () =\n\
    \  let val a = Node (Leaf, 1, Leaf) val b = Node (Leaf, #\"c\", Leaf)\n\
    \      val c = Node (Leaf, (1, true), Leaf)\n\
    \  in (pick (a, a), pick (b, b), size c, [SOME a, NONE]) end\n"
  in
  let first = listing text in
  Alcotest.(check string) "same listing" first (listing text);
  check_listing text
    [
      "datatype tree.0 = tree [int]: Leaf | Node of tree.0, int, tree.0";
      "datatype tree.1 = tree [char]: Leaf | Node of tree.1, char, tree.1";
      "datatype tree.2 = tree [int, bool]: \
       Leaf | Node of tree.2, int, bool, tree.2";
      "datatype option.3 = option [tree.0]: NONE | SOME of tree.0";
      "datatype list.4 = list [option.3]: nil | :: of option.3, list.4";
      "function main.0 = main";
      "function pick.1 = pick [int]";
      "function pick.2 = pick [char]";
      "function size.3 = size [int, bool]";
      "function size.4 = size [int]";
      "function size.5 = size [char]";
    ]

(* Polymorphic local values *)

(* One value instance for each distinct instantiation the uses make, in
   the order of first use, inside the function instance its [val] stands
   in; none for a value no use reads; a value's definition walked at its
   instance makes the instances it uses. *)
let value_instances () =
  check_listing "fun main () = let val e = [] in 0 end\n"
    [ "function main.0 = main" ];
  check_listing "fun main () = let val e = [] in 1 :: e end\n"
    [
      "datatype list.0 = list [int]: nil | :: of int, list.0";
      "function main.0 = main";
      "value e [int] in main.0";
    ];
  check_listing
    "fun main () = let val e = [] in (1 :: e, true :: e, 2 :: e) end\n"
    [
      "datatype list.0 = list [int]: nil | :: of int, list.0";
      "datatype list.1 = list [bool]: nil | :: of bool, list.1";
      "function main.0 = main";
      "value e [int] in main.0";
      "value e [bool] in main.0";
    ];
  check_listing
    "fun wrap x =\n\
    \  let val p = (x, NONE) in (p, case #2 p of SOME b => b | NONE => true) end\n\
     fun main () = (#2 (wrap 1), #2 (wrap #\"c\"))\n"
    [
      "datatype option.0 = option []: NONE | SOME";
      "datatype option.1 = option [bool]: NONE | SOME of bool";
      "function main.0 = main";
      "function wrap.1 = wrap [int] []";
      "function wrap.2 = wrap [char] []";
      "value p [] in wrap.1";
      "value p [bool] in wrap.1";
      "value p [] in wrap.2";
      "value p [bool] in wrap.2";
    ]

(* A use inside a value instance's definition is settled at that
   instance: a known function used there, alone or through an alias, is
   made at the value's leaves, and a declaration nested in the definition
   is made inside each value instance, never shared between two. *)
let nested_in_values () =
  check_listing
    "fun id x = x\n\
     fun main () = let val f = id val g = f in (f 1, g 2.5) end\n"
    [
      "function main.0 = main";
      "function id.1 = id [int]";
      "function id.2 = id [real]";
      "value f [int] in main.0";
      "value g [real] in main.0";
      "value f [real] in main.0";
    ];
  check_listing
    "fun main () =\n\
    \  let val f = fn x => let fun ret () = x in ret () end\n\
    \  in (f 1, f true) end\n"
    [
      "function main.0 = main";
      "function ret.1 = ret in value f [int] in main.0";
      "function ret.2 = ret in value f [bool] in main.0";
      "value f [int] in main.0";
      "value f [bool] in main.0";
    ];
  check_listing
    "fun main () =\n\
    \  let val f = fn x => let val g = fn y => (x, y) in (g 1, g 2.5) end\n\
    \  in (f true, f 3) end\n"
    [
      "function main.0 = main";
      "value f [bool] in main.0";
      "value f [int] in main.0";
      "value g [int] in value f [bool] in main.0";
      "value g [real] in value f [bool] in main.0";
      "value g [int] in value f [int] in main.0";
      "value g [real] in value f [int] in main.0";
    ]

(* A use from code its [val] does not stand in would be a capture of
   each instance. *)
let captured_value () =
  check_refusal
    "fun main () = let val e = [] fun g (x : int) = x :: e in g 1 end\n"
    ~line:1 ~column:53
    "a polymorphic value used inside a nested function or loop its val does \
     not stand in is not compiled yet; instantiation path: main.0 -> g.1 \
     (used at test.sml:1:58)";
  check_refusal
    "fun main () = let val e = [] in\n\
    \  (while false do (case 1 :: e of _ => ()); 0) end\n"
    ~line:2 ~column:30
    "a polymorphic value used inside a nested function or loop its val does \
     not stand in is not compiled yet; instantiation path: main.0";
  check_listing
    "fun main () = (while false do let val e = [] in (case 1 :: e of _ => ()) \
     end; 0)\n"
    [
      "datatype list.0 = list [int]: nil | :: of int, list.0";
      "function main.0 = main";
      "value e [int] in main.0";
    ]

(* Bounds *)

let tuple_of_four name part =
  Printf.sprintf "type %s = %s * %s * %s * %s\n" name part part part part

(* t256 has 256 leaves; u1024 is a type of 1,365 nodes and no leaf. *)
let too_many_leaves = "this type has more than 256 leaves, the slots of a frame"

let wide_types =
  tuple_of_four "t4" "int"
  ^ tuple_of_four "t16" "t4"
  ^ tuple_of_four "t64" "t16"
  ^ tuple_of_four "t256" "t64"
  ^ tuple_of_four "u4" "unit"
  ^ tuple_of_four "u16" "u4"
  ^ tuple_of_four "u64" "u16" ^ tuple_of_four "u256" "u64"
  ^ tuple_of_four "u1024" "u256"

(* A value of a wide type written out: four of the next level down,
   [depth] levels deep, over [leaf]. *)
let rec wide_value leaf depth =
  if depth = 0 then leaf
  else
    "(" ^ String.concat ", " (List.init 4 (fun _ -> wide_value leaf (depth - 1)))
    ^ ")"

let t256_value = wide_value "1" 4

let u1024_value = wide_value "()" 5

(* [main], at line 10, binds [definition] to a variable of type [ty]. *)
let binding ty definition =
  wide_types
  ^ Printf.sprintf "fun main () = let val x : %s = %s in 0 end\n" ty definition

let leaves_bound () =
  ignore (listing (binding "t256" t256_value));
  check_refusal
    (binding "t256 * bool" ("(" ^ t256_value ^ ", true)"))
    ~line:10 ~column:41
    (too_many_leaves ^ "; instantiation path: main.0")

let nodes_bound () =
  let three = String.concat ", " (List.init 3 (fun _ -> u1024_value)) in
  ignore (listing (binding "u1024 * u1024 * u1024" ("(" ^ three ^ ")")));
  check_refusal
    (binding "u1024 * u1024 * u1024 * u1024"
       ("(" ^ three ^ ", " ^ u1024_value ^ ")"))
    ~line:10 ~column:59
    "this type has more than 4096 nodes; instantiation path: main.0"

(* A datatype argument is a type of its own: its leaves are bounded
   although the datatype is one leaf. *)
let argument_bound () =
  check_refusal
    (wide_types
    ^ "datatype 'a phantom = P\n\
       fun main () = (P : (t256 * int) phantom; 0)\n")
    ~line:11 ~column:16
    (too_many_leaves ^ "; instantiation path: main.0")

(* A type variable counts a node for each leaf it stands for: 17 lists
   of a 256-leaf type are 4,370 nodes, although each list is one leaf. *)
let variable_nodes () =
  let lists = String.concat ", " (List.init 17 (fun _ -> "[x]")) in
  check_refusal
    (wide_types
    ^ "fun f x = let val p = (" ^ lists ^ ") in 0 end\n\
       fun main () = f " ^ t256_value ^ "\n")
    ~line:10 ~column:23
    "this type has more than 4096 nodes; instantiation path: main.0 -> f.1 \
     (used at test.sml:11:15)"

(* A chain of functions [f0] to [f20], each using the one before once, at
   a function type holding its own type twice: one instance each, and the
   instance k links below [f20] takes one function-type leaf of
   2^(k+1) - 1 nodes.  The use in the instance whose argument has 2,047
   nodes is at a type of 4,099, so the chain stops there, eleven links
   down, before any larger type is built, compared or printed.  An
   accepted chain fails without printing [Mono.describe], whose listing
   would be as large. *)
let function_leaf_nodes () =
  let link k = Printf.sprintf "fun f%d x = f%d (fn () => (x, x))\n" k (k - 1) in
  let text =
    "fun f0 x = 0\n"
    ^ String.concat "" (List.init 20 (fun k -> link (k + 1)))
    ^ "fun main () = f20 1\n"
  in
  match settle text with
  | _, Ok _ -> Alcotest.fail "the chain was accepted"
  | _, Error (Entry _ as error) -> Alcotest.fail (Mono.describe_error error)
  | _, Error (Walk ({ reason; path; span } as error)) -> (
      match reason with
      | Too_many_nodes ->
          Alcotest.(check (list string))
            "path"
            ("main.0"
            :: List.init 11 (fun k -> Printf.sprintf "f%d.%d" (20 - k) (k + 1))
            )
            (List.map (fun (step : Mono.step) -> step.instance) path);
          Alcotest.(check (pair int int))
            "at the use in f10" (11, 13)
            (span.start.line, span.start.column)
      | Too_many_leaves | Too_many_instances _ | Too_many_constants
      | Object_too_large _ | Unsupported _ ->
          Alcotest.fail (Mono.describe_error (Walk error)))

(* A chain of functions [f0] to [f12], each using the one before at two
   types made from its own, [wrap "x, 0"] and [wrap "x, true"]: [f12] has
   one instance, [f11] two, and [f1] 2,048. *)
let doubling_chain wrap =
  let link k =
    Printf.sprintf "fun f%d x = f%d %s + f%d %s\n" k (k - 1) (wrap "x, 0")
      (k - 1) (wrap "x, true")
  in
  "fun f0 x = 0\n"
  ^ String.concat "" (List.init 12 (fun k -> link (k + 1)))
  ^ "fun main () = f12 1\n"

let check_path_start (path : Mono.step list) =
  match path with
  | first :: second :: _ ->
      Alcotest.(check string) "entry" "main.0" first.instance;
      Alcotest.(check bool)
        "entry unused" true (Option.is_none first.reached_at);
      Alcotest.(check string) "first callee" "f12.1" second.instance
  | [] | [ _ ] -> Alcotest.fail "a path of two steps or more"

(* [main] and [f12] to [f1] are 4,096 instances, so the first instance of
   [f0] is past the cap. *)
let instance_cap () =
  let error = refusal (doubling_chain (Printf.sprintf "(%s)")) in
  match error.reason with
  | Too_many_instances { datatypes; functions; values; most } ->
      Alcotest.(check (list int))
        "counts" [ 0; 4_096; 0 ] [ datatypes; functions; values ];
      Alcotest.(check (list (pair string int)))
        "most"
        [
          ("f1 (test.sml:2:5)", 2_048);
          ("f2 (test.sml:3:5)", 1_024);
          ("f3 (test.sml:4:5)", 512);
        ]
        most;
      Alcotest.(check int) "path length" 14 (List.length error.path);
      check_path_start error.path;
      Alcotest.(check (pair int int))
        "at the use in f1" (2, 12)
        (error.span.start.line, error.span.start.column)
  | Too_many_leaves | Too_many_nodes | Too_many_constants | Object_too_large _
  | Unsupported _ ->
      Alcotest.fail (Mono.describe_error (Walk error))

(* A regular datatype multiplies instances too: each
   constructor of [t] uses it with one of its 12 parameters replaced by
   [unit], so its use at [int]s reaches each choice of the parameters that
   are [unit], 2^12 = 4,096 instances; with [main], the last is past the
   cap. *)
let regular_datatype_cap () =
  let parameters = List.init 12 (Printf.sprintf "'a%d") in
  let arguments k =
    String.concat ", "
      (List.mapi
         (fun index parameter -> if index = k then "unit" else parameter)
         parameters)
  in
  let constructor k = Printf.sprintf " | C%d of (%s) t" k (arguments k) in
  let text =
    Printf.sprintf "datatype (%s) t = E%s\nfun main () = (E : (%s) t)\n"
      (String.concat ", " parameters)
      (String.concat "" (List.init 12 constructor))
      (String.concat ", " (List.init 12 (fun _ -> "int")))
  in
  let error = refusal text in
  match error.reason with
  | Too_many_instances { datatypes; functions; values; most } ->
      Alcotest.(check (list int))
        "counts" [ 4_095; 1; 0 ] [ datatypes; functions; values ];
      Alcotest.(check (list (pair string int)))
        "most"
        [ ("t (test.sml:1:1)", 4_095); ("main (test.sml:2:5)", 1) ]
        most;
      Alcotest.(check (pair int int))
        "at the declaration" (1, 1)
        (error.span.start.line, error.span.start.column)
  | Too_many_leaves | Too_many_nodes | Too_many_constants | Object_too_large _
  | Unsupported _ ->
      Alcotest.fail (Mono.describe_error (Walk error))

(* A built-in datatype counts as one declaration, named as built in: each
   use here makes a list instance besides the function instance.  [main]
   and [f12] to [f2] are 2,048 function instances and [f1]'s first one
   more; the lists they pass are 2,047, so the next instance is past the
   cap. *)
let cap_names_declarations () =
  let error = refusal (doubling_chain (Printf.sprintf "[(%s)]")) in
  match error.reason with
  | Too_many_instances { datatypes; functions; values; most } ->
      Alcotest.(check (list int))
        "counts" [ 2_047; 2_049; 0 ] [ datatypes; functions; values ];
      Alcotest.(check (list string))
        "most"
        [ "list (built in)"; "f2 (test.sml:3:5)"; "f3 (test.sml:4:5)" ]
        (List.map fst most)
  | Too_many_leaves | Too_many_nodes | Too_many_constants | Object_too_large _
  | Unsupported _ ->
      Alcotest.fail (Mono.describe_error (Walk error))

(* Not yet compiled *)

let unsupported () =
  (* A [fun], a constructor and a primitive used as a value are uses: the
     function's instance is made as for a call. *)
  check_listing "fun inc y = y + 1\nfun main () = (inc; 1)\n"
    [ "function main.0 = main"; "function inc.1 = inc" ];
  check_listing "fun add x y = x + y\nfun main () = (add 1; 1)\n"
    [ "function main.0 = main"; "function add.1 = add" ];
  ignore (settled_exn "fun main () = (SOME; (op + : int * int -> int); 1)\n");
  (* A [fn], and a call through a function value, are walked. *)
  ignore (settled_exn "fun main () = (fn y => y + 1) 1\n");
  ignore (settled_exn "fun add x = fn y => x + y\nfun main () = add 1 2\n");
  (* The body of a [fn] is code of its own, as a nested function is. *)
  check_refusal "fun main () = let val id = fn x => x in (fn y => id y) 1 end\n"
    ~line:1 ~column:50
    "a polymorphic value used inside a nested function or loop its val \
     does not stand in is not compiled yet; instantiation path: main.0";
  check_refusal "fun any () = any ()\nfun main () = (any () : string)\n" ~line:2
    ~column:16
    "a string value is not compiled yet; instantiation path: main.0"

(* A type whose boxed representation would exceed 256 payload words is
   rejected at compile time, at the datatype's
   declaration; 256 words are within the limit.  Each [u64] is two words,
   so the frame's limit on leaves is not what refuses. *)
let wide_datatype count =
  Printf.sprintf
    "datatype big = Small | Big of %s\n\
     fun any () = any ()\n\
     fun pick (b : big) = 1\n\
     fun main () = pick (any ())\n"
    (String.concat " * " (List.init count (fun _ -> "u64")))

let object_too_large () =
  ignore (settled_exn (wide_datatype 128));
  check_refusal (wide_datatype 129) ~line:1 ~column:1
    "the constructor Big of this datatype needs an object of 258 payload \
     words, more than the 256 a boxed datatype's object may hold; \
     instantiation path: big.0"

(* A top-level value the evaluator computed with a function inside data
   settles, and lowering refuses its constant; a value computed through
   such data holds no function. *)
let function_in_value () =
  ignore (settled_exn "val p = (fn x => x + 1, 1)\nfun main () = #2 p\n");
  ignore
    (settled_exn
       "datatype f = F of int -> int\nval v = F (fn x => x)\n\
        fun main () = case v of F _ => 1\n");
  ignore
    (settled_exn
       "val h = (fn x => x + 1) o (fn x => x * 2)\nfun main () = h 3\n");
  ignore (settled_exn "val v = ((fn x => x + 1) o (fn x => x * 2)) 3\n\
                       fun main () = v\n")

(* A top-level value whose value is a top-level [fun] is that function
   wherever it is used: applied, it
   is a call of the function, at the type of the use, through any chain
   of such values and across structures, the Basis's [not] among them;
   as a value, it is the function used as a value.  A partial
   application is no such value. *)
let alias_of_function () =
  check_listing "fun inc x = x + 1\nval f = inc\nfun main () = f 1\n"
    [ "function main.0 = main"; "function inc.1 = inc" ];
  check_listing
    "fun id x = x\nval a = id\nval b : int -> int = a\n\
     fun main () = (b 1, a true)\n"
    [
      "function main.0 = main";
      "function id.1 = id [int]";
      "function id.2 = id [bool]";
    ];
  check_listing
    "structure S = struct fun twice x = 2 * x end\nval t = S.twice\n\
     fun main () = t 3\n"
    [ "function main.0 = main"; "function twice.1 = twice" ];
  check_listing "fun main () = not true\n"
    [ "function main.0 = main"; "function not.1 = not" ];
  check_listing "local fun g x = x + 1 in val f = g end\nfun main () = f 1\n"
    [ "function main.0 = main"; "function g.1 = g" ];
  check_listing
    "val rec g = fn x => x + 1\nval f = g\nfun main () = f 1\n"
    [ "function main.0 = main"; "function g.1 = g" ];
  check_listing "fun inc x = x + 1\nval f = inc\nfun main () = (f; 1)\n"
    [ "function main.0 = main"; "function inc.1 = inc" ];
  (* A closure the evaluator computed is a value Mono spreads; lowering
     refuses its constant. *)
  ignore (settled_exn "fun add x y = x + y\nval f = add 1\nfun main () = f 2\n");
  (* An alias in a [local]'s hidden part is written back as a visible one
     is. *)
  check_listing
    "fun inc x = x + 1\nlocal val h = inc in fun main () = h 1 end\n"
    [ "function main.0 = main"; "function inc.1 = inc" ]

(* Lowering's questions *)

let main_instance t =
  match Mono.functions t with
  | main :: _ -> main
  | [] -> Alcotest.fail "no instance"

let main_body (instance : Mono.instance) =
  match (Mono.binding instance).clauses with
  | [ clause ] -> clause.desc.clause_body
  | [] | _ :: _ :: _ -> Alcotest.fail "main has one clause"

(* [callee] and [leaves] find what the collection settled. *)
let lookups () =
  let t = settled_exn "fun id x = x\nfun main () = (id true, id 1)\n" in
  let main = main_instance t in
  let body = main_body main in
  let call (exp : Typed_tree.exp) =
    match exp.desc with
    | Apply { func = { desc = Var var; ty; span }; _ } ->
        let callee = Mono.callee t (Mono.function_place main) span var ty in
        Core_name.func_text (Mono.func callee)
    | Apply _ | Tuple _ | Literal _ | Var _ | Con _ | Operation _
    | Select _
    | Record _ | Sequence _ | List _ | Let _ | Andalso _ | Orelse _ | If _
    | While _ | Case _ | Fn _ | Region_block _ | At _ | Build _ | Parse _ ->
        Alcotest.fail "a call"
  in
  (match body.desc with
  | Tuple [ first; second ] ->
      Alcotest.(check (list string))
        "callees" [ "id.1"; "id.2" ] [ call first; call second ]
  | Tuple _ | Apply _ | Literal _ | Var _ | Con _ | Operation _
  | Select _
  | Record _ | Sequence _ | List _ | Let _ | Andalso _ | Orelse _ | If _
  | While _ | Case _ | Fn _ | Region_block _ | At _ | Build _ | Parse _ ->
      Alcotest.fail "a pair");
  Alcotest.(check (list string))
    "leaves" [ "bool"; "int" ]
    (List.map Core_type.text
       (Mono.leaves t (Mono.function_place main) body.span body.ty))

(* A question about a type the collection did not settle is an internal
   error, never a new instance. *)
let lookups_make_nothing () =
  let t = settled_exn "fun main () = 1\n" in
  let main = main_instance t in
  let span = (main_body main).span in
  match
    Mono.leaves t (Mono.function_place main) span (Initial.list Initial.int)
  with
  | _ -> Alcotest.fail "made an instance"
  | exception Internal_error.Stop _ ->
      Alcotest.(check int) "no datatype" 0 (List.length (Mono.datatypes t))

let () =
  Alcotest.run "mono"
    [
      ( "entries",
        [
          Alcotest.test_case "entries" `Quick entries;
          Alcotest.test_case "entry before walk" `Quick entry_before_walk;
          Alcotest.test_case "bit pattern refused" `Quick bit_pattern_refused;
          Alcotest.test_case "build refused" `Quick build_refused;
          Alcotest.test_case "parse refused" `Quick parse_refused;
          Alcotest.test_case "reached from entries" `Quick reached_from_entries;
          Alcotest.test_case "basis by use" `Quick basis_by_use;
        ] );
      ( "instances",
        [
          Alcotest.test_case "polymorphic function" `Quick polymorphic_function;
          Alcotest.test_case "instances by type" `Quick instances_by_type;
          Alcotest.test_case "nested and unfixed" `Quick nested_and_unfixed;
          Alcotest.test_case "nested siblings" `Quick nested_siblings;
          Alcotest.test_case "datatype order" `Quick datatype_order;
          Alcotest.test_case "float instances" `Quick float_instances;
          Alcotest.test_case "exemption" `Quick exemption;
          Alcotest.test_case "counting" `Quick counting;
          Alcotest.test_case "deterministic" `Quick deterministic;
          Alcotest.test_case "value instances" `Quick value_instances;
        ] );
      ( "refusals",
        [
          Alcotest.test_case "leaves bound" `Quick leaves_bound;
          Alcotest.test_case "nodes bound" `Quick nodes_bound;
          Alcotest.test_case "argument bound" `Quick argument_bound;
          Alcotest.test_case "instance cap" `Quick instance_cap;
          Alcotest.test_case "regular datatype cap" `Quick
            regular_datatype_cap;
          Alcotest.test_case "cap names declarations" `Quick
            cap_names_declarations;
          Alcotest.test_case "unsupported" `Quick unsupported;
          Alcotest.test_case "object too large" `Quick object_too_large;
          Alcotest.test_case "function in a value" `Quick function_in_value;
          Alcotest.test_case "alias of a function" `Quick alias_of_function;
          Alcotest.test_case "nested in values" `Quick nested_in_values;
          Alcotest.test_case "captured value" `Quick captured_value;
          Alcotest.test_case "variable nodes" `Quick variable_nodes;
          Alcotest.test_case "function leaf nodes" `Quick function_leaf_nodes;
        ] );
      ( "lookups",
        [
          Alcotest.test_case "found" `Quick lookups;
          Alcotest.test_case "make nothing" `Quick lookups_make_nothing;
        ] );
    ]
