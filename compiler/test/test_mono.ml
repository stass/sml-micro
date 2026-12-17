(* Tests of monomorphization (Mono): the instances of small programs,
   listed exactly, each listing worked out by hand from design 8,
   "Monomorphization": one function instance for each distinct leaf
   instantiation, nested functions inside the instance of the function
   they are nested in, datatype instances in dependency order; the two
   bounds on a type and the cap on instances refused at their spans, each
   just past its bound and accepted at it; the refusals of what the core
   IR cannot hold yet; that lowering's questions find the settled
   instances and make none; and that the same program gives the same
   listing twice. *)

let parse_exn text =
  match Parse.program text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

(* A program as the elaboration stage leaves it: typed and match-checked. *)
let checked_exn text =
  let typed =
    match Infer.program (parse_exn text) with
    | Ok typed -> typed
    | Error error -> Alcotest.fail (Type_error.describe error)
  in
  match Match_check.program typed with
  | Ok () -> typed
  | Error error -> Alcotest.fail (Match_check.describe error)

let settled_exn text =
  let typed = checked_exn text in
  match Mono.program (Core_name.supply ()) typed with
  | Ok t -> (typed, t)
  | Error error -> Alcotest.fail (Mono.describe_error error)

let listing text = Mono.describe (snd (settled_exn text))

let refusal text =
  match Mono.program (Core_name.supply ()) (checked_exn text) with
  | Ok t -> Alcotest.fail ("accepted:\n" ^ Mono.describe t)
  | Error error -> error

let check_listing text expected =
  Alcotest.(check string)
    "listing"
    (String.concat "\n" expected ^ "\n")
    (listing text)

(* A refusal's message and the line and column its span starts at. *)
let check_refusal text ~line ~column expected =
  let error = refusal text in
  Alcotest.(check string) "message" expected (Mono.describe_error error);
  Alcotest.(check (pair int int))
    "start" (line, column)
    (error.span.start.line, error.span.start.column)

(* Instantiation *)

let polymorphic_function () =
  check_listing
    "fun id x = x\n\
     fun main (a : int, b : bool) =\n\
    \  (id a, id b, id (a, b), id {p = a, q = b}, id a, id (b, a))\n"
    [
      "function main.0 = main";
      "function id.1 = id [int]";
      "function id.2 = id [bool]";
      "function id.3 = id [int, bool]";
      "function id.4 = id [bool, int]";
    ]

(* A function nested in a polymorphic one has an instance inside each
   instance of it; a group's variable the use's type does not fix stands
   for unit. *)
let nested_and_unfixed () =
  check_listing
    "fun twice x = let fun both y = (x, y) in both x end\n\
     fun f () = 0 and g x = (f (); x)\n\
     fun main (a : int, b : bool) = (twice a, twice b, twice a, g a)\n"
    [
      "function main.0 = main";
      "function twice.1 = twice [int]";
      "function twice.2 = twice [bool]";
      "function g.3 = g [int]";
      "function both.4 = both [int] in twice.1";
      "function both.5 = both [bool] in twice.2";
      "function f.6 = f []";
    ]

(* Monomorphic top-level functions are roots, in declaration order, used
   or not; a polymorphic one nothing uses has no instance. *)
(* Three levels of nesting, and a nested function called from its
   sibling: the callee is inside the caller's enclosing instance. *)
let nested_siblings () =
  check_listing
    "fun outer (a : int) =
      let fun middle b =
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

let roots () =
  check_listing
    "fun unused x = x\n\
     fun even (n : int) = if n = 0 then true else odd (n - 1)\n\
     and odd n = if n = 0 then false else even (n - 1)\n\
     local fun hidden (c : char) = c in fun shown () = hidden #\"a\" end\n"
    [
      "function even.0 = even";
      "function odd.1 = odd";
      "function hidden.2 = hidden";
      "function shown.3 = shown";
    ]

(* A parameterized datatype at two arguments, one nested in another and a
   recursive one: each instance after the instances its payloads name. *)
let datatype_order () =
  check_listing
    "datatype 'a box = Box of 'a\n\
     datatype 'a pair = Pair of 'a box * 'a box\n\
     fun main (p : int pair, b : bool box, l : int list) = (p, b, l)\n"
    [
      "datatype box.3 = box [int]: Box of int";
      "datatype pair.0 = pair [int]: Pair of box.3, box.3";
      "datatype box.1 = box [bool]: Box of bool";
      "datatype list.2 = list [int]: nil | :: of int, list.2";
      "function main.0 = main";
    ]

(* Instances made are exactly the distinct instantiations: the counting
   test of design 8's costs.  Many uses at few instantiations, a record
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
    "fun id x = x\nfun main (a : int, b : bool) = ("
    ^ String.concat ", " calls
    ^ ")\n"
  in
  let _, t = settled_exn text in
  Alcotest.(check int) "function instances" 4 (List.length (Mono.functions t));
  Alcotest.(check int) "datatype instances" 1 (List.length (Mono.datatypes t))

let deterministic () =
  let text =
    "datatype 'a tree = Leaf | Node of 'a tree * 'a * 'a tree\n\
     fun size t = case t of Leaf => 0 | Node (l, _, r) => size l + 1 + size r\n\
     fun pick (x, y) = if size x < size y then x else y\n\
     fun main (a : int tree, b : char tree, c : (int * bool) tree) =\n\
    \  (pick (a, a), pick (b, b), size c, [SOME a, NONE])\n"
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

let leaves_bound () =
  ignore (listing (wide_types ^ "fun main (x : t256) = 0\n"));
  check_refusal
    (wide_types ^ "fun main (x : t256 * bool) = 0\n")
    ~line:10 ~column:11 too_many_leaves

let nodes_bound () =
  ignore (listing (wide_types ^ "fun main (x : u1024 * u1024 * u1024) = 0\n"));
  check_refusal
    (wide_types ^ "fun main (x : u1024 * u1024 * u1024 * u1024) = 0\n")
    ~line:10 ~column:11 "this type has more than 4096 nodes"

(* A datatype argument is a type of its own: its leaves are bounded
   although the datatype is one leaf. *)
let argument_bound () =
  check_refusal
    (wide_types
    ^ "datatype 'a phantom = P\n\
       fun main (x : (t256 * int) phantom) = 0\n")
    ~line:11 ~column:11 too_many_leaves

(* A nested datatype makes a new instance from each, with no function. *)
let check_path_start (path : Mono.step list) =
  match path with
  | first :: second :: _ ->
      Alcotest.(check string) "root" "main.0" first.instance;
      Alcotest.(check bool)
        "root unused" true (Option.is_none first.reached_at);
      Alcotest.(check string) "first datatype" "t.0" second.instance
  | [] | [ _ ] -> Alcotest.fail "a path of two steps or more"

(* A type variable counts a node for each leaf it stands for: 17 lists
   of a 256-leaf type are 4,370 nodes, although each list is one leaf. *)
let variable_nodes () =
  let lists = String.concat ", " (List.init 17 (fun _ -> "[x]")) in
  check_refusal
    (wide_types
    ^ "fun f x = let val p = (" ^ lists ^ ") in 0 end
       fun main (y : t256) = f y
")
    ~line:10 ~column:23 "this type has more than 4096 nodes"

let instance_cap () =
  let error =
    refusal
      "datatype 'a t = L of 'a | N of 'a t t\nfun main (x : int t) = 0\n"
  in
  match error.reason with
  | Too_many_instances path ->
      Alcotest.(check int)
        "path length" (Mono.max_instances + 1) (List.length path);
      check_path_start path;
      Alcotest.(check (pair int int))
        "at the declaration" (1, 1)
        (error.span.start.line, error.span.start.column)
  | Too_many_leaves | Too_many_nodes | Unsupported _ ->
      Alcotest.fail (Mono.describe_error error)

(* Not yet compiled *)

let unsupported () =
  check_refusal "fun main (x : int) = (fn y => y + 1) x\n" ~line:1 ~column:23
    "a function value is not compiled yet";
  check_refusal "fun main (x : real) = x\n" ~line:1 ~column:11
    "a float value is not compiled yet";
  check_refusal "fun main (x : string) = x\n" ~line:1 ~column:11
    "a string or ref value is not compiled yet";
  check_refusal
    "fun main (x : int) = let val e = [] in (x :: e, true :: e) end\n"
    ~line:1 ~column:26
    "a polymorphic value bound by a val inside a function is not compiled yet";
  check_refusal "fun main (a : int list) = a @ a\n" ~line:1 ~column:27
    "a call of a Basis function is not compiled yet"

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
  let _, t =
    settled_exn "fun id x = x\nfun main (a : int, b : bool) = (id b, id a)\n"
  in
  let main = main_instance t in
  let body = main_body main in
  let call (exp : Typed_tree.exp) =
    match exp.desc with
    | Apply { func = { desc = Var var; ty; span }; _ } ->
        Core_name.func_text (Mono.func (Mono.callee t main span var ty))
    | Apply _ | Tuple _ | Literal _ | Var _ | Con _ | Operation _
    | Basis_function _ | Select _
    | Record _ | Sequence _ | List _ | Let _ | Andalso _ | Orelse _ | If _
    | While _ | Case _ | Fn _ ->
        Alcotest.fail "a call"
  in
  (match body.desc with
  | Tuple [ first; second ] ->
      Alcotest.(check (list string))
        "callees" [ "id.1"; "id.2" ] [ call first; call second ]
  | Tuple _ | Apply _ | Literal _ | Var _ | Con _ | Operation _
  | Basis_function _ | Select _
  | Record _ | Sequence _ | List _ | Let _ | Andalso _ | Orelse _ | If _
  | While _ | Case _ | Fn _ ->
      Alcotest.fail "a pair");
  Alcotest.(check (list string))
    "leaves" [ "bool"; "int" ]
    (List.map Core_type.text (Mono.leaves t main body.span body.ty))

(* A question about a type the collection did not settle is an internal
   error, never a new instance. *)
let lookups_make_nothing () =
  let _, t = settled_exn "fun main (a : int) = a\n" in
  let main = main_instance t in
  let span = (main_body main).span in
  match Mono.leaves t main span (Initial.list Initial.int) with
  | _ -> Alcotest.fail "made an instance"
  | exception Internal_error.Stop _ ->
      Alcotest.(check int) "no datatype" 0 (List.length (Mono.datatypes t))

let () =
  Alcotest.run "mono"
    [
      ( "instances",
        [
          Alcotest.test_case "polymorphic function" `Quick polymorphic_function;
          Alcotest.test_case "nested and unfixed" `Quick nested_and_unfixed;
          Alcotest.test_case "nested siblings" `Quick nested_siblings;
          Alcotest.test_case "roots" `Quick roots;
          Alcotest.test_case "datatype order" `Quick datatype_order;
          Alcotest.test_case "counting" `Quick counting;
          Alcotest.test_case "deterministic" `Quick deterministic;
        ] );
      ( "refusals",
        [
          Alcotest.test_case "leaves bound" `Quick leaves_bound;
          Alcotest.test_case "nodes bound" `Quick nodes_bound;
          Alcotest.test_case "argument bound" `Quick argument_bound;
          Alcotest.test_case "instance cap" `Quick instance_cap;
          Alcotest.test_case "unsupported" `Quick unsupported;
          Alcotest.test_case "variable nodes" `Quick variable_nodes;
        ] );
      ( "lookups",
        [
          Alcotest.test_case "found" `Quick lookups;
          Alcotest.test_case "make nothing" `Quick lookups_make_nothing;
        ] );
    ]
