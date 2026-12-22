(* Tests of the typing library: the types inferred for the binders of
   small programs, each derived by hand from the rules of SMLMicro (SML's
   Hindley-Milner with the value restriction, monomorphic recursion inside
   a group, fixed operator meanings, the scalar rule for `=`); the exact
   diagnostic of every type error and refusal; the bounds on type depth
   and work; the shape of the typed tree for operators; and a property
   that typing answers every generated tree, twice the same. *)

let parse_exn text =
  match Parse.program ~path:"test.sml" text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

(* The program's own declarations, typed after the Basis. *)
let typed_exn text =
  match Basis_fixture.infer (parse_exn text) with
  | Ok typed -> Basis_fixture.program_part typed
  | Error error -> Alcotest.fail (Type_error.describe error)

let describe_one ty =
  match Types.describe [ ty ] with
  | [ described ] -> described
  | _ -> Alcotest.fail "describe answered the wrong count"

(* The type of every binder a top-level declaration adds, in source order:
   a [val]'s whole pattern, each function of a [fun] group, and both parts
   of a [local]. *)
let rec binder_types (dec : Typed_tree.dec) =
  match dec.desc with
  | Val bindings ->
      List.map
        (fun ({ pattern; _ } : Typed_tree.val_binding) ->
          describe_one pattern.ty)
        bindings
  | Fun { functions; _ } ->
      List.map
        (fun (f : Typed_tree.function_binding) -> describe_one f.function_ty)
        functions
  | Datatype _ -> []
  | Local { hidden; visible } ->
      List.concat_map binder_types hidden @ List.concat_map binder_types visible

let types_of text = List.concat_map binder_types (typed_exn text)

(* [map] and [foldl] of lists, written out as the Basis writes them. *)
let map_text = "fun map f [] = [] | map f (x :: xs) = f x :: map f xs"

let map_type = "('a -> 'b) -> 'a list -> 'b list"

let foldl_text =
  "fun foldl f acc [] = acc | foldl f acc (x :: xs) = foldl f (f (x, acc)) xs"

let foldl_type = "('a * 'b -> 'b) -> 'b -> 'a list -> 'b"

(* Each source and the types of its top-level binders. *)
let type_cases =
  [ (* The `Ok` type may change through a `val*`; the error type stays. *)
    ( "val r = let val* a = (Ok 1 : (int, bool) result) val* b = Ok (a, a) \
       in Ok [b] end",
      [ "((int * int) list, bool) result" ] );
    ("val x = 1", [ "int" ]);
    ("val x = ~2147483648", [ "int" ]);
    ("val p = (1, #\"c\", \"s\")", [ "int * char * string" ]);
    ("val u = ()", [ "unit" ]);
    ("val id = fn x => x", [ "'a -> 'a" ]);
    ("fun id x = x", [ "'a -> 'a" ]);
    (* Effect annotations type as the declaration without them; the build
       holds the functions to them. *)
    ("@noheap fun f x = x", [ "'a -> 'a" ]);
    ("val y = 1\n@noalloc fun f x = x", [ "int"; "'a -> 'a" ]);
    ("fun g x = let @nosuspend fun f y = y in f x end", [ "'a -> 'a" ]);
    ("@noheap @nosuspend fun f x = x and g y = f y", [ "'a -> 'a"; "'a -> 'a" ]);
    ("fun k x y = x", [ "'a -> 'b -> 'a" ]);
    ("val l = [1, 2]", [ "int list" ]);
    ("val e = []", [ "'a list" ]);
    ("val c = 1 :: nil", [ "int list" ]);
    ("val c = op :: (true, [])", [ "bool list" ]);
    ( "fun map f [] = [] | map f (x :: xs) = f x :: map f xs",
      [ "('a -> 'b) -> 'a list -> 'b list" ] );
    ( "fun length [] = 0 | length (_ :: xs) = 1 + length xs",
      [ "'a list -> int" ] );
    ("val compose = op o", [ "('a -> 'b) * ('c -> 'a) -> 'c -> 'b" ]);
    ("val first = op before", [ "'a * unit -> 'a" ]);
    ("val add = op +", [ "int * int -> int" ]);
    ("val less = op <", [ "int * int -> bool" ]);
    ("val a = [1] @ [2]", [ "int list" ]);
    (* Let polymorphism: [id] is generalized inside the [let]. *)
    ("val pair = let fun id x = x in (id 1, id true) end", [ "int * bool" ]);
    ("fun f x = let val y = x in y end", [ "'a -> 'a" ]);
    (* The value restriction keeps [f] monomorphic; one use fixes it. *)
    ("val v = let val f = (fn x => x) (fn y => y) in f 1 end", [ "int" ]);
    ( "local fun square x = x * x in val four = square 2 end",
      [ "int -> int"; "int" ] );
    ("fun isNil l = case l of [] => true | _ => false", [ "'a list -> bool" ]);
    ( "fun f (a, b) = if a andalso b orelse a then 1 else 2",
      [ "bool * bool -> int" ] );
    ("fun loop r = while false do ()", [ "'a -> unit" ]);
    ("fun s x = (x; 1)", [ "'a -> int" ]);
    ( "fun dup (l as x :: _) = (l, x) | dup [] = ([], 0)",
      [ "int list -> int list * int" ] );
    ("fun not true = false | not false = true", [ "bool -> bool" ]);
    ("val rec f = fn 0 => 1 | n => n * f (n - 1)", [ "int -> int" ]);
    ( "fun even 0 = true | even n = odd (n - 1) and odd 0 = false | odd n = \
       even (n - 1)",
      [ "int -> bool"; "int -> bool" ] );
    ("val x = 1 val x = true", [ "int"; "bool" ]);
    ("val (a, b) = (1, [true])", [ "int * bool list" ]);
    (* No binder keeps the open type: typing fixes it to unit. *)
    ("val _ = (fn x => x) []", [ "unit list" ]);
    (* `=` on a nullary enum and on non-float scalars. *)
    ("val b = #\"a\" = #\"b\" andalso true <> false", [ "bool" ]);
    ("fun eq (x, y) = x = y + 0", [ "int * int -> bool" ]);
    (* A later part of the declaration fixes the operand type. *)
    ("fun f (x, y) = (x = y) andalso (x + 1 = 2)", [ "int * int -> bool" ]);
    (* Datatypes: parameterized, recursive, mutually recursive, withtype. *)
    ("datatype color = Red | Green | Blue val c = Green", [ "color" ]);
    ( "datatype 'a tree = Leaf | Node of 'a tree * 'a * 'a tree fun size Leaf \
       = 0 | size (Node (l, _, r)) = size l + 1 + size r",
      [ "'a tree -> int" ] );
    ( "datatype ('a, 'b) either = L of 'a | R of 'b val xs = [L 1, R true]",
      [ "(int, bool) either list" ] );
    (* Regular: each parameter comes back unchanged, or not at
       all, or grown only on its way to a parameter that never returns. *)
    ("datatype 'a rose = Rose of 'a * 'a rose list val r = Rose (1, [])",
      [ "int rose" ]);
    ("datatype ('a, 'b) t = A of ('b, 'a) t | B of 'a val x = B 1",
      [ "(int, 'a) t" ]);
    ("datatype 'a t = A of int t | B of 'a val x = B true", [ "bool t" ]);
    ( "datatype ('a, 'b) t = A of ('a, 'a * 'a) t | B of 'b val x = B 1",
      [ "('a, int) t" ] );
    ( "datatype 'a t = T of 'a u | E and 'a u = U of 'a t list val x = T (U \
       [E, E])",
      [ "'a t" ] );
    ( "datatype tree = Node of forest and forest = Nil | Cons of tree * forest \
       fun count (Node f) = countf f and countf Nil = 0 | countf (Cons (t, \
       f)) = count t + countf f",
      [ "tree -> int"; "forest -> int" ] );
    ( "datatype 'a seq = End | More of 'a link withtype 'a link = 'a * 'a seq \
       val s = More (1, End)",
      [ "int seq" ] );
    (* A constructor builds a value: the value restriction lets [b]
       generalize. *)
    ("datatype 'a box = Box of 'a val b = Box []", [ "'a list box" ]);
    ( "datatype 'a box = Box of 'a val unbox = fn Box x => x",
      [ "'a box -> 'a" ] );
    (* Abbreviations expand where they are used; a [type] sees only the
       names bound before it, and types and values are apart. *)
    ("type 'a pair = 'a * 'a val p : int pair = (1, 2)", [ "int * int" ]);
    ("type t = int type t = t list val l : t = [1]", [ "int list" ]);
    ("type x = int val x : x = 1", [ "int" ]);
    ("val u : unit = ()", [ "unit" ]);
    (* Records: closed, in label order; labels 1 to n are a tuple. *)
    ( "type point = {y : int, x : int} val origin : point = {x = 0, y = 0}",
      [ "{x : int, y : int}" ] );
    ("val t = {2 = true, 1 = 1}", [ "int * bool" ]);
    ("val r = {1 = 1}", [ "{1 : int}" ]);
    ("val e = {}", [ "unit" ]);
    ("fun swap {a = x, b = y} = (y, x)", [ "{a : 'a, b : 'b} -> 'b * 'a" ]);
    ( "fun getx (p : {x : int, y : bool}) = #x p",
      [ "{x : int, y : bool} -> int" ] );
    ("val second = #2 (1, true)", [ "bool" ]);
    ("val g = (#a : {a : int} -> int)", [ "{a : int} -> int" ]);
    (* A selection's record
       type is settled within its top-level declaration, wherever the
       declaration fixes it. *)
    ( map_text
      ^ " val people : {name : string, age : int} list = [] val names = map \
         #name people",
      [ map_type; "{age : int, name : string} list"; "string list" ] );
    ( foldl_text
      ^ " val rs : {price : int} list = [] val total = foldl (fn (r, s) => \
         #price r + s) 0 rs",
      [ foldl_type; "{price : int} list"; "int" ] );
    ( map_text
      ^ " val points : {x : int, y : int} list = [] val xs = map (fn {x, ...} \
         => x) points",
      [ map_type; "{x : int, y : int} list"; "int list" ] );
    ("val n = let fun get r = #a (#b r) in get {b = {a = 1}} end", [ "int" ]);
    ( "val p = let fun get (r as {a = _}) = #a r in (get {a = 1}, get {a = \
       true}) end",
      [ "int * bool" ] );
    ("val t = (fn {2 = y, ...} => y) (1, true, \"c\")", [ "bool" ]);
    (* A top-level [local] may hold a datatype; its type outlives its
       name, as in SML. *)
    ("local datatype t = A in val x = A end", [ "t" ]);
    (* A datatype inside [let]: a value of it leaves the scope
       of its name, the same type for every call of the function. *)
    ( "fun mk x = let datatype t = On | Off in On end val saved = mk 0 fun \
       check () = saved = mk true",
      [ "'a -> t"; "t"; "unit -> bool" ] );
    (* No freshness check: [r], typed before [u] is declared, becomes a
       [u list]. *)
    ( "local val r = (fn x => x) [] datatype u = C in val z = C :: r end",
      [ "u list"; "u list" ] );
    ( "val b = let fun eq (x, y) = x = y in let datatype t = A | B in eq (A, \
       B) end end",
      [ "bool" ] );
    ( "fun f x = let datatype 'a tree = L | N of 'a tree * 'a * 'a tree in N \
       (L, x, L) end val t1 = f 1 val t2 = f true",
      [ "'a -> 'a tree"; "int tree"; "bool tree" ] );
    (* Annotations. *)
    ("fun f (x : int) = x", [ "int -> int" ]);
    ("fun g x : bool = x", [ "bool -> bool" ]);
    ("val e = ([] : int list)", [ "int list" ]);
    (* `=` applies to a declared nullary enum. *)
    ( "datatype color = Red | Green fun same (a, b) = a = Red andalso b <> \
       Green",
      [ "color * color -> bool" ] );
    (* Overloading: defaulting to int, joint resolution of the
       overloads on one type, [/] making its type real. *)
    ("fun add (x, y) = x + y", [ "int * int -> int" ]);
    ("fun h x = x + x / x", [ "real -> real" ]);
    ("fun f x = (x + x) = x", [ "int -> bool" ]);
    ("fun less (x, y) = x < y", [ "int * int -> bool" ]);
    ("fun d (x, y) = x div y mod 2", [ "int * int -> int" ]);
    ( "fun c (x, y) = x < y andalso x = #\"a\"",
      [ "char * char -> bool" ] );
    ("fun g (x : f32) = x / x + x", [ "f32 -> f32" ]);
    ("fun r (x : f64) = x * x", [ "real -> real" ]);
    ("fun w (x, y) = x + y + 0w1", [ "u32 * u32 -> u32" ]);
    ("val l = [0w1, 2]", [ "u32 list" ]);
    ("val s = let fun double x = x + x in double (2 : i16) end", [ "i16" ]);
    (* Literals: decimal to int, word to word, narrowed by the expected
       type within its range; a character literal is a char. *)
    ("val w = 0w7", [ "u32" ]);
    ("val c = #\"a\"", [ "char" ]);
    ("val b : byte = 255", [ "u8" ]);
    ("val b : u8 = 0w255", [ "u8" ]);
    ("val n : i8 = ~128", [ "i8" ]);
    ("val n : i16 = ~32768", [ "i16" ]);
    ("val n : u16 = 65535", [ "u16" ]);
    ("val n : i32 = 2147483647", [ "int" ]);
    ("val n : word = 4294967295", [ "u32" ]);
    ("val n : i64 = ~9223372036854775808", [ "i64" ]);
    ("val n : u64 = 18446744073709551615", [ "u64" ]);
    ("fun z 0 = true | z (_ : u8) = false", [ "u8 -> bool" ]);
    (* A float literal is real unless its expected type is f32, and joins the
       float overloads. *)
    ("val r = 1.5", [ "real" ]);
    ("val r = ~6.02E23", [ "real" ]);
    ("val r : f64 = 1E~9", [ "real" ]);
    ("val f : f32 = 1.5", [ "f32" ]);
    ("fun s (x : f32) = x * 2.0 + 0.5", [ "f32 -> f32" ]);
    ("fun t x = x + 1.0", [ "real -> real" ]);
    ("val p = (1.0 : f32, 1.0)", [ "f32 * real" ]);
    ("val l = [1.0, 2.5E1]", [ "real list" ]);
    ("val f : f32 = 3.4028235E38", [ "f32" ]);
    ("val r = 1.7976931348623157E308", [ "real" ]);
    (* `=`: its operand type is resolved as an overload's, never
       generalized; on unit; on a nullary enum of one constructor; a type
       variable inside a known operand type generalizes. *)
    ("val b = let fun eq (x, y) = x = y in eq (1, 2) end", [ "bool" ]);
    ("val b = () = ()", [ "bool" ]);
    ("datatype one = One val b = One = One", [ "bool" ]);
    ( "datatype 'b proxy = Proxy fun same (p, q) = p = q andalso p = Proxy",
      [ "'a proxy * 'a proxy -> bool" ] );
    (* Top-level type variables: a scheme that quantifies them is fine;
       the hidden part of a [local] is closed with the visible part; a
       variable no binder reaches is fixed to unit. *)
    ( "val id = fn x => x val empty = [] val p = (id 1, id true, 1 :: \
       empty, true :: empty)",
      [ "'a -> 'a"; "'a list"; "int * bool * int list * bool list" ] );
    ( "local val r = (fn x => x) (fn y => y) in val n = r 1 end",
      [ "int -> int"; "int" ] );
    ("val k = (fn _ => 1) (fn z => z)", [ "int" ]);
    (* An overloaded variable escapes its binding ungeneralized: a later
       binding nested as deep must not quantify a variable it reaches. *)
    ( "datatype 'b proxy = Proxy val r = let val g = fn y => y = y val k0 = \
       fn () => g Proxy val k = fn p => g p in g (Proxy : int proxy) end",
      [ "bool" ] );
    ("fun k () = (fn _ => 1) (fn z => z)", [ "unit -> int" ]);
    (* Type variables in annotations: bound at the outermost value
       declaration they occur in unguarded, one type at every occurrence. *)
    ("fun pair (x : 'a) (y : 'a) = (x, y)", [ "'a -> 'a -> 'a * 'a" ]);
    ("val pair = fn (x : 'b) => fn y => (x, y : 'b)", [ "'a -> 'a -> 'a * 'a" ]);
    ("fun f (x : 'a) = let val y : 'a = x in y end", [ "'a -> 'a" ]);
    ( "val x : int -> int = let val id : 'a -> 'a = fn z => z in id id end",
      [ "int -> int" ] );
    ( "val x : 'a list = [] and y : 'a option = NONE",
      [ "'a list"; "'a option" ] );
    (* A constrained construction stays non-expansive, so it is
       generalized. *)
    ( "val x = (SOME [] : 'a list option) \
       val a = (x : int list option, x : bool list option)",
      [ "'a list option"; "int list option * bool list option" ] );
    (* A guard is walked as a body is: its occurrence binds the variable
       at [f], so the inner [val] does not bind it again. *)
    ( "fun f x = case x of y if (fn (z : 'a) => true) y => let val w : 'a = \
       y in w end | y => y",
      [ "'a -> 'a" ] );
    ( "fun f y if (fn (z : 'a) => true) y = let val w : 'a = y in w end | f y \
       = y",
      [ "'a -> 'a" ] );
    (* An unused one, or one that stands for a type of the scope around
       but stays out of the binding's type, is no error, as in SML. *)
    ("val n = (fn (g : 'a -> int) => 1) (fn _ => 2)", [ "int" ]);
    ("fun f x = let val n = (fn (y : 'a) => 1) x in n end", [ "'a -> int" ]);
    ( "val c = List.collate (fn (x : int, _) => EQUAL)",
      [ "int list * int list -> order" ] );
    ( "val c = Vector.collate (fn (x : int, _) => EQUAL)",
      [ "int vector * int vector -> order" ] );
    ( "val c = Array.collate (fn (x : int, _) => EQUAL)",
      [ "int array * int array -> order" ] );
    (* Each binding of a [val ... and ...] binds its own. *)
    ( "fun h u = let val a = (fn (y : 'a) => 1) u and b = (fn (z : 'a) => \
       z) in b 1 end",
      [ "'a -> int" ] );
    (* The close checks the bound names' types, not a wildcard's; typing
       fixes the variable no binder reaches. *)
    ("val (n, _) = (1, ref ([] : 'a list))", [ "int * unit list ref" ]);
    ( "val 'a (n, _) = (1, ref ([] : 'a list))",
      [ "int * unit list ref" ] );
    (* Type variables listed after [val] or [fun]: the declaration binds
       them, also where no unguarded occurrence names them, and also when
       a declaration around binds the same name. *)
    ("fun 'a f (x : 'a) = x", [ "'a -> 'a" ]);
    ( "val ('a, 'b) swap = fn (x : 'a, y : 'b) => (y, x)",
      [ "'a * 'b -> 'b * 'a" ] );
    ("val 'a n = 1", [ "int" ]);
    ("val 'a rec f = fn (x : 'a) => x", [ "'a -> 'a" ]);
    ( "fun 'a f (x : 'a) = x and g (y : 'a) = y",
      [ "'a -> 'a"; "'a -> 'a" ] );
    ( "val 'a f = fn (x : 'a) => x and g = fn (y : 'a) => y",
      [ "'a -> 'a"; "'a -> 'a" ] );
    (* A listed list is bound afresh for each binding: b's 'a is its own,
       not the one a's argument meets. *)
    ( "fun h u = let val 'a a = (fn (y : 'a) => 1) u and b = (fn (z : 'a) \
       => z) in b 1 end",
      [ "'a -> int" ] );
    ("fun 'a f (x : 'a) = let val y : 'a = x in y end", [ "'a -> 'a" ]);
    ( "fun 'a f x = let val r : 'a list ref = ref [] in r end",
      [ "'a -> 'b list ref" ] );
    ( "fun 'a f (x : 'a) = let fun 'a g (y : 'a) = y in (g 1, g true, x) \
       end",
      [ "'a -> int * bool * 'a" ] );
    ( "fun f (x : 'a) = let val 'a g = fn (y : 'a) => y in (g 1, g true, \
       x) end",
      [ "'a -> int * bool * 'a" ] );
    ( "fun f (x : 'a) = let val 'a g = fn (y : 'a) => x in g end",
      [ "'a -> 'b -> 'a" ] ) ]

let type_test (text, expected) =
  Alcotest.test_case text `Quick (fun () ->
      Alcotest.(check (list string)) text expected (types_of text))

(* Errors *)

let error_of text =
  match Basis_fixture.infer (parse_exn text) with
  | Ok _ -> Alcotest.fail "typed, expected an error"
  | Error error -> Type_error.describe error

let not_fixed_equality =
  "the operand type of this `=` or `<>` is not fixed by its declaration; an \
   annotation is needed"

let duplicate_constructor =
  "this constructor name is bound twice in one declaration"

let duplicate_type_name = "this type name is bound twice in one declaration"

let not_regular use parameter =
  Printf.sprintf
    "this datatype is not regular: %s passes the parameter %s on inside a \
     larger type, and the uses of the declaration's datatypes pass it back \
     to %s, so each instance makes a larger one and they never close; use \
     the declaration's datatypes with their parameters unchanged, and hold \
     a larger element in a regular datatype, such as a list of pairs"
    use parameter parameter

let unbound_type = "this type name is not bound"

let not_generalized =
  "the type variable 'a cannot be generalized at the declaration that \
   binds it: the value restriction keeps the binding's type fixed, or the \
   type is also one of the scope around it; annotate with the type itself, \
   or write a function as `fun f x = ...`"

let initial_rebound =
  "a datatype cannot declare a constructor of `bool` or `list` again"

let annotation_mismatch =
  "type mismatch in a type annotation: expected bool, found int"

let equality_on_datatype =
  "`=` does not apply to a datatype with a constructor that takes an \
   argument; compare these with a function that matches both"

let one_helper_each =
  "is one type in its whole top-level declaration: write one helper for \
   each type, or pass the comparison as an argument"

let not_fixed_binding ty =
  Printf.sprintf
    "the type %s of this top-level binding is not fixed by its declaration; \
     an annotation is needed"
    ty

let out_of_range ty range =
  Printf.sprintf "this literal is outside the range of %s, %s" ty range

(* Each source and the exact diagnostic of its first type error. *)
(* Two functions whose results differ in their error types. *)
let int_and_bool_errors =
  "fun first b = if b then Ok 1 else Err 0 \
   fun second a = if a > 0 then Ok a else Err false "

let error_cases =
  [ (* A guard of a rule of `fn` is a `bool`. *)
    ( "val f = fn (x : int) if x => 1 | _ => 2",
      "test.sml:1:25: type mismatch in a guard: expected bool, found int" );
    (* `val*` is checked as written. *)
    ( "val r = let val* a = SOME 1 in Ok a end",
      "test.sml:1:22: `val*` takes a `result`, and this is int option: \
       write `Result.fromOption err e`, which turns `NONE` into `Err err`" );
    ( "val r = let val* a = 1 in Ok a end",
      "test.sml:1:22: `val*` takes a `result`, and this is int: match it \
       with `case`" );
    ( int_and_bool_errors
      ^ "val r = let val* a = first true val* c = second a in Ok (a, c) end",
      "test.sml:1:122: the `val*` before this passes on errors of type \
       int, and this result's errors are of type bool: the error type is \
       one through a `let`, so convert the error where it arises with \
       `Result.mapErr`" );
    (* A declaration between two `val*` is not where the error types
       differ: the second `val*` is. *)
    ( int_and_bool_errors
      ^ "val r = let val* a = first true val z = 1 val* c = second a in Ok \
         (a, c, z) end",
      "test.sml:1:132: the `val*` before this passes on errors of type \
       int, and this result's errors are of type bool: the error type is \
       one through a `let`, so convert the error where it arises with \
       `Result.mapErr`" );
    ( "val r = let val* a = (Ok 1 : (int, int) result) in Err true end",
      "test.sml:1:52: the `val*` before this passes on errors of type \
       int, and this result's errors are of type bool: the error type is \
       one through a `let`, so convert the error where it arises with \
       `Result.mapErr`" );
    ( "val r = let val* a = Ok 1 in a end",
      "test.sml:1:30: the declarations and body after a `val*` give its \
       `let`'s value, which is a `result`, and this is int: wrap the value \
       in `Ok`" );
    ( "val r = let val* (a, b) = Ok 1 in Ok a end",
      "test.sml:1:18: type mismatch in a `val*` pattern and the value its \
       `Ok` holds: expected int, found 'a * 'b" );
    (* Its variables are monomorphic, as a `case` rule's are. *)
    ( "val r = let val* id = Ok (fn x => x) in Ok (id 1, id true) end",
      "test.sml:1:54: type mismatch in the argument of an application: \
       expected int, found bool" );
    ( "fun f x = x x",
      "test.sml:1:13: cyclic type in the argument of an application: 'a \
       would have to equal 'a -> 'b, which contains it" );
    ( "val v = let val f = (fn x => x) (fn y => y) in (f 1, f true) end",
      "test.sml:1:56: type mismatch in the argument of an application: \
       expected int, found bool" );
    ( "val f = (fn x => x) (fn y => y) val y = f 7",
      "test.sml:1:5: "
      ^ not_fixed_binding "'a -> 'a"
      ^ ", or a function written `fun f x = ...`, which generalizes" );
    ( "local val r = (fn x => x) [] in fun pair x = (x, r) end",
      "test.sml:1:37: " ^ not_fixed_binding "'a -> 'a * 'b list" );
    ( "fun f x = (f 1; f true; x)",
      "test.sml:1:19: type mismatch in the argument of an application: \
       expected int, found bool" );
    ("fun eq (x, y) = x = y", "test.sml:1:17: " ^ not_fixed_equality);
    (* The operand type of `=` is never generalized: a helper used at two
       types is refused, naming the `=`, whichever use comes first. *)
    ( "val b = let fun eq (x, y) = x = y in eq (1, 2) andalso eq (true, \
       false) end",
      "test.sml:1:59: type mismatch in the argument of an application: \
       expected int * int, found bool * bool; the operand type of `=` at \
       test.sml:1:29 " ^ one_helper_each );
    ( "val b = let fun eq (x, y) = x = y in eq (true, false) andalso eq (1, \
       2) end",
      "test.sml:1:66: type mismatch in the argument of an application: \
       expected bool * bool, found int * int; the operand type of `=` at \
       test.sml:1:29 " ^ one_helper_each );
    ( "fun t (a : int, b : bool) = let fun eq (x, y) = x = y in eq (a, a) \
       andalso eq (b, b) end",
      "test.sml:1:79: type mismatch in the argument of an application: \
       expected int * int, found bool * bool; the operand type of `=` at \
       test.sml:1:49 " ^ one_helper_each );
    (* A literal among the refused uses makes a plain mismatch; the `=`
       applied right there is not blamed for its own operands. *)
    ( "fun f x = if x = 0 then \"zero\" else x",
      "test.sml:1:37: type mismatch in the branches of `if`: expected \
       string, found int; the operand type of `=` at test.sml:1:14 "
      ^ one_helper_each );
    ( "val b = 1 = true",
      "test.sml:1:9: type mismatch in the argument of an application: \
       expected int * int, found int * bool" );
    ( "val (f, n) = ((fn x => x) (fn y => y), 1)",
      "test.sml:1:6: " ^ not_fixed_binding "'a -> 'a" );
    ( "fun g x = (x / x) = x",
      "test.sml:1:11: no type admits both `/` at test.sml:1:12 and \
       `=`" );
    ( "fun f x = x / x div x",
      "test.sml:1:11: no type admits both `/` at test.sml:1:11 and \
       `div`" );
    ( "val p = let fun double x = x + x in (double 1, double true) end",
      "test.sml:1:55: type mismatch in the argument of an application: \
       expected int, found bool; `+` at test.sml:1:28 is used at one type \
       in its whole top-level declaration" );
    ("val c = #\"a\" + #\"b\"", "test.sml:1:9: `+` does not apply to char");
    ( "fun h (x : int) = x / x",
      "test.sml:1:19: `/` does not apply to int; `div` divides integers" );
    ( "fun h (x : real) = x mod x",
      "test.sml:1:20: `mod` does not apply to real; `/` divides floats" );
    ( "fun e (x : real) = x = x",
      "test.sml:1:20: `=` does not apply to floats; compare them with \
       `Real.==` and `Real.!=` (`F32.==` and `F32.!=` for f32), or their bit \
       patterns with `toBits`" );
    ( "fun e (x : f32, y : real) = x + y",
      "test.sml:1:29: type mismatch in the argument of an application: \
       expected f32 * f32, found f32 * real" );
    ( "val x : int = 0w1",
      "test.sml:1:5: type mismatch in a `val` pattern and its \
       definition: expected int, found u32" );
    ( "val x = 1 + true",
      "test.sml:1:9: type mismatch in the argument of an application: \
       expected int * int, found int * bool" );
    ( "fun f (x, y) = x + true",
      "test.sml:1:16: `+` does not apply to bool" );
    ( "datatype w = W of unit val b = W () = W ()",
      "test.sml:1:32: " ^ equality_on_datatype );
    (* Literal ranges, at each integer type's edges. *)
    ("val x : u8 = 256", "test.sml:1:14: " ^ out_of_range "u8" "0 to 255");
    ("val x : u8 = ~1", "test.sml:1:14: " ^ out_of_range "u8" "0 to 255");
    (* Of two refused literals, the first in source order. *)
    ( "val x = (fn (n : u8) => n + 256) (300 : u8)",
      "test.sml:1:29: " ^ out_of_range "u8" "0 to 255" );
    ( "val (x, 256 : u8) = (1, 300 : u8)",
      "test.sml:1:9: " ^ out_of_range "u8" "0 to 255" );
    ( "val x : u8 = 0w256",
      "test.sml:1:14: " ^ out_of_range "u8" "0 to 255" );
    ( "val x : i8 = 128",
      "test.sml:1:14: " ^ out_of_range "i8" "-128 to 127" );
    ( "val x : i8 = ~129",
      "test.sml:1:14: " ^ out_of_range "i8" "-128 to 127" );
    ( "val x : i16 = 32768",
      "test.sml:1:15: " ^ out_of_range "i16" "-32768 to 32767" );
    ( "val x : u16 = 65536",
      "test.sml:1:15: " ^ out_of_range "u16" "0 to 65535" );
    ( "val x = ~2147483649",
      "test.sml:1:9: "
      ^ out_of_range "int" "-2147483648 to 2147483647" );
    ( "val x : u32 = 4294967296",
      "test.sml:1:15: " ^ out_of_range "u32" "0 to 4294967295" );
    ( "val x : i64 = 9223372036854775808",
      "test.sml:1:15: "
      ^ out_of_range "i64" "-9223372036854775808 to 9223372036854775807" );
    ( "val x : u64 = ~1",
      "test.sml:1:15: " ^ out_of_range "u64" "0 to 18446744073709551615" );
    ( "val b = [1] = [2]",
      "test.sml:1:9: `=` does not apply to lists; compare them with \
       `List.collate`" );
    ( "val b = vector [1] = vector [1]",
      "test.sml:1:9: `=` does not apply to vectors; compare them with \
       `Vector.collate`" );
    ( "val n = Vector.maxLen",
      Printf.sprintf
        "test.sml:1:9: this name is not bound; `Vector.maxLen` is not \
         offered, since the longest vector depends on its element: the \
         elements of a vector or array fill at most %d words, and a \
         longer one faults with `ObjectTooLarge` when it is built"
        Image.element_payload_words );
    ( "fun same (a : int array, b) = a = b",
      "test.sml:1:31: `=` does not apply to arrays, which have no \
       identity comparison; compare their elements with `Array.collate`" );
    ( "val b = \"a\" + \"b\"", "test.sml:1:9: `+` does not apply to string" );
    ( "val b = (\"a\", 1) = (\"a\", 1)",
      "test.sml:1:9: `=` does not apply to tuples; compare their components" );
    ( "val b = [\"a\"] = [\"a\"]",
      "test.sml:1:9: `=` does not apply to lists; compare them with \
       `List.collate`" );
    ( "val b = SOME \"a\" = NONE",
      "test.sml:1:9: " ^ equality_on_datatype );
    ( "val b = (fn x => x) = (fn y => y)",
      "test.sml:1:9: `=` does not apply to functions, which have no \
       comparison" );
    ( "val b = (1, 2) = (1, 2)",
      "test.sml:1:9: `=` does not apply to tuples; compare their \
       components" );
    ("val x = y", "test.sml:1:9: this name is not bound");
    ( "val x = if true then 1 else false",
      "test.sml:1:29: type mismatch in the branches of `if`: expected \
       int, found bool" );
    ( "val x = if 1 then 2 else 3",
      "test.sml:1:12: type mismatch in the condition of `if`: expected \
       bool, found int" );
    ( "val x = 1 2",
      "test.sml:1:9: type mismatch in the applied expression, which must \
       be a function: expected 'a -> 'b, found int" );
    ( "val x = 1 andalso true",
      "test.sml:1:9: type mismatch in an operand of `andalso`: expected \
       bool, found int" );
    ( "val x = [1, true]",
      "test.sml:1:13: type mismatch in the elements of a list: expected \
       int, found bool" );
    ( "val x = case 1 of true => 1 | _ => 2",
      "test.sml:1:19: type mismatch in the patterns of a match: expected \
       int, found bool" );
    ( "val x = fn 0 => 1 | _ => true",
      "test.sml:1:26: type mismatch in the bodies of a match: expected \
       int, found bool" );
    ( "val (a, b) = 1",
      "test.sml:1:5: type mismatch in a `val` pattern and its definition: \
       expected 'a * 'b, found int" );
    ( "fun f 0 = 1 | f true = 2",
      "test.sml:1:17: type mismatch in a parameter of a function's \
       clauses: expected int, found bool" );
    ( "fun f 0 = 1 | f _ = true",
      "test.sml:1:21: type mismatch in the results of a function's \
       clauses: expected int, found bool" );
    ( "fun f (x, x) = x",
      "test.sml:1:11: this name is bound twice in one binding" );
    ( "val a = 1 and a = 2",
      "test.sml:1:1: this name is bound twice in one binding" );
    ( "fun f x = 1 and f y = 2",
      "test.sml:1:17: this name is bound twice in one binding" );
    ( "fun f 0 = 1 | g n = n",
      "test.sml:1:15: this clause names another function than the first \
       clause of its function" );
    ( "fun f 0 = 1 | f a b = 2",
      "test.sml:1:15: this clause takes another number of parameters than \
       the first clause of its function" );
    ("val rec f = 1", "test.sml:1:13: `val rec` binds a `fn` expression");
    ( "val rec (f, g) = fn x => x",
      "test.sml:1:9: `val rec` binds a name, not a pattern" );
    ( "val x = 2147483648",
      "test.sml:1:9: this literal is outside the range of int, \
       -2147483648 to 2147483647" );
    ( "fun f 1.0 = 1",
      "test.sml:1:7: a float literal cannot be a pattern; compare with \
       `Real.==` in the clause body" );
    ( "fun f (op @ (a, b)) = a",
      "test.sml:1:8: `op @` is not a constructor: only `::` is one" );
    ( "fun f (g x) = x",
      "test.sml:1:8: this pattern applies a name that is not a \
       constructor" );
    ( "fun f (nil x) = x",
      "test.sml:1:8: this constructor takes no argument" );
    ( "fun f (nil as x) = x",
      "test.sml:1:8: this name is a constructor, which a binding cannot \
       rebind" );
    ( "fun nil x = x",
      "test.sml:1:5: this name is a constructor, which a binding cannot \
       rebind" );
    ( "fun true x = x val y = 1",
      "test.sml:1:5: this name is a constructor, which a binding cannot \
       rebind" );
    ( "val rec nil = fn x => x",
      "test.sml:1:9: this name is a constructor, which a binding cannot \
       rebind" );
    (* The value restriction keeps [r] at the level of [v]'s definition, so
       generalizing [s] there must not quantify it. *)
    ( "val v = let val r = (fn x => x) (fn y => y) val s = r in (s 1, s true) \
       end",
      "test.sml:1:66: type mismatch in the argument of an application: \
       expected int, found bool" );
    (* [x] escapes into [g]'s type through unification, so [g] does not
       quantify the type of its elements, and its two uses clash. *)
    ( "fun f x = let val g = fn y => if true then x else [y] in (g 1; g true; \
       x) end",
      "test.sml:1:66: type mismatch in the argument of an application: \
       expected int, found bool" );
    (* A float literal that rounds to an infinity: binary64's
       boundary lies between 1.7976931348623158E308, which rounds down,
       and 1.7976931348623159E308; binary32's between 3.4028235677E38 and
       3.4028235678E38, which binary64 holds apart. *)
    ( "val x = 1.7976931348623159E308",
      "test.sml:1:9: this literal rounds to an infinity in real, which \
       no literal denotes; `Real.posInf` and `Real.negInf` name the \
       infinities" );
    ( "val x = ~1E400",
      "test.sml:1:9: this literal rounds to an infinity in real, which \
       no literal denotes; `Real.posInf` and `Real.negInf` name the \
       infinities" );
    ( "val x : f32 = 3.4028235678E38",
      "test.sml:1:15: this literal rounds to an infinity in f32, which \
       no literal denotes; `F32.posInf` and `F32.negInf` name the \
       infinities" );
    ( "fun f (x : f32) = x + 1E39",
      "test.sml:1:23: this literal rounds to an infinity in f32, which \
       no literal denotes; `F32.posInf` and `F32.negInf` name the \
       infinities" );
    ( "val x = 1.0 = 1.0",
      "test.sml:1:9: `=` does not apply to floats; compare them with \
       `Real.==` and `Real.!=` (`F32.==` and `F32.!=` for f32), or their bit \
       patterns with `toBits`" );
    ( "val x : int = 1.0",
      "test.sml:1:5: type mismatch in a `val` pattern and its \
       definition: expected int, found real" );
    ( "fun f (x : real) = x + 1",
      "test.sml:1:20: type mismatch in the argument of an application: \
       expected real * real, found real * int" );
    ( "fun f (x : int) = x + 1.0",
      "test.sml:1:19: type mismatch in the argument of an application: \
       expected int * int, found int * real" );
    ( "val x = 1.0 div 2.0",
      "test.sml:1:9: `div` does not apply to real; `/` divides floats" );
    ( "val x = 1 + 1.0",
      "test.sml:1:9: no type admits both the integer literal at \
       test.sml:1:9 and the float literal at test.sml:1:13" );
    ( "fun f x = case x of 1.5 => true | _ => false",
      "test.sml:1:21: a float literal cannot be a pattern; compare with \
       `Real.==` in the clause body" );
    ( "val x = 1 / 2",
      "test.sml:1:9: no type admits both `/` and the integer literal at \
       test.sml:1:9" );
    (* Datatypes and constructors. *)
    ( "datatype t = A of int fun f A = 1",
      "test.sml:1:29: this constructor needs an argument" );
    ( "datatype t = B fun f (B x) = x",
      "test.sml:1:23: this constructor takes no argument" );
    ( "fun f (C x) = x",
      "test.sml:1:8: this pattern applies a name that is not a \
       constructor" );
    ( "datatype t = A | A",
      "test.sml:1:18: " ^ duplicate_constructor );
    ( "datatype t = A and u = A",
      "test.sml:1:24: " ^ duplicate_constructor );
    ("datatype t = true | false", "test.sml:1:14: " ^ initial_rebound);
    ("datatype t = A | nil", "test.sml:1:18: " ^ initial_rebound);
    (* A recursive datatype must be regular. *)
    ( "datatype 'a nest = Nil | Cons of 'a * ('a * 'a) nest",
      "test.sml:1:26: " ^ not_regular "('a * 'a) nest" "'a" );
    ( "datatype 'a t = L of 'a | N of 'a t t",
      "test.sml:1:27: " ^ not_regular "'a t t" "'a" );
    ( "datatype 'a t = T of 'a u and 'a u = U of 'a list t | E",
      "test.sml:1:38: " ^ not_regular "'a list t" "'a" );
    ( "datatype 'a t = E | P of 'a pair t withtype 'a pair = 'a * 'a",
      "test.sml:1:21: " ^ not_regular "('a * 'a) t" "'a" );
    ( "datatype ('a, 'b) t = E | F of ('b, 'a -> int) t",
      "test.sml:1:27: " ^ not_regular "('b, 'a -> int) t" "'a" );
    (* The diagnostic names parameters as the declaration does, here not
       in alphabetical order. *)
    ( "datatype ('b, 'a) t = E | F of ('a, 'b -> int) t",
      "test.sml:1:27: " ^ not_regular "('a, 'b -> int) t" "'b" );
    (* Instances are counted by their type arguments: a record
       of one field and a pair with [unit] grow their parameter. *)
    ( "datatype 'a t = E | F of {x : 'a} t",
      "test.sml:1:21: " ^ not_regular "{x : 'a} t" "'a" );
    ( "datatype 'a t = E | F of ('a * unit) t",
      "test.sml:1:21: " ^ not_regular "('a * unit) t" "'a" );
    ( "type 'a t = 'b list",
      "test.sml:1:13: this type variable is not a parameter of its \
       declaration" );
    ( "type ('a, 'a) t = int",
      "test.sml:1:6: this declaration lists a type variable twice" );
    ( "fun f {a = x, a = y} = x",
      "test.sml:1:19: this label appears twice in one record" );
    ( "val x : {a : int, a : int} = 1",
      "test.sml:1:23: this label appears twice in one record" );
    (* A constructor applied to an expansive argument is expansive: [b]
       stays monomorphic, and its two uses clash. *)
    ( "datatype 'a box = Box of 'a val v = let val b = Box ((fn x => x) (fn \
       y => y)) in ((case b of Box f => f 1), (case b of Box f => f true)) end",
      "test.sml:1:131: type mismatch in the argument of an application: \
       expected int, found bool" );
    ( "datatype t = A of 'a",
      "test.sml:1:19: this type variable is not a parameter of its \
       declaration" );
    ( "datatype ('a, 'a) t = A",
      "test.sml:1:10: this declaration lists a type variable twice" );
    ( "datatype t = A withtype t = int",
      "test.sml:1:24: " ^ duplicate_type_name );
    ("type t = int and t = bool", "test.sml:1:17: " ^ duplicate_type_name);
    (* Each declaration makes a new datatype. *)
    ( "datatype a = A datatype b = B val x = [A, B]",
      "test.sml:1:43: type mismatch in the elements of a list: expected \
       a, found b" );
    (* Two declarations of one name make two types.  The diagnostic shows
       each by its name alone (tracker shadowed_datatype_names). *)
    ( "fun f () = let datatype state = A | B in A end fun g () = let \
       datatype state = A | B in A end val b = f () = g ()",
      "test.sml:1:103: type mismatch in the argument of an application: \
       expected state * state, found state * state" );
    (* No abbreviation can name itself: it would be unbound. *)
    ("type t = t", "test.sml:1:10: " ^ unbound_type);
    ("type 'a t = 'a t list", "test.sml:1:13: " ^ unbound_type);
    ( "datatype d = D of u withtype u = u list",
      "test.sml:1:34: " ^ unbound_type );
    ("val x : foo = 1", "test.sml:1:9: " ^ unbound_type);
    ( "val x : (int, int) list = []",
      "test.sml:1:9: this type takes 1 argument, not 2" );
    ( "val x : list = []",
      "test.sml:1:9: this type takes 1 argument, not 0" );
    (* Records and selectors. *)
    ( "val r = {a = 1, a = 2}",
      "test.sml:1:21: this label appears twice in one record" );
    ( "val (r : {a : int, b : int}) = {a = 1}",
      "test.sml:1:6: type mismatch in a `val` pattern and its definition: \
       expected {a : int, b : int}, found {a : int}" );
    ( "fun f (r : {a : int}) = r val x = f {a = 1, b = 2}",
      "test.sml:1:37: type mismatch in the argument of an application: \
       expected {a : int}, found {a : int, b : int}" );
    ( "fun f (r : {a : int}) = r val x = f {b = 1}",
      "test.sml:1:37: type mismatch in the argument of an application: \
       expected {a : int}, found {b : int}" );
    ( "fun f r = #a r",
      "test.sml:1:11: the record type of the field selector `#a` is not \
       fixed by its declaration; an annotation is needed" );
    ( "fun f {x, ...} = x",
      "test.sml:1:7: the record type of this record pattern with `...` is \
       not fixed by its declaration; an annotation is needed" );
    ( "val g = #a",
      "test.sml:1:9: the record type of the field selector `#a` is not \
       fixed by its declaration; an annotation is needed" );
    ( "val p = let fun get r = #a r in (get {a = 1}, get {a = 1, b = 2}) end",
      "test.sml:1:51: type mismatch in the argument of an application: \
       expected {a : int}, found {a : int, b : int}; the record type of the \
       field selector `#a` at test.sml:1:25 is one type in its whole \
       top-level declaration: write one helper for each record type, or \
       annotate it" );
    ( "val x = #b {a = 1}",
      "test.sml:1:12: type mismatch in the record a field selector \
       applies to: expected {b : 'a, ...}, found {a : int}" );
    ( "val x = #3 (1, 2)",
      "test.sml:1:12: type mismatch in the record a field selector \
       applies to: expected {3 : 'a, ...}, found int * int" );
    (* No overload admits a record type. *)
    ( "fun f r = (#a r; r + 1)",
      "test.sml:1:18: type mismatch in the argument of an application: \
       expected int * int, found {a : 'a, ...} * int" );
    (* [r] would be its own field. *)
    ( "fun f r = #a r + r",
      "test.sml:1:11: cyclic type in the argument of an application: int \
       * int would have to equal int * {a : int, ...}, which contains it" );
    (* Annotations. *)
    ("val x = (1 : bool)", "test.sml:1:10: " ^ annotation_mismatch);
    ("fun f x : bool = x + 1", "test.sml:1:18: " ^ annotation_mismatch);
    (* An annotation's type variable is rigid: nothing within its
       declaration chooses its type. *)
    ("fun f (x : 'a) = x + 1", "test.sml:1:18: `+` does not apply to 'a");
    ("fun f (x : 'a) (y : 'b) = if true then x else y", "test.sml:1:47: type mismatch in the branches of `if`: expected 'a, \
       found 'b");
    ("fun f (x : 'a) = let fun g (y : 'a) = y in g 1 end", "test.sml:1:46: type mismatch in the argument of an application: \
       expected 'a, found int");
    ("fun f (x : 'a) = x = x", "test.sml:1:18: `=` does not apply to a type variable, which stands for \
       any type; pass a comparison as an argument");
    ("fun f (x : 'a) = #l x", "test.sml:1:21: type mismatch in the record a field selector applies \
       to: expected {l : 'a, ...}, found 'b");
    ("fun f x = let val n = (fn (y : 'a) => 1) x in n + x end", "test.sml:1:47: type mismatch in the argument of an application: \
       expected int * int, found int * 'a");
    (* Its declaration must generalize it. *)
    ("val f : 'a -> 'a = (fn x => x) (fn y => y)", "test.sml:1:9: " ^ not_generalized);
    ("val r : 'a list ref = ref []", "test.sml:1:9: " ^ not_generalized);
    ("fun f x = let fun g (y : 'a) = if true then x else y in g x end", "test.sml:1:26: " ^ not_generalized);
    ( "fun f x = let val r : 'a list ref = ref [] in r end",
      "test.sml:1:23: " ^ not_generalized );
    (* Each binding of [val ... and ...] binds its own 'a, so the branches
       differ.  The second prints as 'b, where SML/NJ prints both as 'a:
       this pins the naming defect rigid_type_variable_followups records. *)
    ( "fun h (u, v) = let val a = (fn (y : 'a) => 1) u and b = (fn (z : \
       'a) => 2) v in if true then u else v end",
      "test.sml:1:101: type mismatch in the branches of `if`: expected 'a, \
       found 'b" );
    (* A listed type variable follows the same rules. *)
    ("val 'a r : 'a list ref = ref []", "test.sml:1:12: " ^ not_generalized);
    ( "val 'a n = let val y : 'a list = [] in y end",
      "test.sml:1:1: " ^ not_generalized );
    ( "fun f x = let val 'a g = fn (y : 'a) => if true then y else x in g \
       end",
      "test.sml:1:34: " ^ not_generalized );
    ("fun 'a f (x : 'a) = x + 1", "test.sml:1:21: `+` does not apply to 'a");
    ( "fun ('a, 'a) f (x : 'a) = x",
      "test.sml:1:1: this declaration lists a type variable twice" );
    (* `=` on datatypes and records. *)
    ( "datatype t = A of int | B val b = A 1 = B",
      "test.sml:1:35: " ^ equality_on_datatype );
    ( "val b = {a = 1} = {a = 1}",
      "test.sml:1:9: `=` does not apply to records; compare their fields" );
    ( "val x = Lists.map",
      "test.sml:1:9: this structure name is not bound" );
  ]

(* Bit patterns: the subject's type, the types binders take, pins by type
   identity, constants in sizes and a max, and literal terms. *)
let bit_type_cases =
  [ (* A signed field of 17 to 32 bits binds int, an unsigned one of 33
       to 64 bits u64: the smallest of 8, 16, 32 and 64 bits. *)
    ( "fun f (s : bits) = case s of <<a:u8, b:u9, c:i16, d:i17, e:u32, \
       g:u33, h:i64, _:bits>> => (a, b, c, d, e, g, h) | _ => (0, 0, 0, 0, \
       0, 0, 0)",
      [ "bits -> u8 * u16 * i16 * int * u32 * u64 * i64" ] );
    (* A bytes field fixes the subject as bytes and binds bytes. *)
    ( "fun f s = case s of <<n:u8, p:bytes(n)>> => p | _ => s",
      [ "bytes -> bytes" ] );
    (* With no bytes field, the subject's type comes from its uses. *)
    ( "fun f s = case s of <<x:u1, r:bits>> => r | _ => s",
      [ "bits -> bits" ] );
    ("val f = fn (<<x:u8>> : bytes) => x | _ => 0w0", [ "bytes -> u8" ]);
    (* A pin names a value of the type the field binds; int is i32. *)
    ( "fun f (m : u8) (s : bytes) = case s of <<^m:u8, _:bytes>> => 1 | _ \
       => 0",
      [ "u8 -> bytes -> int" ] );
    ( "fun f (m : int) (s : bytes) = case s of <<^m:i32>> => 1 | _ => 0",
      [ "int -> bytes -> int" ] );
    (* A top-level val of an integer literal is a constant: a size, a max
       and a pin read it. *)
    ( "val k = 2 val m = 512 fun f (s : bytes) = case s of <<^k:i32, n:u16, \
       p:bytes(n max m), q:bytes(k * 2)>> => (p, q) | _ => (s, s)",
      [ "int"; "int"; "bytes -> bytes * bytes" ] );
    (* A word literal is a term of an unsigned field. *)
    ( "fun f (s : bytes) = case s of <<0wx7E:u8, 0w1:u1, _:u7>> => 1 | _ => \
       0",
      [ "bytes -> int" ] );
    (* An open name a pin reads becomes the field's type; a word literal
       val is a constant. *)
    ( "fun f m (s : bytes) = case s of <<^m:i32>> => 1 | _ => 0",
      [ "int -> bytes -> int" ] );
    ( "val m : u16 = 0w512 fun f (s : bytes) = case s of <<n:u16, p:bytes(n \
       max m)>> => p | _ => s",
      [ "u16"; "bytes -> bytes" ] ) ]

let bit_error_cases =
  [ ( "fun f (m : int) (s : bytes) = case s of <<^m:u8>> => 1 | _ => 0",
      "test.sml:1:43: `^m` has another type than the field binds: bind the \
       converted value to a new name outside the pattern and pin that, or \
       change the field's format" );
    ( "fun f (s : bytes) = case s of <<0w1:i8>> => 1 | _ => 0",
      "test.sml:1:33: a word literal is unsigned, and this field is signed: \
       write an integer literal, as in `~1:i8`" );
    ( "fun f (s : bits) = case s of <<x:bytes(1)>> => 1 | _ => 0",
      "test.sml:1:34: a `bytes` field needs a `bytes` subject: match the \
       `bytes` value the bits were cut from, in one pattern, or use `bits(8 \
       * n)` and make bytes of it with a build, which copies.  Unlike \
       Erlang, a `bytes` value is always whole bytes, so every consumer \
       takes it as an address and a count with no alignment test" );
    ( "fun f (s : int) = case s of <<x:u8>> => 1 | _ => 0",
      "test.sml:1:29: this bit pattern cannot be of type int" );
    ( "val f = fn s => case s of <<x:u8>> => x | _ => 0w0",
      "test.sml:1:27: nothing fixes whether the subject of this bit pattern \
       is `bytes` or `bits`; an annotation is needed" );
    ( "fun f (a : bytes) b = a = b",
      "test.sml:1:23: `=` does not apply to `bytes` and `bits`, whose length \
       varies; compare them with `Bytes.equal` or `Bits.equal`" );
    (* A name whose type is still open may become an integer: a binder
       may not reuse it. *)
    ( "fun check magic s = (case s of <<magic:u8, _:bytes>> => true | _ => \
       false) andalso magic = 0wx7E",
      "test.sml:1:34: `magic` is an integer variable in scope of another type \
       than the field binds: bind the converted value to a new name outside \
       the pattern and pin that, or rename the binder" );
    ( "fun check s = let val magic = 0wx7E in case s of <<magic:u8, \
       _:bytes>> => magic | _ => magic end",
      "test.sml:1:52: `magic` is an integer variable in scope of another type \
       than the field binds: bind the converted value to a new name outside \
       the pattern and pin that, or rename the binder" );
    (* A pin fixes an open name as the type its field binds. *)
    ( "fun f m (s : bytes) = (case s of <<^m:i32>> => 1 | _ => 0) + (if m \
       then 1 else 0)",
      "test.sml:1:66: type mismatch in the condition of `if`: expected bool, \
       found int" ) ]

(* The parse form: the layout is a bit pattern over the subject, its
   binders and the `Done` binder one pattern's variables in scope in the
   `Done` arm alone; the counts are int, the reason is the Basis's
   Parse.failure, and the bodies have one type. *)
let parse_type_cases =
  [ ( "fun f (b : bytes) = parse b with <<x:u8>> of Done n => n | Need k => \
       k | Bad (_, i) => i",
      [ "bytes -> int" ] );
    ( "fun f (b : bits) = parse b with <<x:u3>> of Done _ => SOME x | Need _ \
       => NONE | Bad (_, _) => NONE",
      [ "bits -> u8 option" ] );
    (* A bytes field makes the subject bytes. *)
    ( "fun f b = parse b with <<n:u8, p:bytes(n)>> of Bad (_, _) => NONE | \
       Done _ => SOME p | Need _ => NONE",
      [ "bytes -> bytes option" ] );
    ( "fun f (b : bytes) = parse b with <<0x7E:u8>> of Done _ => NONE | Need \
       _ => NONE | Bad (r, _) => SOME r",
      [ "bytes -> failure option" ] );
    (* The reason matches the Basis's constructors, qualified or opened. *)
    ( "fun f (b : bytes) = parse b with <<1:u8>> of Done n => n | Need k => k \
       | Bad (r, i) => (case r of Parse.Literal => i | Parse.Length => 0 | \
       Parse.Alignment => 1) fun g r = let open Parse in case r of Length => \
       true | _ => false end",
      [ "bytes -> int"; "failure -> bool" ] );
    (* A layout binder is not in scope in the other arms, so their binders
       may take its name. *)
    ( "fun f (b : bytes) = parse b with <<x:u8>> of Done n => n | Need x => x \
       | Bad (_, x) => x",
      [ "bytes -> int" ] );
    (* A program's own structure Parse shadows the name and leaves the
       reason the Basis's. *)
    ( "structure Parse = struct datatype failure = Length fun g Length = 0 \
       end fun f (b : bytes) = parse b with <<1:u8>> of Done n => n | Need k \
       => k | Bad (r, i) => i val v = Parse.g Parse.Length",
      [ "failure -> int"; "bytes -> int"; "int" ] ) ]

let parse_error_cases =
  [ ( "fun f (b : bytes) = parse b with <<x:u8>> of Done _ => 0 | Need _ => 0 \
       | Bad (_, _) => x",
      "test.sml:1:88: this name is not bound" );
    ( "fun f (b : bytes) = parse b with <<x:u8>> of Done _ => 0 | Need _ => x \
       | Bad (_, _) => 0",
      "test.sml:1:70: this name is not bound" );
    ( "fun f (b : bytes) = parse b with <<x:u8>> of Done n => 0 | Need _ => n \
       | Bad (_, _) => 0",
      "test.sml:1:70: this name is not bound" );
    ( "fun f (b : bytes) = parse b with <<x:u8>> of Done x => 0 | Need _ => 0 \
       | Bad (_, _) => 0",
      "test.sml:1:51: this name is bound twice in one binding" );
    ( "fun f (b : bytes) = parse b with <<x:u8>> of Done _ => 0 | Need _ => 0 \
       | Bad (r, r) => 0",
      "test.sml:1:82: this name is bound twice in one binding" );
    ( "fun f (b : bytes) = parse b with <<x:u8>> of Done NONE => 0 | Need _ \
       => 0 | Bad (_, _) => 0",
      "test.sml:1:51: this name is a constructor, which a binding cannot \
       rebind" );
    ( "fun f (b : bytes) = parse b with <<x:u8>> of Done _ => 0 | Need _ => \
       true | Bad (_, _) => 0",
      "test.sml:1:70: type mismatch in the arms of `parse`: expected int, \
       found bool" );
    ( "fun f (b : int) = parse b with <<x:u8>> of Done _ => 0 | Need _ => 0 \
       | Bad (_, _) => 0",
      "test.sml:1:32: this bit pattern cannot be of type int" );
    ( "fun f (b : bits) = parse b with <<p:bytes>> of Done _ => 0 | Need _ => \
       0 | Bad (_, _) => 0",
      "test.sml:1:37: a `bytes` field needs a `bytes` subject: match the \
       `bytes` value the bits were cut from, in one pattern, or use `bits(8 * \
       n)` and make bytes of it with a build, which copies.  Unlike Erlang, a \
       `bytes` value is always whole bytes, so every consumer takes it as an \
       address and a count with no alignment test" );
    ( "fun f (b : bytes) = parse b with <<x:u8>> of Done _ => 0 | Need _ => 0 \
       | Bad (r, _) => (case r of Parse.Length => 0 | _ => 1) + r",
      "test.sml:1:88: type mismatch in the argument of an application: \
       expected int * int, found int * failure" );
    (* A program's own Parse.Length is not the reason's. *)
    ( "structure Parse = struct datatype failure = Length end fun f (b : \
       bytes) = parse b with <<1:u8>> of Done _ => 0 | Need _ => 0 | Bad (r, \
       _) => (case r of Parse.Length => 1)",
      "test.sml:1:154: type mismatch in the patterns of a match: expected \
       failure, found failure" ) ]

(* Builds: each build function is a name found by the scope rules, which
   stands only applied to its builder shape; a builder's term has the type
   its field binds in a pattern, and a size name inference has not fixed is
   an int. *)
let build_type_cases =
  [ ("fun f (x : u8) = Bytes.buildHeap <<x:u8, 1:u8>>", [ "u8 -> bytes" ]);
    ("fun f x = Bytes.buildHeap <<x:u16le>>", [ "u16 -> bytes" ]);
    ("fun f x = Bytes.buildHeap <<(x + 1):i8>>", [ "i8 -> bytes" ]);
    ( "fun f (x : int) = Bytes.buildHeap <<x:i32, x:i24, 0:u8>>",
      [ "int -> bytes" ] );
    ( "val b = Bytes.buildHeap <<0wx7E:u8, ~1:i8, 0:u4, _:pad(4)>>",
      [ "bytes" ] );
    ( "fun f (p, n) = Bytes.buildHeap <<n:u8, p:bytes(n)>>",
      [ "bytes * u8 -> bytes" ] );
    ("fun f (p, n) = Bytes.buildHeap <<p:bytes(n)>>", [ "bytes * int -> bytes" ]);
    ("fun f (p : bits) = Bytes.buildHeap <<p:bits, 0:u5>>", [ "bits -> bytes" ]);
    ( "fun f (r : region, x) = Bytes.buildIn (r, <<x:u8>>)",
      [ "region * u8 -> bytes" ] );
    (* Only a bit string may end inside a byte. *)
    ( "fun f (r : region, x) = Bits.buildIn (r, <<x:u3>>)",
      [ "region * u8 -> bits" ] );
    ( "fun f (w : Buffer.writer, x : int) = Buffer.buildInto (w, <<x:i32le>>)",
      [ "writer * int -> (unit, buildError) result" ] );
    ( "fun f w = case Buffer.buildInto (w, <<1:u8>>) of Ok () => 0 | Err \
       Buffer.TooLarge => 1 | Err Buffer.Full => 2",
      [ "writer -> int" ] );
    (* The names follow the scope rules: open, an alias, a local open. *)
    ("open Bytes fun f (x : u8) = buildHeap <<x:u8>>", [ "u8 -> bytes" ]);
    ( "structure B = Bytes fun f (x : u8) = B.buildHeap <<x:u8>>",
      [ "u8 -> bytes" ] );
    ( "local open Bits in fun f (r : region) = buildIn (r, <<1:u1>>) end",
      [ "region -> bits" ] );
    (* A program's own binding of the name is an ordinary value. *)
    ( "structure Bytes = struct fun buildHeap (x : int) = x + 1 end val n = \
       Bytes.buildHeap 2",
      [ "int -> int"; "int" ] );
    ( "open Bytes fun buildHeap x = x + 1 val n = buildHeap 2",
      [ "int -> int"; "int" ] ) ]

let build_misused name call =
  Printf.sprintf
    "`%s` is a build function, not a value: it stands only applied to its \
     builder, as in `%s`; for a function, write a `fn` around one build, as \
     `fn x => %s`"
    name
    (Printf.sprintf call "<<...>>")
    (Printf.sprintf call "<<x:u8>>")

let stray_builder =
  "a builder stands only as the argument of a build function: \
   `Bytes.buildIn (r, <<...>>)`, `Bits.buildIn (r, <<...>>)`, \
   `Bytes.buildHeap <<...>>` or `Buffer.buildInto (w, <<...>>)`"

let not_whole =
  "the value built is not whole bytes: add `pad` to the next byte boundary, \
   or build with `Bits.buildIn`"

let build_error_cases =
  [ ("val b = <<1:u8>>", "test.sml:1:9: " ^ stray_builder);
    ( "fun f c = if c then <<1:u8>> else <<2:u8>>",
      "test.sml:1:21: " ^ stray_builder );
    (* A program's own function of the name takes no builder. *)
    ( "structure Bytes = struct fun buildHeap (x : int) = x end val b = \
       Bytes.buildHeap <<1:u8>>",
      "test.sml:1:82: " ^ stray_builder );
    ( "val f = Bytes.buildHeap",
      "test.sml:1:9: "
      ^ build_misused "Bytes.buildHeap" "Bytes.buildHeap %s" );
    ( "fun g xs = List.map Bytes.buildHeap xs",
      "test.sml:1:21: "
      ^ build_misused "Bytes.buildHeap" "Bytes.buildHeap %s" );
    ( "val f = Bits.buildIn",
      "test.sml:1:9: " ^ build_misused "Bits.buildIn" "Bits.buildIn (r, %s)" );
    ( "val f = Buffer.buildInto",
      "test.sml:1:9: "
      ^ build_misused "Buffer.buildInto" "Buffer.buildInto (w, %s)" );
    (* A build function's name as a term or a size is no value. *)
    ( "open Bytes val b = Bytes.buildHeap <<buildHeap:u8>>",
      "test.sml:1:38: " ^ build_misused "buildHeap" "buildHeap %s" );
    ( "open Bytes fun f p = Bytes.buildHeap <<p:bytes(buildIn)>>",
      "test.sml:1:48: " ^ build_misused "buildIn" "buildIn (r, %s)" );
    ( "open Bytes val f = buildIn",
      "test.sml:1:20: " ^ build_misused "buildIn" "buildIn (r, %s)" );
    ( "fun f (r : region) = Bytes.buildIn r",
      "test.sml:1:22: "
      ^ build_misused "Bytes.buildIn" "Bytes.buildIn (r, %s)" );
    ( "val b = Bytes.buildIn <<1:u8>>",
      "test.sml:1:9: "
      ^ build_misused "Bytes.buildIn" "Bytes.buildIn (r, %s)" );
    ( "fun f (r : region) = Bytes.buildHeap (r, <<1:u8>>)",
      "test.sml:1:22: "
      ^ build_misused "Bytes.buildHeap" "Bytes.buildHeap %s" );
    ( "fun f (x : bytes) = Bytes.buildHeap x",
      "test.sml:1:21: "
      ^ build_misused "Bytes.buildHeap" "Bytes.buildHeap %s" );
    ( "fun f (w : Buffer.writer) = Buffer.buildInto (w, <<1:u8>>, 2)",
      "test.sml:1:29: "
      ^ build_misused "Buffer.buildInto" "Buffer.buildInto (w, %s)" );
    ( "structure S :> sig val buildHeap : int end = struct open Bytes end",
      "test.sml:1:24: "
      ^ build_misused "buildHeap" "buildHeap %s" );
    ( "val b = Bytes.buildIn (5, <<1:u8>>)",
      "test.sml:1:24: type mismatch in the place a build writes to, a region \
       or a writer: expected region, \
       found int" );
    ( "fun f (r : region) = Buffer.buildInto (r, <<1:u8>>)",
      "test.sml:1:40: type mismatch in the place a build writes to, a region \
       or a writer: expected writer, \
       found region" );
    ( "fun f (x : i8) = Bytes.buildHeap <<(x):u8>>",
      "test.sml:1:37: type mismatch in a builder's term or size and the type \
       it takes: expected u8, found i8" );
    ( "fun f (x : bool) = Bytes.buildHeap <<x:u8>>",
      "test.sml:1:38: `x` has another type than the field takes: convert \
       it, as in `(U16.fromInt n)`" );
    ("val b = Bytes.buildHeap <<1:u3>>", "test.sml:1:25: " ^ not_whole);
    ( "fun f (r : region) = Bytes.buildIn (r, <<1:u3, 0:u4>>)",
      "test.sml:1:40: " ^ not_whole );
    ( "fun f p = Bytes.buildHeap <<p:bytes(zz)>>",
      "test.sml:1:37: this name is not bound" );
    ( "fun f x = region a limit 64 in region b limit 64 in Bytes.buildIn (a, \
       <<x:u8>>) end end",
      "test.sml:1:68: `a` is not the innermost region open here, `b` is: an \
       object placed in an outer region while an inner one is open would be \
       freed with the inner one; allocate in `b`, or end its block first" ) ]

let error_test (text, expected) =
  Alcotest.test_case text `Quick (fun () ->
      Alcotest.(check string) text expected (error_of text))

(* Regions *)

let box = "datatype box = Box of int * int "

(* Programs with region blocks, [at] and region parameters that typing
   accepts, and the types of their binders. *)
let region_cases =
  [ ( box ^ "fun f () = region r limit 64 in case Box (1, 2) at r of Box (a, _) => a end",
      [ "unit -> int" ] );
    ( box
      ^ "fun f () = region r limit 64 in case (Box (1, 2) : box) at r of \
         Box (a, _) => a end",
      [ "unit -> int" ] );
    ( box
      ^ "fun copy x r = Box (x, x) at r \
         fun use () = region r limit 64 in (copy 1 r : box) end",
      [ "int -> region -> box"; "unit -> box" ] );
    ( box
      ^ "fun mk (r : region, n) = Box (n, n) at r \
         fun use () = region r limit 64 in mk (r, 1) end",
      [ "region * int -> box"; "unit -> box" ] );
    ( box
      ^ "fun copy r x = Box (x, x) at r \
         fun use () = region r limit 64 in (copy r) 1 end",
      [ "region -> int -> box"; "unit -> box" ] );
    ( box
      ^ "fun f () = region a limit 64 in region b limit 32 in Box (1, 1) at b \
         end end",
      [ "unit -> box" ] );
    (box ^ "val g = fn (r : region) => Box (1, 2) at r", [ "region -> box" ]);
    ("fun f () = region r limit 0wxFFFFFFFF in 1 :: [] at r end", [ "unit -> int list" ]);
    ("fun f () = region r limit 4 * 1024 in 0 end", [ "unit -> int" ]);
    ("fun f () = region r limit ~1 in 0 end", [ "unit -> int" ]);
    ("fun f n = region r limit n in 0 end", [ "int -> int" ]);
    ("fun f (n : i64) = region r limit n + 1 in 0 end", [ "i64 -> int" ]);
    ( "fun f () = let val n = 0w64 in region r limit n in 0 end end",
      [ "unit -> int" ] );
    ( "fun f () = region r limit 64 in ref 1 at r; (fn x => x + 1) at r end",
      [ "unit -> int -> int" ] );
    ( "fun walk () = 0 \
       fun f () = region r limit 64 in let val w = (fn () => walk ()) at r in \
       w () end end",
      [ "unit -> int"; "unit -> int" ] );
    ( box
      ^ "fun f () = region r limit 64 in let val n = 1 in while false do \
         ignore (Box (n, n) at r); n end end",
      [ "unit -> int" ] ) ]

(* Each rule on regions refused, with its diagnostic. *)
let region_error_cases =
  [ ( "datatype box = Box of int * int fun copy r x = Box (x, x) at r fun id x = x fun f () = region r limit 64 in id copy r 1 end",
      "test.sml:1:112: `copy` takes its region before its last parameter, so a use of it without all its arguments builds a closure that could hold the region: pass every argument in one call, or write a `fn` that takes the region as its parameter" );
    ( "datatype box = Box of int * int fun copy r x = Box (x, x) at r val g = copy",
      "test.sml:1:72: `copy` takes its region before its last parameter, so a use of it without all its arguments builds a closure that could hold the region: pass every argument in one call, or write a `fn` that takes the region as its parameter" );
    ( "datatype box = Box of int * int fun mk (r : region, n) = Box (n, n) at r fun f () = region a limit 64 in region b limit 32 in mk (a, 1) end end",
      "test.sml:1:131: `a` is not the innermost region open here, `b` is: an object placed in an outer region while an inner one is open would be freed with the inner one; allocate in `b`, or end its block first" );
    ( box
      ^ "fun f () = region a limit 64 in region b limit 32 in Box (1, 1) at a \
         end end",
      "test.sml:1:86: `a` is not the innermost region open here, `b` \
       is: an object placed in an outer region while an inner one is \
       open would be freed with the inner one; allocate in `b`, or end \
       its block first" );
    ("fun f () = region r limit 4294967296 in 0 end",
      "test.sml:1:27: this literal is outside the range of int, -2147483648 to 2147483647");
    ("fun f () = region r limit 1.5 in 0 end",
      "test.sml:1:27: no type admits both the limit of this `region` block and this float literal");
    ("fun f () = region r limit \"64\" in 0 end",
      "test.sml:1:27: the limit of this `region` block cannot be of type string");
    ("fun f () = region r limit r in 0 end", "test.sml:1:27: this name is not bound");
    ("fun f () = region r limit 64 in (1, 2) at r end", "test.sml:1:33: `at` places the object that a constructor, `ref` \
       or `fn` builds where it is written, and this expression builds \
       none: a tuple, record, literal or name needs no placement, so \
       write it without `at`; to place what a call builds, pass the \
       region to a function that allocates in it");
    ("fun f () = region r limit 64 in ref 1 at q end", "test.sml:1:33: `q` after `at` is not a region in scope: name the \
       `region` block that encloses this, or the function's region \
       parameter");
    ("fun f () = region r limit 64 in let val rec w = (fn () => 1) at r in w () end end", "test.sml:1:49: the right-hand side of a `val rec` builds nothing \
       to place: declare the function with `fun`, as `fun walk () = \
       ...`, and place a closure over it in a binding of its own, as \
       `val w = (fn () => walk ()) at r`");
    ("fun f () = region r limit 64 in let val s = r in 0 end end", "test.sml:1:45: the region `r` is used here as a value; a region \
       name stands only after `at` and as an argument of a call: pass \
       the region at the call that allocates");
    ( box
      ^ "fun f () = region r limit 64 in let val g = fn x => Box (x, x) at r in \
         g 1 end end",
      "test.sml:1:85: the region `r` belongs to an enclosing function, \
       and a `fn` or `fun` written inside it does not see it: give this \
       function a region parameter and pass the region at its call" );
    ( box
      ^ "fun f () = region r limit 64 in let fun g x = Box (x, x) at r in g 1 \
         end end",
      "test.sml:1:79: the region `r` belongs to an enclosing function, \
       and a `fn` or `fun` written inside it does not see it: give this \
       function a region parameter and pass the region at its call" );
    ( box
      ^ "fun copy r x = Box (x, x) at r \
         fun f () = region r limit 64 in let val g = copy r in g 1 end end",
      "test.sml:1:108: `copy` takes its region before its last \
       parameter, so a use of it without all its arguments builds a \
       closure that could hold the region: pass every argument in one \
       call, or write a `fn` that takes the region as its parameter" );
    (* A type constraint ends an application: [copy r] is given one
       argument, and its closure is applied to [1]. *)
    ( box
      ^ "fun copy r x = Box (x, x) at r \
         fun f () = region r limit 64 in (copy r : int -> box) 1 end",
      "test.sml:1:97: `copy` takes its region before its last \
       parameter, so a use of it without all its arguments builds a \
       closure that could hold the region: pass every argument in one \
       call, or write a `fn` that takes the region as its parameter" );
    ("fun f (a : region, b : region) = 0", "test.sml:1:5: a function takes at most one region parameter: \
       allocate in the innermost region and pass that one alone");
    (box ^ "fun mk (r : region, n) = Box (n, n) at r fun wrap p = mk p", "test.sml:1:83: the type region * int holds `region`, which \
       stands only as the type of a region name and as the argument, or \
       one component of the argument tuple, of a function type: bind \
       the region to a name of its own");
    ("fun k x = 0 fun f () = region r limit 64 in k r end", "test.sml:1:45: a type variable is instantiated here with region, \
       which holds `region`: a polymorphic function or datatype does \
       not take a region; write a function that takes the region as a \
       parameter of its own");
    ("fun id x = x fun f () = region r limit 64 in id r end", "test.sml:1:46: a type variable is instantiated here with region, \
       which holds `region`: a polymorphic function or datatype does \
       not take a region; write a function that takes the region as a \
       parameter of its own");
    ("datatype t = T of region", "test.sml:1:1: the type region holds `region`, which stands only \
       as the type of a region name and as the argument, or one \
       component of the argument tuple, of a function type: bind the \
       region to a name of its own");
    ("fun f (r : region) = r", "test.sml:1:22: the region `r` is used here as a value; a region \
       name stands only after `at` and as an argument of a call: pass \
       the region at the call that allocates");
    ("fun f (r : region) = [r]", "test.sml:1:22: the type region list holds `region`, which stands \
       only as the type of a region name and as the argument, or one \
       component of the argument tuple, of a function type: bind the \
       region to a name of its own") ]

(* Marks *)

(* Programs with [local] marks that typing accepts, and the types of
   their binders: a mark written on a parameter, a component, a result
   and a function type; a [fn] that takes its marks from the type it
   meets, a type written on its parameter without [local] included;
   clauses whose annotations agree on the one mark written; marks
   compared component by component; a mark at a position of data not
   compared. *)
let mark_cases =
  [ ("fun len (s : local string) = 0", [ "local string -> int" ]);
    ("fun len (s : local string list) = 0", [ "local string list -> int" ]);
    ( "fun note (cell : string ref, s : local string) = ()",
      [ "string ref * local string -> unit" ] );
    ( "fun first (a : local string) (b : string) : local string = a",
      [ "local string -> string -> local string" ] );
    ( "fun get {key : local string, count : int} = count",
      [ "{count : int, key : local string} -> int" ] );
    ( "fun run (f : local (string -> int)) = f \"a\"",
      [ "local (string -> int) -> int" ] );
    ("val g : local string -> string = fn s => \"x\"", [ "local string -> string" ]);
    ( "fun len (s : local string) = 0 val both = [len, fn s => 1]",
      [ "local string -> int"; "(local string -> int) list" ] );
    ( "fun app (f : local (string * string) -> int) = f (\"a\", \"b\") \
       val r = app (fn (a : local string, b : local string) => 0)",
      [ "(local (string * string) -> int) -> int"; "int" ] );
    ( "fun app (f : local int -> int) = f 1 val r = app (fn (x : int) => x)",
      [ "(local int -> int) -> int"; "int" ] );
    ( "datatype color = Red | Green \
       fun app (f : local color -> int) = f Red \
       val r = app (fn (c : color) => 0)",
      [ "(local color -> int) -> int"; "int" ] );
    ( "fun app (f : local string -> int) = f \"a\" \
       val r = app (fn (s : string) => 0)",
      [ "(local string -> int) -> int"; "int" ] );
    ( "fun app (f : local (string * string) -> int) = f (\"a\", \"b\") \
       val r = app (fn ((a, b) : string * string) => 0)",
      [ "(local (string * string) -> int) -> int"; "int" ] );
    ( "fun f (s : local string) \"a\" = 0 | f (t : string) _ = 1",
      [ "local string -> string -> int" ] );
    ( "fun f 0 : local string = \"a\" | f _ : string = \"b\"",
      [ "int -> local string" ] );
    (* The replacements for a parameter whose type is a variable, which
       has one mark at every use: a tuple pattern or type on the
       parameter, [fn x => g x] at the use, and [local] on the whole
       tuple. *)
    ( "val r = let val g = fn (a, b) => 0 \
       in (g : local string * string -> int) end",
      [ "local string * string -> int" ] );
    ( "val r = let val g = fn (p : string * string) => 0 \
       in (g : local string * string -> int) end",
      [ "local string * string -> int" ] );
    ( "val r = let val g = fn p => 0 \
       in ((fn x => g x) : local string * string -> int) end",
      [ "local string * string -> int" ] );
    ( "val r = let val g = fn p => 0 \
       in (g : local (string * string) -> int) end",
      [ "local (string * string) -> int" ] );
    (* A known function or a primitive used as a value takes the marks
       of the type expected of it on its spine, by its name or a
       top-level alias of it, and its own marks where nothing fixes
       them, so [h] below still takes a [local] argument. *)
    ( "fun app f = f \"a\" fun len (s : local string) = 0 val r = app len",
      [ "(string -> 'a) -> 'a"; "local string -> int"; "int" ] );
    ( "fun app f = f (ref 1) val r = app !",
      [ "(int ref -> 'a) -> 'a"; "int" ] );
    ( "val deref = ! fun app f = f (ref 1) val r = app deref",
      [ "local 'a ref -> 'a"; "(int ref -> 'a) -> 'a"; "int" ] );
    ( "fun len (s : local string) = 0 \
       fun use (s : local string) = let val h = len in h s end",
      [ "local string -> int"; "local string -> int" ] ) ]

(* Each refusal of a mark, with its diagnostic: two function types whose
   marks differ where the position can hold a reference, a type variable
   counting as one, a written arrow stating its marks; a mark nothing
   determined, unmarked once its declaration ends; [local] where it marks
   no position. *)
let mark_error_cases =
  [ ( "fun app (f : local string -> int) = f \"a\" \
       val r = app ((fn s => 0) : string -> int)",
      "test.sml:1:57: two function types differ in a `local` mark: one has local string where the other has string, and marks must be equal wherever a type can hold a reference: write the same marks on both" );
    ( "fun f (g : local string -> int) = 0 | f (g : string -> int) = 1",
      "test.sml:1:42: two function types differ in a `local` mark: one has local string where the other has string, and marks must be equal wherever a type can hold a reference: write the same marks on both" );
    ( "fun h (f : 'a -> int) (k : local 'a -> int) = [f, k]",
      "test.sml:1:51: two function types differ in a `local` mark: one has 'a where the other has local 'a, and marks must be equal wherever a type can hold a reference: write the same marks on both" );
    (* A type variable stands for every type, so a clash at it counts
       whether or not the value restriction generalized it. *)
    ( "val _ = (fn (f : local 'a -> unit) => ()) ((fn x => ()) : 'a -> unit)",
      "test.sml:1:45: two function types differ in a `local` mark: one has local 'a where the other has 'a, and marks must be equal wherever a type can hold a reference: write the same marks on both" );
    (* A [val] bound to a [fn] is one closure of one type, and a function
       type held at a position of a known function's spine keeps its
       marks: both are compared by equality. *)
    ( "fun app f = f \"a\" val len = fn (s : local string) => 0 val r = app len",
      "test.sml:1:68: two function types differ in a `local` mark: one has string where the other has local string, and marks must be equal wherever a type can hold a reference: write the same marks on both" );
    ( "fun app (f : (string -> int) -> int) = f (fn s => 0) \
       fun twice (g : local string -> int) = g \"a\" val r = app twice",
      "test.sml:1:110: two function types differ in a `local` mark: one has string where the other has local string, and marks must be equal wherever a type can hold a reference: write the same marks on both" );
    ("val x : local string = \"a\"", "test.sml:1:9: `local` stands only on a function type's parameter or result, or on a tuple or record component of one: for a type argument or a constructor field, mark the function's parameter instead, as in `local (string list)`; for an abbreviation, write `type t = string` and mark the function type, `local t`; for a value annotation, drop the mark, since a value's origin is inferred");
    ("val y = (\"a\" : local string)", "test.sml:1:16: `local` stands only on a function type's parameter or result, or on a tuple or record component of one: for a type argument or a constructor field, mark the function's parameter instead, as in `local (string list)`; for an abbreviation, write `type t = string` and mark the function type, `local t`; for a value annotation, drop the mark, since a value's origin is inferred");
    ("fun f (x : (local string) list) = 0", "test.sml:1:13: `local` stands only on a function type's parameter or result, or on a tuple or record component of one: for a type argument or a constructor field, mark the function's parameter instead, as in `local (string list)`; for an abbreviation, write `type t = string` and mark the function type, `local t`; for a value annotation, drop the mark, since a value's origin is inferred");
    ("datatype t = T of local string", "test.sml:1:19: `local` stands only on a function type's parameter or result, or on a tuple or record component of one: for a type argument or a constructor field, mark the function's parameter instead, as in `local (string list)`; for an abbreviation, write `type t = string` and mark the function type, `local t`; for a value annotation, drop the mark, since a value's origin is inferred");
    ("type t = local string", "test.sml:1:10: `local` stands only on a function type's parameter or result, or on a tuple or record component of one: for a type argument or a constructor field, mark the function's parameter instead, as in `local (string list)`; for an abbreviation, write `type t = string` and mark the function type, `local t`; for a value annotation, drop the mark, since a value's origin is inferred");
    ("fun f x = case x of (y : local string) => 0", "test.sml:1:26: `local` stands only on a function type's parameter or result, or on a tuple or record component of one: for a type argument or a constructor field, mark the function's parameter instead, as in `local (string list)`; for an abbreviation, write `type t = string` and mark the function type, `local t`; for a value annotation, drop the mark, since a value's origin is inferred");
    ("fun f (SOME (x : local string)) = 0 | f NONE = 1", "test.sml:1:18: `local` stands only on a function type's parameter or result, or on a tuple or record component of one: for a type argument or a constructor field, mark the function's parameter instead, as in `local (string list)`; for an abbreviation, write `type t = string` and mark the function type, `local t`; for a value annotation, drop the mark, since a value's origin is inferred");
    ("val f = fn (a, b) => 0 | (c, d, e) => 1", "test.sml:1:26: type mismatch in the patterns of a match: expected 'a * 'b, found 'c * 'd * 'e");
    ("val f = fn (x : string) => 0 | (a, b) => 1", "test.sml:1:32: type mismatch in the patterns of a match: expected string, found 'a * 'b");
    ( "fun f 0 : local string * string = (\"\", \"\") \
       | f _ : string * string * string = (\"\", \"\", \"\")",
      "test.sml:1:79: type mismatch in the results of a function's clauses: expected string * string, found string * string * string" ) ]

(* A [let]-bound [fn] used at several types within one declaration: its
   marks are one for all its uses, unlike its type.  The rule: two uses
   must agree on a mark only where the type can hold a reference, so a
   mark at [int] decides nothing, and the order of the uses never changes
   the verdict.  Each program here is accepted, and so is each with its
   two uses swapped (the last two pairs are such swaps).  A use at a
   tuple, at a tuple of another arity and at a type that is no tuple all
   meet the one mark of a parameter whose type is a variable.  The binder
   shows the [fn]'s own marks: unmarked, as the only use at a string
   says. *)
let mark_solving_cases =
  [ ( "val r = let val g = fn p => 0 \
       in ((g : local int * string -> int), (g : int -> int)) end",
      [ "(int * string -> int) * (int -> int)" ] );
    ( "val r = let val g = fn p => 0 \
       in ((g : local int * string -> int), (g : int * int * int -> int)) end",
      [ "(int * string -> int) * (int * int * int -> int)" ] );
    ( "val r = let val g = fn (p : 'a) => 0 \
       in ((g : local int * string -> int), (g : int -> int)) end",
      [ "(int * string -> int) * (int -> int)" ] );
    ( "val r = let val g = fn (x : 'a) => x \
       in ((g : local int -> int), (g : string -> string)) end",
      [ "(int -> int) * (string -> string)" ] );
    ( "val r = let val g = fn (x : 'a) => x \
       in ((g : string -> string), (g : local int -> int)) end",
      [ "(string -> string) * (int -> int)" ] );
    ( "val r = let val id = fn x => x \
       in ((id : string -> string), (id : local int -> int)) end",
      [ "(string -> string) * (int -> int)" ] );
    ( "val r = let val id = fn x => x \
       in ((id : local int -> int), (id : string -> string)) end",
      [ "(int -> int) * (string -> string)" ] ) ]

(* The same uses where the marks differ at a type that can hold a
   reference: refused in either order.  A parameter whose type is a
   variable has one mark for the whole of it, so a use marking one
   component of a tuple of strings meets that one mark twice. *)
let mark_solving_error_cases =
  [ ( "val r = let val g = fn (x : 'a) => 0 \
       in ((g : local string -> int), (g : string -> int)) end",
      "test.sml:1:70: two function types differ in a `local` mark: one has string where the other has local string, and a parameter or result whose type is a type variable has one mark at every use, so write a tuple pattern or tuple type on the parameter to give each component its own mark, write `fn x => g x` at the use, or write `local (string * string)` when every component may be promised" );
    ( "val r = let val g = fn (x : 'a) => 0 \
       in ((g : string -> int), (g : local string -> int)) end",
      "test.sml:1:64: two function types differ in a `local` mark: one has local string where the other has string, and a parameter or result whose type is a type variable has one mark at every use, so write a tuple pattern or tuple type on the parameter to give each component its own mark, write `fn x => g x` at the use, or write `local (string * string)` when every component may be promised" );
    ( "val r = let val g = fn p => 0 in (g : local string * string -> int) end",
      "test.sml:1:35: two function types differ in a `local` mark: one has string where the other has local string, and a parameter or result whose type is a type variable has one mark at every use, so write a tuple pattern or tuple type on the parameter to give each component its own mark, write `fn x => g x` at the use, or write `local (string * string)` when every component may be promised" ) ]

(* Bounds *)

(* [count] declarations, each a list of the one before: the last type is
   nested [count] deep. *)
let deep_chain count =
  let buffer = Buffer.create (count * 24) in
  Buffer.add_string buffer "val x0 = 1\n";
  for index = 1 to count do
    Printf.bprintf buffer "val x%d = [x%d]\n" index (index - 1)
  done;
  Buffer.contents buffer

let too_deep () =
  let diagnostic = error_of (deep_chain (Types.max_depth + 10)) in
  let expected =
    Printf.sprintf "a type here is nested more than %d deep" Types.max_depth
  in
  Alcotest.(check bool)
    diagnostic
    true
    (String.ends_with ~suffix:expected diagnostic)

let deep_but_within () =
  Alcotest.(check int)
    "binders"
    1001
    (List.length (types_of (deep_chain 1000)))

(* Each application of [d] doubles the tree its type spells while the
   program grows by a constant: checking the argument walks all of it. *)
let too_much_work () =
  let applications = 100 in
  let text =
    "fun d z = (z, z)\nval x = "
    ^ String.concat "" (List.init applications (fun _ -> "d ("))
    ^ "1"
    ^ String.make applications ')'
  in
  let diagnostic = error_of text in
  Alcotest.(check bool)
    diagnostic
    true
    (String.ends_with ~suffix:"a type grows too large" diagnostic)

(* Each abbreviation pairs the one before with itself: the last stands for
   a tree of 2^60 leaves, held in shared parts; binding a variable to it
   walks all of them. *)
let doubling_abbreviations () =
  let buffer = Buffer.create 2048 in
  Buffer.add_string buffer "type t0 = int\n";
  for index = 1 to 60 do
    Printf.bprintf buffer "type t%d = t%d * t%d\n" index (index - 1) (index - 1)
  done;
  Buffer.add_string buffer "fun f (x : t60) = x\n";
  let diagnostic = error_of (Buffer.contents buffer) in
  Alcotest.(check bool)
    diagnostic
    true
    (String.ends_with ~suffix:"a type grows too large" diagnostic)

(* The same with a parameter at every leaf, so each expansion copies the
   tree it reaches: the budget stops it. *)
let doubling_parameterized_abbreviations () =
  let buffer = Buffer.create 2048 in
  Buffer.add_string buffer "type 'a t0 = 'a * 'a\n";
  for index = 1 to 40 do
    Printf.bprintf buffer "type 'a t%d = 'a t%d t%d\n" index (index - 1)
      (index - 1)
  done;
  Buffer.add_string buffer "val x : int t40 = 1\n";
  let diagnostic = error_of (Buffer.contents buffer) in
  Alcotest.(check bool)
    diagnostic
    true
    (String.ends_with ~suffix:"a type grows too large" diagnostic)

(* [count] abbreviations, each pairing the one before with itself through
   a parameterized abbreviation, then [use]: the last abbreviation stands
   for a tree of 2^count leaves held in [count] shared parts. *)
let doubling_through_pair count use =
  let buffer = Buffer.create 2048 in
  Buffer.add_string buffer "type 'a p = 'a * 'a\ntype t0 = int\n";
  for index = 1 to count do
    Printf.bprintf buffer "type t%d = t%d p\n" index (index - 1)
  done;
  Buffer.add_string buffer use;
  Buffer.contents buffer

(* [check ()], which fails if it takes over [limit] seconds of processor
   time, [what] naming it. *)
let within_seconds limit what check =
  let start = Sys.time () in
  check ();
  let seconds = Sys.time () -. start in
  if seconds > limit then Alcotest.failf "%s took %.1f s" what seconds

let within_two_seconds what check = within_seconds 2.0 what check

(* Sealing such a type behind an abstract one checks its representation
   against the rules on regions.  The check reads each shared part once,
   so the 2^40 leaves cost the time of 41 parts; reading the type as a
   tree takes hours. *)
let doubling_sealed () =
  within_two_seconds "sealing a doubled type" (fun () ->
      ignore
        (typed_exn
           (doubling_through_pair 40
              "structure M :> sig type t end = struct type t = t40 end\n")))

(* Each signature includes the one before twice, so the last holds 2^40
   specifications: the work bound stops its elaboration. *)
let doubling_includes () =
  let buffer = Buffer.create 2048 in
  Buffer.add_string buffer "signature S0 = sig end\n";
  for index = 1 to 40 do
    Printf.bprintf buffer "signature S%d = sig include S%d S%d end\n" index
      (index - 1) (index - 1)
  done;
  let diagnostic = error_of (Buffer.contents buffer) in
  Alcotest.(check bool)
    diagnostic
    true
    (String.ends_with ~suffix:"a type grows too large" diagnostic)

(* A signature [first], then [levels] more, each holding the one before in
   two structures. *)
let doubling_structures first levels =
  let buffer = Buffer.create 65536 in
  Printf.bprintf buffer "signature S0 = sig %s end\n" first;
  for index = 1 to levels do
    Printf.bprintf buffer
      "signature S%d = sig structure A : S%d structure B : S%d end\n" index
      (index - 1) (index - 1)
  done;
  Buffer.contents buffer

let numbered count separator name =
  String.concat separator (List.init count name)

(* One specification of 2,000 parts of any kind, doubled, meets
   the work bound within seconds: each of them is charged, not only the
   specification that holds them. *)
let doubling_large_signatures () =
  let refused ?(levels = 13) what first =
    within_seconds 30.0 what (fun () ->
        let diagnostic = error_of (doubling_structures first levels) in
        Alcotest.(check bool)
          diagnostic
          true
          (String.ends_with ~suffix:"a type grows too large" diagnostic))
  in
  refused "doubled constructors"
    ("datatype d = " ^ numbered 2000 " | " (Printf.sprintf "C%d"));
  refused "a doubled value of a large type"
    ("val x : " ^ numbered 2000 " * " (fun _ -> "int"));
  refused "a doubled value of many type variables"
    ("val x : " ^ numbered 2000 " * " (Printf.sprintf "'a%d"));
  refused "a doubled type of many parameters"
    (Printf.sprintf "type (%s) t" (numbered 2000 ", " (Printf.sprintf "'a%d")));
  (* Ten levels meet the bound only when the labels are charged besides
     the types of their fields. *)
  refused ~levels:10 "a doubled function of a large record"
    (Printf.sprintf "val x : {%s} -> int"
       (numbered 2000 ", " (Printf.sprintf "a%d : {}")))

(* The type variables of a value specification are collected in one pass
   over its type, however deep they stand: a pass that copies them at each
   level takes ten times as long. *)
let doubling_deep_variables () =
  let variables = numbered 3000 " * " (fun _ -> "'a") in
  let nested =
    String.make 901 '(' ^ variables ^ ")"
    ^ String.concat "" (List.init 900 (fun _ -> " * int)"))
  in
  within_seconds 5.0 "doubled deep type variables" (fun () ->
      ignore (typed_exn (doubling_structures ("val x : " ^ nested) 8)))

(* A name of 2,000 qualifiers, looked up at 2^14 uses, meets the work
   bound: each qualifier is charged. *)
let doubling_long_paths () =
  let depth = 2000 in
  let buffer = Buffer.create 65536 in
  Buffer.add_string buffer "structure P0 = struct type t = int end\n";
  for index = 1 to depth do
    Printf.bprintf buffer "structure P%d = struct structure s = P%d end\n"
      index (index - 1)
  done;
  let path = numbered depth "." (fun _ -> "s") in
  Buffer.add_string buffer
    (doubling_structures (Printf.sprintf "type u = P%d.%s.t" depth path) 13);
  within_seconds 30.0 "a doubled long path" (fun () ->
      let diagnostic = error_of (Buffer.contents buffer) in
      Alcotest.(check bool)
        diagnostic
        true
        (String.ends_with ~suffix:"a type grows too large" diagnostic))

(* 2^12 abstract types in one structure of a 100,000-character name share
   it: a copy for each would take 400 MB. *)
let long_names_shared () =
  let levels = 12 in
  let buffer = Buffer.create 200_000 in
  Buffer.add_string buffer (doubling_structures "type t" levels);
  Buffer.add_string buffer "structure B0 = struct type t = int end\n";
  for index = 1 to levels do
    Printf.bprintf buffer
      "structure B%d = struct structure A = B%d structure B = B%d end\n" index
      (index - 1) (index - 1)
  done;
  Printf.bprintf buffer "structure %s :> S%d = B%d\n"
    (String.make 100_000 'N') levels levels;
  let before = Gc.allocated_bytes () in
  ignore (typed_exn (Buffer.contents buffer));
  let megabytes = (Gc.allocated_bytes () -. before) /. 1e6 in
  if megabytes > 200.0 then
    Alcotest.failf "the names took %.0f MB" megabytes

(* An [include] binds and checks again each name it brings, and is
   charged for them, so a chain of them meets the bound. *)
let including_chain () =
  let buffer = Buffer.create 65536 in
  Printf.bprintf buffer "signature S0 = sig %s end\n"
    (numbered 2000 " " (Printf.sprintf "type t%d"));
  for index = 1 to 100 do
    Printf.bprintf buffer "signature S%d = sig include S%d end\n" index
      (index - 1)
  done;
  within_seconds 30.0 "a chain of includes" (fun () ->
      let diagnostic = error_of (Buffer.contents buffer) in
      Alcotest.(check bool)
        diagnostic
        true
        (String.ends_with ~suffix:"a type grows too large" diagnostic))

(* A signature's types and structures are bound once, however many
   signatures hold it in one another's [structure] specifications. *)
let nested_signatures () =
  let buffer = Buffer.create 65536 in
  Printf.bprintf buffer "signature S0 = sig %s end\n"
    (numbered 500 " " (Printf.sprintf "type t%d"));
  for index = 1 to 300 do
    Printf.bprintf buffer "signature S%d = sig structure A : S%d end\n" index
      (index - 1)
  done;
  within_two_seconds "nesting a large signature" (fun () ->
      ignore (typed_exn (Buffer.contents buffer)))

(* A constructor's argument type is checked against the same rules. *)
let doubling_constructor_argument () =
  within_two_seconds "a constructor of a doubled type" (fun () ->
      ignore (typed_exn (doubling_through_pair 40 "datatype d = D of t40\n")))

(* A type nested deeper than any walk of a type may go, made of one
   abbreviation per level and sealed: the seal's check refuses it at the
   specification it meets instead of walking past the depth the native
   stack is sized for. *)
let deep_sealed () =
  let depth = Types.max_depth + 10 in
  let buffer = Buffer.create 65536 in
  Buffer.add_string buffer "type t0 = int\n";
  for index = 1 to depth do
    Printf.bprintf buffer "type t%d = t%d list\n" index (index - 1)
  done;
  Printf.bprintf buffer
    "structure M :> sig type t end = struct type t = t%d end\n" depth;
  Alcotest.(check string)
    "refused"
    (Printf.sprintf
       "test.sml:%d:25: a type here is nested more than %d deep"
       (depth + 2) Types.max_depth)
    (error_of (Buffer.contents buffer))

(* An eqtype whose representation, at its parameter, holds 2^18 leaves:
   each [=] on it chooses its operation from the head of the
   representation alone, never building the tree. *)
let doubling_eqtype_equality () =
  let representation =
    "'a" ^ String.concat "" (List.init 18 (fun _ -> " p")) ^ " e"
  in
  let uses = String.concat ", " (List.init 1000 (fun _ -> "M.x = M.x")) in
  let text =
    Printf.sprintf
      "type 'a p = 'a * 'a\n\
       datatype 'a e = A | B\n\
       structure M :> sig eqtype 'a t val x : int t end =\n\
      \  struct type 'a t = %s val x = A end\n\
       val b = (%s)\n"
      representation uses
  in
  within_two_seconds "equality on a doubled eqtype" (fun () ->
      ignore (typed_exn text))

(* A datatype of many parameters and many constructors: its constructors
   share the parameters, so typing takes time in proportion to the
   source, not to their product. *)
let wide_datatype () =
  let count = 5000 in
  let names prefix =
    List.init count (fun index -> Printf.sprintf "%s%d" prefix index)
  in
  let text =
    Printf.sprintf "datatype (%s) t = %s\nval x = C0"
      (String.concat ", " (names "'a"))
      (String.concat " | " (names "C"))
  in
  Alcotest.(check int) "binders" 1 (List.length (types_of text))

(* Deciding the positions of a record's fields costs time near linear in
   its width, on source a compiler takes from anyone: a record expression
   and a record pattern of 40,000 fields each (the source just under its
   1 MiB bound), with the Basis, type within two seconds of processor
   time, about half a second on a development host.  A lookup that scans
   the record type once per field takes about 1.6 billion label compares
   here, over seven seconds. *)
let wide_record () =
  let count = 40_000 in
  let fields value =
    String.concat ", "
      (List.init count (fun index -> Printf.sprintf "f%d = %s" index value))
  in
  let text =
    Printf.sprintf "val r = {%s}\nval {%s} = r" (fields "0") (fields "_")
  in
  let start = Sys.time () in
  let binders = List.length (types_of text) in
  let seconds = Sys.time () -. start in
  Alcotest.(check int) "binders" 2 binders;
  if seconds > 2.0 then
    Alcotest.failf "typing a record of %d fields took %.1f s" count seconds

(* Typing a body ascribed a signature takes time near linear in its
   items: each item closes on its own, and the marks of the binders the
   signature names wait for the matching without being visited again.
   20,000 items, each named by the signature (the source under its 1 MiB
   bound), with the Basis, type within two seconds of processor time.  A
   close per item that rescans what the body made before it took about a
   minute for 40,000 items. *)
let large_sealed_body () =
  let count = 20_000 in
  let each format = String.concat " " (List.init count format) in
  let text =
    Printf.sprintf "structure M :> sig %s end = struct %s end"
      (each (Printf.sprintf "val v%d : 'a -> 'a"))
      (each (Printf.sprintf "val v%d = fn x => x"))
  in
  let start = Sys.time () in
  let binders = List.length (types_of text) in
  let seconds = Sys.time () -. start in
  Alcotest.(check int) "binders" count binders;
  if seconds > 2.0 then
    Alcotest.failf "typing a sealed body of %d items took %.1f s" count
      seconds

(* [val ('a0, ..., 'a<n-1>) x0 = 1 and ... and x<k-1> = 1]. *)
let listed_declaration ~names ~bindings =
  Printf.sprintf "val (%s) %s"
    (String.concat ", " (List.init names (Printf.sprintf "'a%d")))
    (String.concat " and "
       (List.init bindings (Printf.sprintf "x%d = 1")))

(* The type variables listed after a [val] take time near linear in the
   list: 80,000 names (the source under its 1 MiB bound), with the Basis,
   type within two seconds of processor time.  A membership test that
   scans the list per name takes about a minute here. *)
let long_type_variable_list () =
  let text = listed_declaration ~names:80_000 ~bindings:1 in
  let start = Sys.time () in
  let binders = List.length (types_of text) in
  let seconds = Sys.time () -. start in
  Alcotest.(check int) "binders" 1 binders;
  if seconds > 2.0 then
    Alcotest.failf "typing a list of 80000 type variables took %.1f s"
      seconds

(* Each binding of a [val ... and ...] binds the whole list afresh, so the
   variables made grow with the product of the two lengths, 16 million
   here, from source of about 100 KiB.  Each variable made is a step of
   the work bound, and so is checking that its binding generalizes it:
   two steps each, past the bound, where one each stays within it. *)
let listed_type_variables_bound () =
  let diagnostic =
    error_of (listed_declaration ~names:4000 ~bindings:4000)
  in
  Alcotest.(check bool)
    diagnostic
    true
    (String.ends_with ~suffix:"a type grows too large" diagnostic)

(* The steps the regularity check takes on the datatype declaration of
   [text]. *)
let regular_steps text =
  let datatypes (dec : Typed_tree.dec) =
    match dec.desc with
    | Datatype datatypes -> Some datatypes
    | Val _ | Fun _ | Local _ -> None
  in
  match List.find_map datatypes (typed_exn text) with
  | Some datatypes ->
      (match Regular.check (Types.start ()) datatypes with
      | Within { growth; steps } ->
          Alcotest.(check bool) "regular" true (Option.is_none growth);
          steps
      | Beyond _ -> Alcotest.fail "beyond a bound")
  | None -> Alcotest.fail "expected a datatype declaration"

(* The regularity check visits each part of a constructor's argument once
   (linear in the declaration).  [p] pairs its argument with
   itself, so [int p ... p] of 30 [p]'s is a tree of 2^31 - 1 nodes but 31
   parts, each pair meeting its one part twice: 62 visits with [Leaf]'s
   [t], each a step, and at most one comparison of parts for
   each.  A walk of the tree takes about a minute here. *)
let regular_shared_parts () =
  let ps = String.concat " " (List.init 30 (fun _ -> "p")) in
  let text =
    Printf.sprintf
      "type 'a p = 'a * 'a\ndatatype t = Pairs of int %s | Leaf of t" ps
  in
  let steps = regular_steps text in
  if steps > 124 then
    Alcotest.failf "the check took %d steps, at most 124 expected" steps

(* One table of parts serves the whole declaration: a closed abbreviation
   of 21 parts used by 1,000 constructors is walked once, then met once
   per constructor (linear in the declaration), not walked
   again for each. *)
let regular_closed_abbreviation () =
  let constructors = 1000 in
  let ps = String.concat " " (List.init 20 (fun _ -> "p")) in
  let text =
    Printf.sprintf "type 'a p = 'a * 'a\ntype q = int %s\ndatatype t = %s" ps
      (String.concat " | "
         (List.init constructors (fun index ->
              Printf.sprintf "C%d of q" index)))
  in
  let steps = regular_steps text in
  let most = 4 * (21 + constructors) in
  if steps > most then
    Alcotest.failf "the check took %d steps, at most %d expected" steps most

(* A parameter passed on unchanged costs a step for each use, not a scan
   of the parameters for each: 2,000 parameters, the last passed at every
   position. *)
let regular_one_parameter_reused () =
  let count = 2000 in
  let parameters = List.init count (fun index -> Printf.sprintf "'a%d" index) in
  let text =
    Printf.sprintf "datatype (%s) t = A of (%s) t | B"
      (String.concat ", " parameters)
      (String.concat ", " (List.init count (fun _ -> "'a1999")))
  in
  let steps = regular_steps text in
  let most = 10 * count in
  if steps > most then
    Alcotest.failf "the check took %d steps, at most %d expected" steps most

(* [text] is refused at the typing budget's bound, well within [seconds]. *)
let refused_at_budget text seconds =
  let start = Sys.time () in
  let diagnostic = error_of text in
  let taken = Sys.time () -. start in
  Alcotest.(check bool)
    diagnostic true
    (String.ends_with ~suffix:"a type grows too large" diagnostic);
  if taken > seconds then
    Alcotest.failf "the refusal took %.1f s, under %.1f s expected" taken
      seconds

(* Parts of one shape too deep for [Hashtbl.hash] to tell apart share a
   bucket of the check's table, so each new one is compared with all
   before it: 500 chains [int p ... p] of 100 [p]'s written out
   separately are 50,000 parts and about 1.25e9 comparisons, which the
   check charges to the typing budget and so refuses.  Uncharged, they
   took several seconds here. *)
let regular_same_shaped_parts () =
  let chain = "(int " ^ String.concat " " (List.init 100 (fun _ -> "p")) ^ ")" in
  refused_at_budget
    (Printf.sprintf "type 'a p = 'a * 'a\ndatatype t = A of %s"
       (String.concat " * " (List.init 500 (fun _ -> chain))))
    2.0

(* The check finds a parameter's node by comparing it with the
   datatype's parameters in turn, and the parameters, alike in shape,
   share a bucket of its table of parts: 8,000 parameters each used once
   are 3.2e7 comparisons of each kind, either past the typing budget. *)
let regular_many_parameters () =
  let parameters = List.init 8000 (fun index -> Printf.sprintf "'a%d" index) in
  refused_at_budget
    (Printf.sprintf "datatype (%s) t = A of %s"
       (String.concat ", " parameters)
       (String.concat " * " parameters))
    2.0

(* The typed tree *)

let definition_of (dec : Typed_tree.dec) =
  match dec.desc with
  | Val [ { definition; _ } ] -> definition
  | Val _ | Fun _ | Datatype _ | Local _ ->
      Alcotest.fail "expected one val binding"

let only_definition text =
  match typed_exn text with
  | [ dec ] -> definition_of dec
  | _ -> Alcotest.fail "expected one declaration"

(* The operations the checks below name, each at the type typing decided
   for it. *)
let named_operations : (Primitive.t * string) list =
  let less_than (at : Types.integer) : Primitive.t =
    Overloaded
      (Operator
         (Ordering
            { ordering = Less_than; at = Ordered_number (Integer_number at) }))
  in
  [ (less_than I32, "less than at int");
    (less_than U32, "less than at u32");
    (Overloaded (Negate (Float_number F64)), "negation at real");
    ( Overloaded
        (Operator (Equality { equality = Equal_to; at = Equal_constructor })),
      "equality at an enumeration" );
    ( Overloaded
        (Operator (Equality { equality = Not_equal_to; at = Equal_unit })),
      "inequality at unit" ) ]

(* What an applied expression is, in words, for the checks below. *)
let head (exp : Typed_tree.exp) =
  match exp.desc with
  | Var var -> "binder " ^ Value_var.name var
  | Con con -> "constructor " ^ con.name
  | Operation operation ->
      Option.value ~default:"another operation"
        (List.assoc_opt operation named_operations)
  | Literal _ | Select _ | Tuple _ | Record _ | Sequence _ | List _ | Let _
  | Apply _ | Andalso _ | Orelse _ | If _ | While _ | Case _ | Fn _ | Region_block _ | At _ | Build _
  | Parse _ ->
      "another expression"

let application (exp : Typed_tree.exp) =
  match exp.desc with
  | Apply { func; arg } -> (func, arg)
  | Literal _ | Var _ | Con _ | Operation _ | Select _ | Tuple _
  | Record _ | Sequence _ | List _ | Let _ | Andalso _ | Orelse _
  | If _ | While _ | Case _ | Fn _ | Region_block _ | At _ | Build _
  | Parse _ ->
      Alcotest.fail "not an application"

(* An infix application is the operator's fixed meaning, at its type,
   applied to the pair of operands. *)
let meaning_cases =
  [ ("val x = [1] @ [2]", "binder append", "int list * int list -> int list");
    ("val x = 1 :: [2]", "constructor ::", "int * int list -> int list");
    ("val x = 1 < 2", "less than at int", "int * int -> bool");
    ("val x = 0w1 < 2", "less than at u32", "u32 * u32 -> bool");
    ("val x = ~ 1.5", "negation at real", "real -> real");
    ("val x = true = false", "equality at an enumeration", "bool * bool -> bool");
    ("val x = () <> ()", "inequality at unit", "unit * unit -> bool") ]

let meaning_test (text, expected_head, expected_type) =
  Alcotest.test_case text `Quick (fun () ->
      let func, arg = application (only_definition text) in
      Alcotest.(check string) "meaning" expected_head (head func);
      Alcotest.(check string) "type" expected_type (describe_one func.ty);
      match Types.view func.ty with
      | Function { domain; _ } ->
          Alcotest.(check string)
            "operand pair"
            (describe_one domain)
            (describe_one arg.ty)
      | Variable _ | Constructed _ | Tuple _ | Record _ ->
          Alcotest.fail "not a function")

(* Every type in a typed tree, for the check that typing leaves none open
   (only variables some scheme quantifies). *)
let rec exp_types (exp : Typed_tree.exp) =
  exp.ty :: exp_part_types exp.desc

and exp_part_types : Typed_tree.exp_desc -> Types.t list = function
  | Literal _ | Var _ | Con _ | Operation _ -> []
  | Tuple exps | Sequence exps | List exps -> List.concat_map exp_types exps
  | Select { record; _ } -> exp_types record
  | Record fields ->
      List.concat_map
        (fun { Typed_tree.value; _ } -> exp_types value)
        fields
  | Let { decs; body } -> List.concat_map dec_types decs @ exp_types body
  | Apply { func = left; arg = right }
  | Andalso { left; right }
  | Orelse { left; right }
  | While { condition = left; body = right } ->
      exp_types left @ exp_types right
  | If { condition; consequent; alternative } ->
      List.concat_map exp_types [ condition; consequent; alternative ]
  | Case { subject; rules; written = _ } ->
      exp_types subject @ List.concat_map rule_types rules
  | Fn rules -> List.concat_map rule_types rules
  | Region_block { body; _ } -> exp_types body
  | At { exp; _ } -> exp_types exp
  | Build { destination; segments } ->
      List.concat_map exp_types
        (Typed_tree_walk.build_exps destination segments)
  | Parse { subject; layout; on_done; on_need; on_bad; _ } ->
      layout.ty :: List.concat_map exp_types [ subject; on_done; on_need; on_bad ]

and rule_types ({ pat; guard; body } : Typed_tree.rule) =
  pat_types pat
  @ List.concat_map exp_types (Option.to_list guard)
  @ exp_types body

and pat_types (pat : Typed_tree.pat) =
  pat.ty
  ::
  (match pat.desc with
  | Pat_wildcard | Pat_literal _ | Pat_bind _ | Pat_con { arg = None; _ } ->
      []
  | Pat_con { arg = Some inner; _ } | Pat_as { pat = inner; _ } ->
      pat_types inner
  | Pat_tuple pats | Pat_list pats -> List.concat_map pat_types pats
  | Pat_record fields ->
      List.concat_map
        (fun { Typed_tree.value; _ } -> pat_types value)
        fields
  | Pat_bits { fields; _ } -> List.map snd (Typed_tree_walk.bit_binders fields))

and dec_types (dec : Typed_tree.dec) =
  match dec.desc with
  | Val bindings ->
      List.concat_map
        (fun ({ pattern; definition; _ } : Typed_tree.val_binding) ->
          pat_types pattern @ exp_types definition)
        bindings
  | Fun { functions; _ } -> List.concat_map function_types functions
  | Datatype _ -> []
  | Local { hidden; visible } -> List.concat_map dec_types (hidden @ visible)

and function_types (f : Typed_tree.function_binding) =
  f.function_ty
  :: List.concat_map
       (fun (clause : Typed_tree.clause Ast.node) ->
         List.concat_map pat_types clause.desc.params
         @ exp_types clause.desc.clause_body)
       f.clauses

let closed_test (text, _) =
  Alcotest.test_case text `Quick (fun () ->
      let cx = Types.start () in
      List.iter
        (fun ty ->
          match Types.undetermined cx ty with
          | Within false -> ()
          | Within true -> Alcotest.fail ("open type " ^ describe_one ty)
          | Beyond _ -> Alcotest.fail "beyond a bound")
        (List.concat_map dec_types (typed_exn text)))

(* Typing answers every generated tree, with no exception, and twice the
   same; generated names are mostly unbound, so most answers are errors,
   reached through every construct the generator writes. *)
let answer program =
  match Basis_fixture.infer program with
  | Ok typed ->
      String.concat "; "
        (List.concat_map binder_types (Basis_fixture.program_part typed))
  | Error error -> Type_error.describe error

let generated_answers =
  QCheck2.Test.make
    ~name:"typing answers a generated tree, the same each time"
    ~count:2_000
    ~print:Pretty.program
    Ast_gen.program
    (fun program ->
      String.equal (answer program) (answer program))

(* Structures and the initial basis *)

(* The types of the binders, structure bodies in place (binder_types). *)
let structure_cases =
  [ ( "structure A = struct val x = 1 fun f y = y + x end val z = A.f A.x",
      [ "int"; "int -> int"; "int" ] );
    (* Nested structures and a qualified path. *)
    ( "structure A = struct structure B = struct val x = #\"c\" end end \
       val y = A.B.x",
      [ "char"; "char" ] );
    (* Another name for a structure. *)
    ( "structure A = struct val x = 1 end structure L = A val y = L.x",
      [ "int"; "int" ] );
    (* Qualified type names and constructors, in types, expressions and
       patterns. *)
    ( "structure S = struct datatype t = C of int | D type u = t list end \
       val v : S.u = [S.C 1, S.D] fun g (S.C n) = n | g S.D = 0",
      [ "t list"; "t -> int" ] );
    (* `open` brings values, constructors and types into scope. *)
    ( "structure A = struct val x = 1 datatype t = K end open A \
       val y : t * int = (K, x)",
      [ "int"; "t * int" ] );
    ( "structure A = struct val x = 1 end val n = let open A in x + 1 end",
      [ "int"; "int" ] );
    (* A structure's body sees the scope around it and its own earlier
       declarations; a later structure of one name shadows the earlier;
       a value and a structure may have one name. *)
    ( "val k = true structure A = struct val x = k val y = x end",
      [ "bool"; "bool"; "bool" ] );
    ( "structure A = struct val x = 1 end structure A = struct val x = \"s\" \
       end val y = A.x",
      [ "int"; "string"; "string" ] );
    ( "val a = 1 structure a = struct val a = true end val p = (a, a.a)",
      [ "int"; "bool"; "int * bool" ] );
    (* `structure ... and ...`: each body sees the scope before the
       declaration, not the other. *)
    ( "structure A = struct val x = 1 end structure A = struct val x = true \
       end and B = struct val y = A.x end",
      [ "int"; "bool"; "int" ] );
    (* Each item of a structure is a top-level declaration: overloads
       settle at its own end. *)
    ( "structure A = struct val add = op + val n = add (1, 2) end",
      [ "int * int -> int"; "int" ] );
    (* A structure in a [local]: a helper shared by two public structures. *)
    ( "local fun crc8 x = x + 1 in structure SensorA = struct val a = crc8 1 \
       end structure SensorB = struct val b = crc8 2 end end \
       val c = SensorA.a + SensorB.b",
      [ "int -> int"; "int"; "int"; "int" ] );
    ("local structure A = struct end in end", []);
    (* A hidden structure's items close with the [local]: the visible part
       fixes [twice] at [u32] before [int] would default it. *)
    ( "local structure A = struct fun twice x = x + x end in \
       val n = A.twice 0w3 end",
      [ "u32 -> u32"; "u32" ] );
    (* A [local] nested in a top-level [local] closes with the outer one;
       [open] of a hidden structure. *)
    ( "local local structure H = struct fun dbl x = x + x end in \
       structure V = struct val f = H.dbl end end in open V \
       val m = f 0w1 end",
      [ "u32 -> u32"; "u32 -> u32"; "u32" ] );
    (* A [local] inside a structure: one item of the structure. *)
    ( "structure S = struct local structure H = struct fun dbl x = x + x end \
       in val m = H.dbl 0w2 end end val z = S.m",
      [ "u32 -> u32"; "u32"; "u32" ] );
    (* A hidden binding that no visible one reaches needs no check. *)
    ( "local structure A = struct val f = (fn x => x) (fn y => y) end in \
       val n = 1 end",
      [ "unit -> unit"; "int" ] );
    (* The initial basis's datatypes. *)
    ( "val a = SOME 1 val b = NONE val c : (int, string) result = Ok 1 \
       val d = Err \"e\"",
      [ "int option"; "'a option"; "(int, string) result";
        "('a, string) result" ] );
    (* A program may declare `option`'s constructors again, as in SML. *)
    ( "datatype 'a option = NONE | SOME of 'a val x = SOME 1",
      [ "int option" ] ) ]

let unbound_structure = "this structure name is not bound"

let nested_structure =
  "a structure is declared only among the declarations of a program or of \
   a structure, or in a `local` among them, not inside `let`"

let structure_error_cases =
  [ ("val x = A.y", "test.sml:1:9: " ^ unbound_structure);
    ( "structure A = struct end val x = A.y",
      "test.sml:1:34: this name is not bound" );
    ( "structure A = struct val x = y val y = 1 end",
      "test.sml:1:30: this name is not bound" );
    ("open B", "test.sml:1:6: " ^ unbound_structure);
    ("structure L = M", "test.sml:1:11: " ^ unbound_structure);
    ("val x : A.t = 1", "test.sml:1:9: " ^ unbound_structure);
    ( "structure A = struct end val x : A.t = 1",
      "test.sml:1:34: this type name is not bound" );
    ( "structure A = struct val x = 1 end val A.x = 2",
      "test.sml:1:40: a qualified name in a pattern must name a \
       constructor: a pattern binds a variable only by a name without a \
       structure" );
    ( "structure A = struct end and A = struct end",
      "test.sml:1:30: this structure name is bound twice in one \
       declaration" );
    ( "val x = let structure A = struct end in 1 end",
      "test.sml:1:13: " ^ nested_structure );
    ( "val x = let local structure A = struct end in end in 1 end",
      "test.sml:1:19: " ^ nested_structure );
    (* A structure a [local] declares makes its bindings visible where the
       visible part names it, opens it or declares it: each is checked as
       a binding of the [local]. *)
    ( "local structure A = struct val f = (fn x => x) (fn y => y) end in \
       structure B = A end",
      "test.sml:1:32: " ^ not_fixed_binding "'a -> 'a"
      ^ ", or a function written `fun f x = ...`, which generalizes" );
    ( "local structure A = struct val f = (fn x => x) (fn y => y) end in \
       open A end",
      "test.sml:1:32: " ^ not_fixed_binding "'a -> 'a"
      ^ ", or a function written `fun f x = ...`, which generalizes" );
    ( "local in structure A = struct val f = (fn x => x) (fn y => y) end end",
      "test.sml:1:35: " ^ not_fixed_binding "'a -> 'a"
      ^ ", or a function written `fun f x = ...`, which generalizes" );
    (* The items of a structure close one by one: [add] is [int] by
       default before [n] uses it at [u32]. *)
    ( "structure A = struct val add = op + val n = add (0w1, 0w2) end",
      "test.sml:1:49: type mismatch in the argument of an application: \
       expected int * int, found u32 * u32" );
    ("datatype t = nil", "test.sml:1:14: " ^ initial_rebound) ]

(* `@` is the Basis's own `List.append`, whatever `List` means where it is
   written. *)
let append_ignores_user_list () =
  let closed =
    match
      Basis_fixture.closed
        (parse_exn
           "structure List = struct fun append (x, y) = x end val z = [1] @ \
            [2]")
    with
    | Ok closed -> closed
    | Error error -> Alcotest.fail (Type_error.describe error)
  in
  match
    (List.rev closed.typed, Basis_fixture.basis_binder closed ~structure:"List" "append")
  with
  | last :: _, Some basis_append -> (
      let func, _ = application (definition_of last) in
      Alcotest.(check string)
        "type"
        "int list * int list -> int list"
        (describe_one func.ty);
      match func.desc with
      | Var var ->
          Alcotest.(check bool)
            "the Basis's binder"
            true
            (Value_var.equal var basis_append)
      | Literal _ | Con _ | Operation _ | Select _ | Tuple _ | Record _
      | Sequence _ | List _ | Let _ | Apply _ | Andalso _ | Orelse _ | If _
      | While _ | Case _ | Fn _ | Region_block _ | At _ | Build _
  | Parse _ ->
          Alcotest.fail "not a binder")
  | [], _ | _, None -> Alcotest.fail "no declarations, or no Basis append"

(* The names the declarations of a typed program bind, in its order. *)
let rec value_names (dec : Typed_tree.dec) =
  match dec.desc with
  | Val bindings ->
      List.filter_map
        (fun ({ pattern; _ } : Typed_tree.val_binding) ->
          match pattern.desc with
          | Pat_bind var -> Some (Value_var.name var)
          | Pat_wildcard | Pat_literal _ | Pat_con _ | Pat_tuple _
          | Pat_record _ | Pat_list _ | Pat_as _ | Pat_bits _ ->
              None)
        bindings
  | Fun { functions; _ } ->
      List.map
        (fun (f : Typed_tree.function_binding) -> Value_var.name f.var)
        functions
  | Local { hidden; visible } -> List.concat_map value_names (hidden @ visible)
  | Datatype _ -> []

(* The typed program lists the Basis's declarations first, then the
   program's in source order, a structure's body in its place and none
   for an alias; a declaration inside [let] is no top-level one. *)
let evaluation_order () =
  let basis = parse_exn "structure B = struct val z = 0 end" in
  let program =
    parse_exn
      "val a = B.z structure S = struct val b = 2 local val c = 3 in fun d () \
       = c end structure T = struct val e = let val inner = 1 in inner end \
       end end and U = struct val f = 6 end structure V = S val g = V.T.e"
  in
  match Infer.program ~basis program with
  | Error error -> Alcotest.fail (Type_error.describe error)
  | Ok { typed; _ } ->
      Alcotest.(check (list string))
        "order"
        [ "z"; "a"; "b"; "c"; "d"; "e"; "f"; "g" ]
        (List.concat_map value_names typed)

(* [open] charges the size of the structure it opens to the work bound,
   so opening a large structure many times stops with a diagnostic
   instead of exhausting memory. *)
let open_bound () =
  let names =
    String.concat " " (List.init 2_000 (Printf.sprintf "val x%d = 0"))
  in
  let opens = String.concat " " (List.init 10_001 (fun _ -> "open A")) in
  let text = "structure A = struct " ^ names ^ " end " ^ opens in
  let refusal =
    match Infer.program ~basis:[] (parse_exn text) with
    | Ok _ -> "typed"
    | Error error -> Type_error.describe error
  in
  Alcotest.(check string)
    "refused"
    "test.sml:1:96837: the types of this program take more than \
     20000000 steps to check: a type grows too large"
    refusal

(* The check of a [local]'s visible bindings visits each structure the
   [local] declares once, however many aliases reach it: here 200 ^ 4
   paths reach [A0], which a visit per path would take beyond the work
   bound. *)
let alias_paths () =
  let aliases level =
    String.concat
      " "
      (List.init 200 (fun n -> Printf.sprintf "structure S%d = A%d" n level))
  in
  let levels =
    String.concat
      " "
      (List.init 4 (fun level ->
           Printf.sprintf
             "structure A%d = struct %s end"
             (level + 1)
             (aliases level)))
  in
  let text =
    "local structure A0 = struct val x = 1 end " ^ levels
    ^ " in structure B = A4 end"
  in
  match Basis_fixture.infer (parse_exn text) with
  | Ok _ -> ()
  | Error error -> Alcotest.fail (Type_error.describe error)

(* The program sees what the Basis declares, and may shadow it. *)
let basis_scope () =
  let basis =
    parse_exn
      "structure Option = struct fun isSome x = case x of SOME _ => true | \
       NONE => false end"
  in
  let program =
    parse_exn
      "val a = Option.isSome (SOME 1) structure Option = struct val isSome = \
       0 end val b = Option.isSome"
  in
  match Infer.program ~basis program with
  | Error error -> Alcotest.fail (Type_error.describe error)
  | Ok { typed; _ } ->
      Alcotest.(check (list string))
        "types"
        [ "'a option -> bool"; "bool"; "int"; "int" ]
        (List.concat_map binder_types typed)

(* Signatures and opaque ascription (the Definition's signature matching
   and opaque ascription): the binders' types, structure bodies in
   place; a client sees each value at its specified type. *)
let signature_cases =
  [ ( "signature S = sig val f : int -> int end \
       structure M :> S = struct fun f x = x + 1 end val y = M.f 2",
      [ "int -> int"; "int" ] );
    (* A specification may be an instance of the declared scheme, and
       the client sees only the instance. *)
    ( "structure M :> sig val id : int -> int end = struct fun id x = x end \
       val y = M.id 3",
      [ "'a -> 'a"; "int" ] );
    ( "structure M :> sig val pair : 'a -> 'a * 'a end = \
       struct fun pair x = (x, x) end val p = M.pair true",
      [ "'a -> 'a * 'a"; "bool * bool" ] );
    (* A name the signature does not specify is hidden. *)
    ( "structure M :> sig val a : int end = struct val a = 1 val b = 2 end \
       val b = true val c = (M.a, b)",
      [ "int"; "int"; "bool"; "int * bool" ] );
    (* A manifest type, which later specifications see. *)
    ( "structure M :> sig type t = int val x : t end = \
       struct type t = int val x = 4 end val y : M.t = M.x + 1",
      [ "int"; "int" ] );
    ( "structure M :> sig type 'a pair = 'a * 'a val dup : 'a -> 'a pair \
       end = struct type 'a pair = 'a * 'a fun dup x = (x, x) end \
       val d : int M.pair = M.dup 1",
      [ "'a -> 'a * 'a"; "int * int" ] );
    (* A named signature means what it meant where it was declared. *)
    ( "type t = int signature S = sig val x : t end type t = bool \
       structure M :> S = struct val x = 1 end val y = M.x + 1",
      [ "int"; "int" ] );
    (* An alias may be ascribed, and the original stays whole. *)
    ( "structure A = struct val x = 1 val y = 2 end \
       structure B :> sig val x : int end = A val z = B.x + A.y",
      [ "int"; "int"; "int" ] );
    (* Inside a [local], a specification fixes a type the declaration
       leaves open until the [local] closes. *)
    ( "local structure H :> sig val dbl : u32 -> u32 end = \
       struct fun dbl x = x + x end in val m = H.dbl 0w1 end",
      [ "u32 -> u32"; "u32" ] );
    (* [signature ... and ...]: the bodies do not see each other. *)
    ( "signature A = sig val x : int end and B = sig val y : bool end \
       structure M :> B = struct val y = true end val z = M.y",
      [ "bool"; "bool" ] );
    (* A value the structure brings in with [open] is declared. *)
    ( "structure A = struct val x = 1 end \
       structure M :> sig val x : int end = struct open A end val y = M.x",
      [ "int"; "int" ] );
    (* Marks at a seal: equal marks match, and a mark on data has no
       effect. *)
    ( "structure M :> sig val f : local int list -> int end = \
       struct val f : local int list -> int = fn _ => 0 end",
      [ "local int list -> int" ] );
    ( "structure M :> sig val f : local int -> int end = \
       struct fun f (x : int) = x end",
      [ "int -> int" ] );
    ( "structure M :> sig val id : local 'a -> 'a end = \
       struct val id : local 'a -> 'a = fn x => x end",
      [ "local 'a -> 'a" ] );
    (* The specification is the type expected of the binding it names: a
       mark no written type fixes is the specification's, for a [val]
       with the marks written, a [val] with no type written and a [fun]
       alike, and a client sees the specification's marks. *)
    ( "structure M :> sig val id : local string -> local string end = \
       struct val id : local string -> local string = fn x => x end \
       val h : local string -> local string = M.id",
      [ "local string -> local string"; "local string -> local string" ] );
    ( "structure M :> sig val id : local string -> local string end = \
       struct val id = fn x => x end \
       val h : local string -> local string = M.id",
      [ "local 'a -> local 'a"; "local string -> local string" ] );
    (* A [fun] keeps the marks of its declaration, and a client sees the
       specification's. *)
    ( "structure M :> sig val id : local string -> local string end = \
       struct fun id x = x end \
       val h : local string -> local string = M.id",
      [ "'a -> 'a"; "local string -> local string" ] );
    (* A type written on a parameter states its type, not its mark, and
       the specification gives a [fun] no mark of its own. *)
    ( "structure M :> sig val f : local int list -> int end = \
       struct fun f (l : int list) = 0 end",
      [ "int list -> int" ] );
    ( "structure M :> sig val f : local ('a * int) -> int end = \
       struct fun f (p : 'a * int) = 0 end",
      [ "'a * int -> int" ] );
    (* A [fun] meets the marks of its specification by its summary, which
       the locality check holds to them, so typing compares none of the
       marks of its parameters and result.  This one is refused by the
       locality check: its result borrows from the parameter the
       specification marks, and the specification leaves the result
       unmarked. *)
    ( "structure M :> sig val id : local 'a -> 'a end = \
       struct fun id x = x end",
      [ "'a -> 'a" ] );
    (* A [local] the [fun] writes where its specification has none is a
       stronger promise, which the locality check accepts. *)
    ( "structure M :> sig val f : string -> int end = \
       struct fun f (b : local string) = 0 end",
      [ "local string -> int" ] );
    ( "structure M :> sig val f : 'b -> 'c -> 'c end = \
       struct fun f _ (x : local 'a) = x end",
      [ "'a -> local 'b -> 'b" ] );
    (* A binder the signature names is the last one of its name: an
       earlier binder of the name meets no specification. *)
    ( "structure M :> sig val f : local string -> local string end = \
       struct val f = fn x => x val f = fn y => y end",
      [ "'a -> 'a"; "local 'a -> local 'a" ] );
    ( "structure M :> sig val f : int end = struct local val u = 0 in \
       val f = fn (x : string) => x val s = f \"a\" val f = 1 end end",
      [ "int"; "string -> string"; "string"; "int" ] );
    (* Inside a [local], as outside it. *)
    ( "local structure M :> sig val f : local int list -> int end = \
       struct fun f (l : int list) = 0 end in end",
      [ "int list -> int" ] );
    (* An abstract type: the structure uses its representation, a client
       only the type, which later specifications see. *)
    ( "structure M :> sig type t val x : t val get : t -> int end = \
       struct type t = int val x = 4 fun get y = y end val z = M.get M.x",
      [ "int"; "'a -> 'a"; "int" ] );
    ( "structure M :> sig type t val x : t end = struct type t = int \
       val x = 4 end val y = [M.x, M.x]",
      [ "int"; "M.t list" ] );
    ( "structure B :> sig type 'a box val box : 'a -> 'a box \
       val unbox : 'a box -> 'a end = struct type 'a box = 'a * int \
       fun box x = (x, 0) fun unbox (x, _) = x end \
       fun twice f x = f (f x) val b = B.unbox (twice (fn x => x) (B.box true))",
      [ "'a -> 'a * int"; "'a * 'b -> 'a"; "('a -> 'a) -> 'a -> 'a"; "bool" ] );
    (* An [eqtype] admits [=] and [<>]: met by a scalar, a nullary enum,
       or another [eqtype]. *)
    ( "structure P :> sig eqtype pin val led : pin end = \
       struct type pin = int val led = 13 end val same = P.led = P.led",
      [ "int"; "bool" ] );
    ( "datatype c = R | G structure S :> sig eqtype t val ok : t end = \
       struct type t = c val ok = R end structure Q :> sig eqtype u \
       val of_s : S.t -> u end = struct type u = S.t fun of_s s = s end \
       val e = Q.of_s S.ok <> Q.of_s S.ok",
      [ "c"; "'a -> 'a"; "bool" ] );
    (* A constructor meets a value specification, nullary, taking an
       argument, or at an instance of its scheme. *)
    ( "structure M :> sig type t val A : t val B : int -> t \
       val f : t -> int end = struct datatype t = A | B of int \
       fun f A = 0 | f (B n) = n end val y = M.f (M.B 3) + M.f M.A",
      [ "t -> int"; "int" ] );
    ( "structure O :> sig type 'a t val N : 'a t val S : int -> int t end = \
       struct datatype 'a t = N | S of 'a end val v = (O.S 1, O.N : bool O.t)",
      [ "int O.t * bool O.t" ] );
    ( "structure M :> sig type 'a t end = struct type 'a t = 'a list end \
       datatype 'a u = L | N of 'a u M.t",
      [] );
    (* Transparent ascription hides no type: a type the signature leaves
       abstract is the structure's definition for clients, [=] included,
       while a value is seen only at its specified instance. *)
    ( "structure M : sig type t val x : t end = struct type t = int \
       val x = 4 end val y = M.x + 1",
      [ "int"; "int" ] );
    ( "structure M : sig type t val x : t end = struct datatype t = A | B \
       val x = A end val e = M.x = M.x",
      [ "t"; "bool" ] );
    ( "signature S = sig type t val x : t end structure M : S = struct \
       type t = int * int val x = (1, 2) end val p : int * int = M.x",
      [ "int * int"; "int * int" ] );
    ( "structure M : sig val id : int -> int end = struct fun id x = x end \
       val y = M.id 3",
      [ "'a -> 'a"; "int" ] );
    (* A structure specification is met by the structure declared under
       its name, nested or an alias; a later specification sees its
       types, and an inline signature the types specified before it. *)
    ( "structure M :> sig structure A : sig type t val x : t \
       val f : t -> int end end = struct structure A = struct type t = int \
       val x = 3 fun f y = y end end val n = M.A.f M.A.x",
      [ "int"; "'a -> 'a"; "int" ] );
    ( "structure M :> sig structure A : sig type t val x : t end \
       val y : A.t end = struct structure A = struct type t = int \
       val x = 1 end val y = A.x end val l = [M.y, M.A.x]",
      [ "int"; "int"; "M.A.t list" ] );
    ( "signature S = sig type t val x : t end structure M : sig \
       structure A : S end = struct structure A = struct type t = int \
       val x = 1 end end val y = M.A.x + 1",
      [ "int"; "int" ] );
    ( "structure M :> sig type t structure A : sig val x : t end \
       val get : t -> int end = struct type t = int structure A = struct \
       val x = 5 end fun get v = v end val n = M.get M.A.x",
      [ "int"; "'a -> 'a"; "int" ] );
    ( "structure B = struct val x = 1 end structure M :> sig structure A : \
       sig val x : int end end = struct structure A = B end val y = M.A.x",
      [ "int"; "int" ] );
    (* [include] adds a signature's specifications as elaborated where it
       is declared, which later specifications see, and its values hold
       their binders for the matching as the signature's own do. *)
    ( "signature S = sig type t val x : t end signature T = sig include S \
       val f : t -> int end structure M :> T = struct type t = int val x = 2 \
       fun f y = y end val n = M.f M.x",
      [ "int"; "'a -> 'a"; "int" ] );
    ( "type u = int signature S = sig val x : u end type u = bool \
       structure M :> sig include S end = struct val x = 1 end \
       val y = M.x + 1",
      [ "int"; "int" ] );
    ( "signature S = sig val x : int end signature T = sig val y : bool end \
       structure M :> sig include S T end = struct val x = 1 val y = true \
       end val z = (M.x, M.y)",
      [ "int"; "bool"; "int * bool" ] );
    ( "signature S = sig val id : local string -> local string end \
       structure M :> sig include S end = struct val id = fn x => x end \
       val h : local string -> local string = M.id",
      [ "local 'a -> local 'a"; "local string -> local string" ] );
    (* A [datatype] specification exports the structure's datatype with
       its constructors, which clients match on, the order of the
       constructors aside; a constructor's argument may name an abstract
       type, which the client sees. *)
    ( "structure M :> sig datatype e = Bad | Short of int \
       val check : int -> e end = struct datatype e = Bad | Short of int \
       fun check n = if n < 0 then Bad else Short n end \
       val r = case M.check 3 of M.Bad => 0 | M.Short n => n",
      [ "int -> e"; "int" ] );
    ( "structure M :> sig type t datatype r = Fail of t | Done \
       val f : int -> r end = struct type t = int datatype r = Fail of t \
       | Done fun f n = Fail n end \
       val g = case M.f 1 of M.Fail x => [x] | M.Done => []",
      [ "int -> r"; "M.t list" ] );
    ( "structure M :> sig datatype 'a tree = Leaf | Node of 'a forest \
       and 'a forest = Nil | Cons of 'a tree * 'a forest end = struct \
       datatype 'a tree = Node of 'a forest | Leaf and 'a forest = \
       Cons of 'a tree * 'a forest | Nil end open M \
       fun size Leaf = 0 | size (Node f) = 1 + sizes f \
       and sizes Nil = 0 | sizes (Cons (t, f)) = size t + sizes f",
      [ "'a M.tree -> int"; "'a M.forest -> int" ] );
    ( "structure M : sig datatype c = R | G end = struct datatype c = R | G \
       end val b = M.R = M.G",
      [ "bool" ] );
    (* Through [:>] a specified datatype is a new type that admits [=]
       as the datatype does; through [:] it is the structure's own. *)
    ( "structure M :> sig datatype c = R | G end = struct datatype c = R \
       | G end val b = M.R = M.G",
      [ "bool" ] );
    ( "structure M0 = struct datatype r = A end structure M : sig \
       datatype r = A end = M0 val x : M.r = M0.A",
      [ "r" ] );
    (* A replication is the datatype it names, by a path or plainly, with
       its parameters and its constructors, also where a later datatype
       hides one of them. *)
    ( "structure A = struct structure B = struct \
       datatype 'a u = L of 'a | N end end \
       datatype t = datatype A.B.u \
       val x : int A.B.u = L 1 val y = case x of A.B.L n => n | N => 0",
      [ "int u"; "int" ] );
    ( "datatype u = A | B datatype w = A datatype t = datatype u val x = A",
      [ "u" ] );
    ( "datatype t = A datatype t = datatype t val x : t = A \
       val y = let datatype v = datatype t in case x of A => 1 end",
      [ "t"; "int" ] );
    ( "structure S = struct datatype bool = datatype bool \
       datatype option = datatype option datatype l = datatype list end \
       val x = if S.true then S.nil else [S.NONE, SOME 1] \
       val y : int S.l = [1]",
      [ "int option list"; "int list" ] );
    (* Its constructors meet value specifications. *)
    ( "datatype u = C structure S : sig type t val C : t end = struct \
       datatype t = datatype u end val x : u = S.C",
      [ "u" ] );
    (* A specification names the datatype, so [:>] keeps its identity: a
       declared one, a sealed structure's, a built-in one, or one the same
       signature specifies in a structure before it. *)
    ( "datatype 'a u = A of 'a structure S :> sig datatype t = datatype u \
       val f : int -> int t end = struct datatype t = datatype u \
       fun f n = A n end val x = case S.f 1 of A n => n",
      [ "'a -> 'a u"; "int" ] );
    ( "structure E :> sig datatype e = X | Y of int end = \
       struct datatype e = X | Y of int end \
       structure P :> sig datatype e = datatype E.e end = E \
       structure Q :> sig datatype e = datatype P.e end = \
       struct open P end \
       val x : E.e = Q.Y 1 val y = case Q.X of P.X => 0 | E.Y n => n",
      [ "E.e"; "int" ] );
    ( "structure S :> sig datatype option = datatype option end = struct \
       datatype option = datatype option end val x : int option = S.SOME 1",
      [ "int option" ] );
    ( "signature S = sig structure X : sig datatype t = A of int end \
       datatype u = datatype X.t end structure M :> S = struct \
       structure X = struct datatype t = A of int end \
       datatype u = datatype X.t end \
       val x = case M.A 1 of M.X.A n => n",
      [ "int" ] );
    (* A specification that lists the constructors is met by a replication,
       and makes a new type through [:>] as for any datatype. *)
    ( "datatype u = A | B of int structure S : sig datatype t = A | B of int \
       end = struct datatype t = datatype u end val x : u = S.B 1",
      [ "u" ] );
    (* A signature written in place may be included, and a structure
       specification may specify a datatype. *)
    ( "structure M :> sig include sig type t val x : t end \
       val f : t -> int end = struct type t = int val x = 1 fun f y = y end \
       val n = M.f M.x",
      [ "int"; "'a -> 'a"; "int" ] );
    ( "structure M :> sig structure E : sig datatype e = Bad of int end \
       val check : int -> E.e end = struct structure E = struct \
       datatype e = Bad of int end fun check n = E.Bad n end \
       val r = case M.check 2 of M.E.Bad n => n",
      [ "int -> e"; "int" ] );
    (* Matching recurses through every [structure] specification: an
       abstract type two structures down is hidden, a datatype there
       exports its constructors. *)
    ( "structure M :> sig structure A : sig structure B : sig type t \
       val x : t val get : t -> int datatype e = E of t end end end = \
       struct structure A = struct structure B = struct type t = int \
       val x = 7 fun get n = n datatype e = E of t end end end \
       val n = case M.A.B.E M.A.B.x of M.A.B.E v => M.A.B.get v",
      [ "int"; "'a -> 'a"; "int" ] );
    (* Transparent ascription of a sealed structure keeps the type the
       seal made, the same as under the structure's own name. *)
    ( "structure M :> sig type t val x : t val get : t -> int end = struct \
       type t = int val x = 1 fun get n = n end \
       structure N : sig type t val x : t end = M val n = M.get N.x",
      [ "int"; "'a -> 'a"; "int" ] );
    (* A datatype a sealed structure exports is a datatype to the next
       signature too: transparent ascription keeps it the same type, and
       sealing again, around the structure or at its own name, makes a new
       one, each with its constructors. *)
    ( "structure M :> sig type t datatype e = E of t | None \
       val get : t -> int val make : int -> e end = struct type t = int \
       datatype e = None | E of t fun get n = n fun make n = E n end \
       structure N : sig type t datatype e = E of t | None end = M \
       val n = case M.make 4 of N.E x => M.get x | N.None => 0",
      [ "'a -> 'a"; "int -> e"; "int" ] );
    ( "signature ERROR = sig datatype error = Short | Bad of int end \
       structure P :> sig structure Error : ERROR \
       val check : int -> Error.error end = struct \
       structure Error :> ERROR = struct datatype error = Short | Bad of int \
       end fun check n = if n < 0 then Error.Bad n else Error.Short end \
       val n = case P.check 3 of P.Error.Short => 0 | P.Error.Bad n => n",
      [ "int -> Error.error"; "int" ] );
    ( "signature S = sig datatype 'a tree = Leaf | Node of 'a forest \
       and 'a forest = Nil | Cons of 'a tree * 'a forest end \
       structure A :> S = struct datatype 'a tree = Leaf | Node of 'a forest \
       and 'a forest = Nil | Cons of 'a tree * 'a forest end \
       structure B :> S = A structure C :> S = B \
       fun root t = case t of C.Leaf => C.Nil | C.Node f => f",
      [ "'a C.tree -> 'a C.forest" ] );
    ( "signature S = sig datatype c = R | G end \
       structure A :> S = struct datatype c = R | G end structure B :> S = A \
       val b = B.R = B.G",
      [ "bool" ] ) ]

let signature_error_cases =
  [ ( "structure M :> S = struct end",
      "test.sml:1:16: this signature name is not bound" );
    ( "structure M :> sig val x : int end = struct end",
      "test.sml:1:24: the structure declares no value `x`, which its \
       signature specifies" );
    ( "structure M :> sig type t = int end = struct end",
      "test.sml:1:25: the structure declares no type `t`, which its \
       signature specifies" );
    ( "structure M :> sig val a : int end = struct val a = 1 val b = 2 end \
       val c = M.b",
      "test.sml:1:77: this name is not bound" );
    (* The specification must be an instance of the declared scheme, not
       more general. *)
    ( "structure M :> sig val id : 'a -> 'a end = \
       struct fun id (x : int) = x end",
      "test.sml:1:24: the structure declares `id` with type int -> int, and \
       its signature specifies 'a -> 'a, which is not an instance of it" );
    ( "structure M :> sig val x : bool end = struct val x = 1 end",
      "test.sml:1:24: the structure declares `x` with type int, and its \
       signature specifies bool, which is not an instance of it" );
    (* A monomorphic variable a [local] leaves open cannot be every type. *)
    ( "local structure M :> sig val r : 'a list ref end = \
       struct val r = ref [] end in end",
      "test.sml:1:30: the structure declares `r` with type 'b list ref, \
       which the value restriction keeps at one type, and its signature \
       specifies 'a list ref, which is polymorphic: specify the one type \
       the program uses `r` at" );
    ( "structure M :> sig type t = int end = struct type 'a t = 'a list end",
      "test.sml:1:25: the structure declares the type `t` with 1 type \
       parameter, and its signature specifies 0" );
    ( "structure M :> sig type t = int end = struct type t = bool end",
      "test.sml:1:25: the structure declares the type `t` as bool, and its \
       signature specifies int" );
    ( "structure M :> sig type 'a t = 'a list end = struct type t = int end",
      "test.sml:1:25: the structure declares the type `t` with 0 type \
       parameters, and its signature specifies 1" );
    (* A constructor meets a value specification only at an instance of
       its own scheme. *)
    ( "datatype t = A structure M :> sig val A : t end = \
       struct datatype u = A end",
      "test.sml:1:39: the structure declares `A` with type u, and its \
       signature specifies t, which is not an instance of it" );
    ( "structure M :> sig val x : int val x : int end = struct val x = 1 end",
      "test.sml:1:36: this name is specified twice in one signature" );
    ( "signature S = sig end and S = sig end",
      "test.sml:1:27: this signature name is bound twice in one declaration" );
    (* An abstract type hides its representation from every route a
       client could take to it: arithmetic, an annotation, [=], a
       constructor, a polymorphic function, another ascription of the same
       signature, an application, a function representation. *)
    ( "structure M :> sig type t val x : t end = struct type t = int val x = \
       1 end val y = M.x + 1",
      "test.sml:1:85: `+` does not apply to M.t" );
    ( "structure M :> sig type t val x : t end = struct type t = int val x = \
       1 end val y : int = M.x",
      "test.sml:1:81: type mismatch in a `val` pattern and its definition: \
       expected int, found M.t" );
    ( "structure M :> sig type t val x : t end = struct type t = int val x = \
       1 end val e = M.x = M.x",
      "test.sml:1:85: `=` does not apply to an abstract type its signature \
       specifies with `type`; specify it with `eqtype` if its \
       representation admits `=`, or export a comparison" );
    ( "structure M :> sig type t val x : t end = struct datatype t = A | B \
       val x = A end val y = M.A",
      "test.sml:1:91: this name is not bound" );
    ( "structure M :> sig type t val x : t end = struct type t = int val x = \
       1 end fun id (x : 'a) = x val y : int = id M.x",
      "test.sml:1:101: type mismatch in a `val` pattern and its definition: \
       expected int, found M.t" );
    ( "signature S = sig type t val x : t val f : t -> int end structure A \
       :> S = struct type t = int val x = 1 fun f y = y end structure B :> S \
       = struct type t = int val x = 2 fun f y = y + 1 end val z = B.f A.x",
      "test.sml:1:203: type mismatch in the argument of an application: \
       expected B.t, found A.t" );
    ( "structure M :> sig type t val f : t -> t end = struct type t = int \
       fun f x = x end val y = M.f 3",
      "test.sml:1:96: type mismatch in the argument of an application: \
       expected M.t, found int" );
    ( "structure M :> sig type t val x : t end = struct type t = int -> int \
       val x = fn n => n end fun g (y : M.t) = y 3",
      "test.sml:1:110: type mismatch in the applied expression, which must \
       be a function: expected 'a -> 'b, found M.t" );
    (* A constructor a value specification exports is no pattern, named
       qualified, with an argument, or after [open]. *)
    ( "structure M :> sig type t val A : t val B : int -> t end = struct \
       datatype t = A | B of int end val y = case M.A of M.A => 1 | _ => 0",
      "test.sml:1:117: `A` is a constructor its signature exports as a \
       value, which builds as the constructor does but is no pattern: \
       specify its datatype with a `datatype` specification for clients \
       to match on, or export a function that tells its values apart" );
    ( "structure M :> sig type t val A : t val B : int -> t end = struct \
       datatype t = A | B of int end val f = fn M.B n => n | _ => 0",
      "test.sml:1:108: `B` is a constructor its signature exports as a \
       value, which builds as the constructor does but is no pattern: \
       specify its datatype with a `datatype` specification for clients \
       to match on, or export a function that tells its values apart" );
    ( "structure M :> sig type t val A : t val B : int -> t end = struct \
       datatype t = A | B of int end open M val f = fn A => 1 | _ => 0",
      "test.sml:1:115: `A` is a constructor its signature exports as a \
       value, which builds as the constructor does but is no pattern: \
       specify its datatype with a `datatype` specification for clients \
       to match on, or export a function that tells its values apart" );
    (* [eqtype] is met only by a definition [=] admits. *)
    ( "structure M :> sig eqtype t end = struct type t = real end",
      "test.sml:1:27: the structure declares the type `t` as real, which `=` \
       does not admit, and its signature specifies `eqtype t`: specify \
       `type t` and a comparison function in the signature" );
    ( "structure M :> sig eqtype t end = struct type t = int * int end",
      "test.sml:1:27: the structure declares the type `t` as int * int, \
       which `=` does not admit, and its signature specifies `eqtype t`: \
       specify `type t` and a comparison function in the signature" );
    ( "structure M :> sig eqtype 'a t end = struct type 'a t = 'a end",
      "test.sml:1:27: the structure declares the type `t` as 'a, which `=` \
       does not admit, and its signature specifies `eqtype t`: specify \
       `type t` and a comparison function in the signature" );
    ( "structure P :> sig type pin end = struct type pin = int end structure \
       Q :> sig eqtype t end = struct type t = P.pin end",
      "test.sml:1:87: the structure declares the type `t` as P.pin, which \
       `=` does not admit, and its signature specifies `eqtype t`: specify \
       `type t` and a comparison function in the signature" );
    (* An abstract type is matched by arity, never by a region, and the
       rule on regular datatypes holds through it. *)
    ( "structure M :> sig type t end = struct type t = region end",
      "test.sml:1:25: a type variable is instantiated here with region, \
       which holds `region`: a polymorphic function or datatype does not \
       take a region; write a function that takes the region as a \
       parameter of its own" );
    ( "structure M :> sig type 'a t end = struct type t = int end",
      "test.sml:1:25: the structure declares the type `t` with 0 type \
       parameters, and its signature specifies 1" );
    ( "structure M :> sig type t end = struct end",
      "test.sml:1:25: the structure declares no type `t`, which its \
       signature specifies" );
    ( "structure M :> sig type 'a t val x : int t end = struct type 'a t = \
       'a list val x = [1] end datatype 'a u = L | N of ('a * 'a) u M.t",
      "test.sml:1:113: this datatype is not regular: ('a * 'a) u passes the \
       parameter 'a on inside a larger type, and the uses of the \
       declaration's datatypes pass it back to 'a, so each instance makes a \
       larger one and they never close; use the declaration's datatypes \
       with their parameters unchanged, and hold a larger element in a \
       regular datatype, such as a list of pairs" );
    (* A specification's type variables are its own: a type name in a
       specification must be bound where the signature is written. *)
    ( "signature S = sig val x : t end",
      "test.sml:1:27: this type name is not bound" );
    ( "structure M :> sig type u = t end = struct type t = int end",
      "test.sml:1:29: this type name is not bound" );
    (* The bindings of one type specification do not see each other. *)
    ( "structure M :> sig type t = int and u = t end = \
       struct type t = int type u = int end",
      "test.sml:1:41: this type name is not bound" );
    (* The rules on regions hold for the instance matching takes. *)
    ( "structure M :> sig val f : region -> int end = struct fun f _ = 1 end",
      "test.sml:1:24: a type variable is instantiated here with \
       region, which holds `region`: a polymorphic function or \
       datatype does not take a region; write a function that takes \
       the region as a parameter of its own" );
(* A [val]'s type equals its specification, marks included, where a
   type can hold a reference: a mark its own written type fixes
   contradicting the specification is refused with the ways out a
   [val] has, a specification's type variable included, in both
   directions. *)
( "structure M :> sig val id : local string -> local string end = \
   struct val id : string -> string = fn x => x end",
  "test.sml:1:24: the signature specifies `id` with local string where \
   its `val` binding has string, and a `val` meets its specification \
   only with equal marks: write the specification's marks in the \
   binding's type, write no type and the specification gives the \
   marks, or declare `id` with `fun`" );
( "structure M :> sig val id : 'a -> 'a end = \
   struct val id : local 'a -> 'a = fn x => x end",
  "test.sml:1:24: the signature specifies `id` with 'a where its `val` \
   binding has local 'a, and a `val` meets its specification only with \
   equal marks: write the specification's marks in the binding's type, \
   write no type and the specification gives the marks, or declare \
   `id` with `fun`" );
(* A mark fixed before the binder's item is named where it was fixed:
   when a declaration the item names closed, a function or a value of
   a structure inside the body alike, or by a later item through the
   binder, before the matching. *)
( "fun g x = x structure M :> sig val id : local string -> local string \
   end = struct val id = g end",
  "test.sml:1:36: the signature specifies `id` with local string where \
   its `val` binding has string, fixed when an earlier declaration it \
   names closed, and a `val` meets its specification only with equal \
   marks: write the specification's marks in that declaration, or \
   declare `id` with `fun`" );
( "structure O :> sig val id : local string -> local string end = \
   struct structure I = struct val id = fn x => x end val id = I.id end",
  "test.sml:1:24: the signature specifies `id` with local string where \
   its `val` binding has string, fixed when an earlier declaration it \
   names closed, and a `val` meets its specification only with equal \
   marks: write the specification's marks in that declaration, or \
   declare `id` with `fun`" );
( "structure M :> sig val f : string -> string end = struct val f = \
   fn (x : string) => x val h : local string -> local string = f end",
  "test.sml:1:24: the signature specifies `f` with string where its \
   `val` binding has local string, fixed at test.sml:1:91, and a `val` \
   meets its specification only with equal marks: write the \
   specification's marks there, or declare `f` with `fun`" );
(* Each item of a body closes on its own, sealed or not: a later item
   never fixes a mark an earlier one left open that no specification
   names, and an earlier binder of a name the signature specifies,
   shadowed by a binding or an [open], meets no specification. *)
( "structure M :> sig val n : int end = struct val f = fn x => x \
   val h : local string -> local string = f val n = 1 end",
  "test.sml:1:67: two function types differ in a `local` mark: one \
   has local string where the other has string, and marks must be \
   equal wherever a type can hold a reference: write the same marks \
   on both" );
( "structure M = struct val f = fn x => x \
   val h : local string -> local string = f val n = 1 end",
  "test.sml:1:44: two function types differ in a `local` mark: one \
   has local string where the other has string, and marks must be \
   equal wherever a type can hold a reference: write the same marks \
   on both" );
( "structure M :> sig val f : local string -> local string end = \
   struct val f = fn x => x val g = f val f = fn y => y \
   val h : local string -> local string = g end",
  "test.sml:1:120: two function types differ in a `local` mark: one \
   has local string where the other has string, and marks must be \
   equal wherever a type can hold a reference: write the same marks \
   on both" );
( "structure N = struct val f = fn (x : string) => x end \
   structure M :> sig val f : string -> string end = struct \
   val f = fn x => x val g = f open N \
   val h : local string -> local string = g end",
  "test.sml:1:151: two function types differ in a `local` mark: one \
   has local string where the other has string, and marks must be \
   equal wherever a type can hold a reference: write the same marks \
   on both" );
    (* A client sees the specification's marks: a function type held at
       a position of the spine keeps them. *)
    ( "structure M :> sig val app : (local string -> unit) -> unit end = \
       struct fun app f = f \"a\" end val h : (string -> unit) -> unit = M.app",
      "test.sml:1:100: two function types differ in a `local` mark: one \
       has string where the other has local string, and marks must be \
       equal wherever a type can hold a reference: write the same marks \
       on both" );
    ( "structure M :> sig type 'a t = local 'a -> unit end = \
       struct type 'a t = 'a -> unit end",
      "test.sml:1:25: two function types differ in a `local` mark: one \
       has local 'a where the other has 'a, and marks must be \
       equal wherever a type can hold a reference: write the same marks \
       on both" );
    ( "local structure M :> sig val id : local 'a -> 'a end = \
       struct val id : 'a -> 'a = fn x => x end in end",
      "test.sml:1:30: the signature specifies `id` with local 'a where its \
       `val` binding has 'a, and a `val` meets its specification only with \
       equal marks: write the specification's marks in the binding's type, \
       write no type and the specification gives the marks, or declare \
       `id` with `fun`" );
    (* Transparent ascription binds only what the signature specifies,
       checks an [eqtype] and exports a constructor met by a value
       specification as a value, as opaque ascription does. *)
    ( "structure M : sig val a : int end = struct val a = 1 val b = 2 end \
       val c = M.b",
      "test.sml:1:76: this name is not bound" );
    ( "structure M : sig eqtype t end = struct type t = real end",
      "test.sml:1:26: the structure declares the type `t` as real, which `=` \
       does not admit, and its signature specifies `eqtype t`: specify \
       `type t` and a comparison function in the signature" );
    ( "structure M : sig type t val A : t end = struct datatype t = A | B \
       end val f = fn M.A => 1 | _ => 0",
      "test.sml:1:83: `A` is a constructor its signature exports as a \
       value, which builds as the constructor does but is no pattern: \
       specify its datatype with a `datatype` specification for clients \
       to match on, or export a function that tells its values apart" );
    (* A structure specification: the structure must declare one under
       its name, matching its signature, and diagnostics name what it
       specifies by its path. *)
    ( "structure M :> sig structure A : sig end end = struct end",
      "test.sml:1:30: the structure declares no structure `A`, which its \
       signature specifies" );
    ( "structure M :> sig structure A : sig val x : int end end = \
       struct structure A = struct end end",
      "test.sml:1:42: the structure declares no value `A.x`, which its \
       signature specifies" );
    ( "structure M :> sig structure A : sig type t = int end end = \
       struct structure A = struct type t = bool end end",
      "test.sml:1:43: the structure declares the type `A.t` as bool, and \
       its signature specifies int" );
    ( "structure M :> sig structure A : sig type t val x : t end end = \
       struct structure A = struct type t = int val x = 1 end end \
       val y = M.A.x + 1",
      "test.sml:1:132: `+` does not apply to M.A.t" );
    ( "signature S = sig structure A : sig end structure A : sig end end",
      "test.sml:1:51: this name is specified twice in one signature" );
    (* [include]: of a signature declared before, its names specified
       once with the including signature's, at the [include], and its
       abstract types new ones under [:>]. *)
    ( "signature T = sig include S end",
      "test.sml:1:27: this signature name is not bound" );
    ( "signature S = sig val x : int end signature T = sig val x : int \
       include S end",
      "test.sml:1:73: this name is specified twice in one signature" );
    ( "signature S = sig type t val x : t end structure M :> sig include S \
       end = struct type t = int val x = 1 end val y = M.x + 1",
      "test.sml:1:117: `+` does not apply to M.t" );
    (* A [datatype] specification is met only by a datatype the structure
       declares, at its own parameters, with exactly the constructors
       listed, each in scope and of the type specified; a constructor
       shares the value name space. *)
    ( "structure M :> sig datatype e = A | B end = struct datatype e = A end",
      "test.sml:1:37: the structure declares no constructor `B` of its \
       datatype `e`, which its signature specifies" );
    ( "structure M :> sig datatype e = A end = struct datatype e = A | B end",
      "test.sml:1:29: the structure's datatype `e` has the constructor `B`, \
       which its signature does not list: a `datatype` specification lists \
       every constructor" );
    ( "structure M :> sig datatype e = A end = struct type e = int end",
      "test.sml:1:29: the structure declares the type `e` as int, and its \
       signature specifies a datatype: declare `e` with `datatype` in the \
       structure, or specify it with `type`" );
    ( "datatype 'a u = U structure M :> sig datatype e = U end = \
       struct type e = int u end",
      "test.sml:1:47: the structure declares the type `e` as int u, and its \
       signature specifies a datatype: declare `e` with `datatype` in the \
       structure, or specify it with `type`" );
    ( "structure M :> sig datatype e = A of int end = \
       struct datatype e = A of bool end",
      "test.sml:1:33: the structure declares the constructor `A` with type \
       bool -> e, and its signature specifies int -> e" );
    ( "structure M :> sig datatype e = A end = struct datatype e = A \
       datatype f = A end",
      "test.sml:1:33: a later declaration of `A` in the structure hides the \
       constructor `A` of its datatype `e`, which its signature specifies: \
       rename one of the two" );
    (* A structure is looked for before what its specification holds, and
       before the values around it are matched. *)
    ( "structure S : sig val y : int structure A : sig val x : int end end \
       = struct end",
      "test.sml:1:41: the structure declares no structure `A`, which its \
       signature specifies" );
    ( "structure S : sig structure A : sig structure B : sig type t end end \
       end = struct end",
      "test.sml:1:29: the structure declares no structure `A`, which its \
       signature specifies" );
    (* An abbreviation brings no constructors, so nothing hides one: the
       name is another declaration's. *)
    ( "structure M : sig datatype t = A end = struct datatype t0 = A \
       type t = t0 datatype u = A end",
      "test.sml:1:32: `A` in the structure is not the constructor `A` of its \
       datatype `t`, which its signature specifies: another declaration has \
       that name" );
    (* A constructor a sealed structure exports as a value is hidden by
       nothing. *)
    ( "structure N : sig type e val A : e end = struct datatype e = A end \
       structure M : sig datatype e = A end = N",
      "test.sml:1:99: the structure declares no constructor `A` of its \
       datatype `e`, which its signature specifies" );
    ( "structure M :> sig datatype e = A end = struct end",
      "test.sml:1:29: the structure declares no type `e`, which its \
       signature specifies" );
    ( "structure M :> sig datatype 'a e = A end = struct datatype e = A end",
      "test.sml:1:29: the structure declares the type `e` with 0 type \
       parameters, and its signature specifies 1" );
    ( "signature S = sig datatype e = A val A : e end",
      "test.sml:1:38: this name is specified twice in one signature" );
    (* Through [:>] a specified datatype is a new type for each
       ascription, so no other name of the structure's datatype reaches
       an abstract type its constructors carry. *)
    ( "structure M0 = struct datatype r = A end structure M :> sig \
       datatype r = A end = M0 val x : M.r = M0.A",
      "test.sml:1:89: type mismatch in a `val` pattern and its definition: \
       expected M.r, found r" );
    ( "structure M = struct type t = int datatype d = D of t end \
       structure A :> sig type t datatype d = D of t end = M \
       val forged : A.t = case M.D 7 of A.D x => x",
      "test.sml:1:146: type mismatch in the patterns of a match: expected d, \
       found A.d" );
    ( "structure M = struct type t = int datatype d = D of t end \
       signature S = sig type t datatype d = D of t end \
       structure A :> S = M structure B :> S = M \
       fun f (v : A.d) = case v of B.D x => x",
      "test.sml:1:178: type mismatch in the patterns of a match: expected \
       A.d, found B.d" );
    ( "structure M :> sig structure E : sig datatype e = A | B end end = \
       struct structure E = struct datatype e = A end end",
      "test.sml:1:55: the structure declares no constructor `B` of its \
       datatype `E.e`, which its signature specifies" );
    ( "signature S = sig type t val x : t end signature T = sig include S \
       end structure A :> T = struct type t = int val x = 1 end \
       structure B :> T = struct type t = int val x = 2 end \
       val y = [A.x, B.x]",
      "test.sml:1:192: type mismatch in the elements of a list: expected \
       A.t, found B.t" );
    (* A [val] inside a nested structure closes with its own item, so a
       structure specification fixes none of its marks. *)
    ( "structure M :> sig structure A : sig \
       val f : local string -> local string end end = struct \
       structure A = struct val f = fn x => x end end",
      "test.sml:1:42: the signature specifies `A.f` with local string where \
       its `val` binding has string, fixed when an earlier declaration it \
       names closed, and a `val` meets its specification only with equal \
       marks: write the specification's marks in that declaration, or \
       declare `A.f` with `fun`" );
    (* Matching recurses through every [structure] specification, and a
       diagnostic names a member by its whole path. *)
    ( "structure M :> sig structure A : sig structure B : sig val x : int \
       end end end = struct structure A = struct structure B = struct \
       val y = 1 end end end",
      "test.sml:1:60: the structure declares no value `A.B.x`, which its \
       signature specifies" );
    ( "structure M :> sig structure A : sig structure B : sig end end end = \
       struct structure A = struct end structure B = struct end end",
      "test.sml:1:48: the structure declares no structure `A.B`, which its \
       signature specifies" );
    ( "structure M : sig structure A : sig structure B : sig \
       datatype e = X | Y of int end end end = struct structure A = struct \
       structure B = struct datatype e = X | Y of bool end end end",
      "test.sml:1:72: the structure declares the constructor `Y` with type \
       bool -> e, and its signature specifies int -> e" );
    ( "structure M :> sig structure A : sig structure B : sig type t \
       val x : t end end end = struct structure A = struct \
       structure B = struct type t = int val x = 1 end end end \
       val y = M.A.B.x + 1",
      "test.sml:1:179: `+` does not apply to M.A.B.t" );
    (* A constructor's type is compared as a type, not by its name: the two
       [t]s here are different datatypes. *)
    ( "structure M :> sig structure I : sig datatype t = T end \
       datatype t = K datatype e = A of t end = struct \
       structure I = struct datatype t = T end datatype e = A of I.t \
       datatype t = K end",
      "test.sml:1:85: the structure declares the constructor `A` with type \
       t -> e, and its signature specifies t -> e" );
    (* Transparent ascription hides nothing and reveals nothing: a type a
       seal hid stays hidden through it. *)
    ( "structure M :> sig type t val x : t end = struct type t = int \
       val x = 1 end structure N : sig type t val x : t end = M \
       val y = N.x + 1",
      "test.sml:1:128: `+` does not apply to M.t" );
    ( "structure M :> sig type t val x : t end = struct type t = int \
       val x = 1 end structure N : sig type t = int val x : t end = M",
      "test.sml:1:100: the structure declares the type `t` as M.t, and its \
       signature specifies int" );
    ( "structure O : sig structure I : sig type t val x : t end end = \
       struct structure I :> sig type t val x : t end = struct type t = int \
       val x = 1 end end val y = O.I.x + 1",
      "test.sml:1:159: `+` does not apply to I.t" );
    (* Nor does a [datatype] specification met by a sealed structure's
       datatype: its constructors keep the types the seal gave them, and a
       datatype sealed as an abstract type has none. *)
    ( "structure M :> sig type t datatype e = E of t end = struct \
       type t = int datatype e = E of t end \
       structure N : sig type t datatype e = E of t end = M val y = N.E 3",
      "test.sml:1:162: type mismatch in the argument of an application: \
       expected M.t, found int" );
    ( "structure M :> sig type t datatype e = E of t end = struct \
       type t = int datatype e = E of t end \
       structure N : sig datatype e = E of int end = M",
      "test.sml:1:128: the structure declares the constructor `E` with type \
       M.t -> M.e, and its signature specifies int -> M.e" );
    ( "structure M :> sig type e val A : e end = struct datatype e = A end \
       structure N : sig datatype e = A end = M",
      "test.sml:1:96: the structure declares the type `e` as M.e, and its \
       signature specifies a datatype: declare `e` with `datatype` in the \
       structure, or specify it with `type`" );
    ( "structure M :> sig datatype e = A | B end = struct datatype e = A | B \
       end structure N : sig datatype e = A end = M",
      "test.sml:1:102: the structure's datatype `e` has the constructor `B`, \
       which its signature does not list: a `datatype` specification lists \
       every constructor" );
    ( "signature S = sig datatype e = A end \
       structure M :> S = struct datatype e = A end structure N :> S = M \
       val l = [M.A, N.A]",
      "test.sml:1:118: type mismatch in the elements of a list: expected \
       M.e, found N.e" );
    (* A datatype meets the specification at its own parameters, in their
       order. *)
    ( "signature S = sig datatype ('a, 'b) t = L of 'a | R of 'b end \
       structure A :> S = struct datatype ('a, 'b) t = L of 'a | R of 'b end \
       structure C :> S = struct open A type ('a, 'b) t = ('b, 'a) A.t end",
      "test.sml:1:41: the structure declares the constructor `L` with type \
       'c -> ('c, 'd) A.t, and its signature specifies 'a -> ('b, 'a) A.t" );
    (* The constructors in scope are another structure's: those of the
       same datatype under a different seal are not this type's. *)
    ( "signature S = sig type t datatype d = D of t end \
       structure O = struct type t = int datatype d = D of t end \
       structure A :> S = O structure B :> S = O \
       structure N :> S = struct type t = A.t open B type t = A.t \
       type d = A.d end",
      "test.sml:1:39: the structure declares the constructor `D` with type \
       B.t -> B.d, and its signature specifies A.t -> A.d" );
    (* An [include] brings its types, constructors and structures into the
       name spaces of the signature around it. *)
    ( "signature A = sig type t end signature B = sig type t end \
       signature C = sig include A B end",
      "test.sml:1:87: this name is specified twice in one signature" );
    ( "signature A = sig datatype e = E end \
       signature C = sig include A val E : int end",
      "test.sml:1:70: this name is specified twice in one signature" );
    ( "signature A = sig structure X : sig end end \
       signature C = sig structure X : sig end include A end",
      "test.sml:1:93: this name is specified twice in one signature" );
    (* A datatype replication names a datatype, whose constructors its
       name brings. *)
    ( "datatype t = datatype int",
      "test.sml:1:23: `int` is not a datatype, and a datatype replication \
       gives a datatype another name: write `type` to give this type one" );
    ( "type f = int -> int signature S = sig datatype t = datatype f end",
      "test.sml:1:61: `f` is not a datatype, and a datatype replication gives \
       a datatype another name: write `type` to give this type one" );
    ( "datatype ('a, 'b) u = P of 'a * 'b type 'a t = ('a, int) u \
       datatype v = datatype t",
      "test.sml:1:82: `t` is a `type` name for ('a, int) u, and brings none of \
       its constructors: name the datatype itself in the replication, \
       specify `t` with `datatype` if a signature gives it, or write `type`" );
    ( "structure S :> sig type t = bool end = struct type t = bool end \
       datatype b = datatype S.t",
      "test.sml:1:87: `S.t` is a `type` name for bool, and brings none of its \
       constructors: name the datatype itself in the replication, \
       specify `S.t` with `datatype` if a signature gives it, or write `type`" );
    ( "structure S :> sig type t end = struct datatype t = A end \
       datatype t = datatype S.t",
      "test.sml:1:81: `S.t` is an abstract type, whose signature exports no \
       constructor: a datatype replication needs a type specified with \
       `datatype`; write `type` to give this one another name" );
    ( "signature S = sig type t datatype u = datatype t end",
      "test.sml:1:48: `t` is an abstract type, whose signature exports no \
       constructor: a datatype replication needs a type specified with \
       `datatype`; write `type` to give this one another name" );
    ("datatype t = datatype u", "test.sml:1:23: this type name is not bound");
    (* A specification that names a datatype is met by that datatype
       alone, with its constructors. *)
    ( "structure P = struct datatype e = X | Y of int end \
       structure Q : sig datatype e = datatype P.e end = struct \
       datatype e = X | Y of int end",
      "test.sml:1:70: the structure declares the type `e` as e, which is \
       not the datatype `P.e` its signature names, and a datatype declared \
       again with equal constructors is another type: write `datatype e = \
       datatype ...` in the structure, naming that datatype" );
    ( "structure E :> sig datatype e = X end = struct datatype e = X end \
       structure F :> sig datatype e = X end = E \
       structure Q :> sig datatype e = datatype E.e end = F",
      "test.sml:1:128: the structure declares the type `e` as F.e, which is \
       not the datatype `E.e` its signature names, and a datatype declared \
       again with equal constructors is another type: write `datatype e = \
       datatype ...` in the structure, naming that datatype" );
    (* Two types of one name are told apart in words. *)
    ( "datatype t = A structure S : sig datatype u = datatype t end = struct \
       datatype t = B datatype u = datatype t end",
      "test.sml:1:34: the structure declares the type `u` as t, another \
       type of that name than the datatype `t` its signature names: where a \
       later declaration hides that datatype from the structure, rename one \
       of the two, and write `datatype u = datatype ...`, naming that \
       datatype" );
    (* The same datatype at other arguments is no second type of its name. *)
    ( "datatype 'a t = A of 'a structure S : sig datatype u = datatype t end \
       = struct type 'a u = int t end",
      "test.sml:1:43: the structure declares the type `u` as int t, which is \
       not the datatype `t` its signature names, and a datatype declared \
       again with equal constructors is another type: write `datatype u = \
       datatype ...` in the structure, naming that datatype" );
    (* An abbreviation brings no constructor that a declaration could hide. *)
    ( "datatype u = A | B structure S : sig datatype t = datatype u end = \
       struct datatype z = A | B type t = u end",
      "test.sml:1:38: `A` in the structure is not the constructor `A` of its \
       datatype `t`, which its signature specifies: another declaration has \
       that name" );
    ( "datatype u = A | B structure S : sig datatype t = datatype u end = \
       struct type t = u end",
      "test.sml:1:38: the structure declares no constructor `A` of its \
       datatype `t`, which its signature specifies" );
    ( "datatype u = A | B structure S : sig datatype t = datatype u end = \
       struct datatype t = datatype u datatype z = B end",
      "test.sml:1:38: a later declaration of `B` in the structure hides the \
       constructor `B` of its datatype `t`, which its signature specifies: \
       rename one of the two" );
    ( "datatype 'a u = A of 'a structure S : sig datatype t = datatype u end \
       = struct datatype t = A of int end",
      "test.sml:1:43: the structure declares the type `t` with 0 type \
       parameters, and its signature specifies 1" );
    ( "signature S = sig datatype t = A datatype u = datatype t end",
      "test.sml:1:34: this name is specified twice in one signature" );
    ( "structure S : sig datatype 'a option = NONE | SOME of 'a end = \
       struct datatype option = datatype option end",
      "test.sml:1:28: the structure's type `option` is the built-in datatype \
       `option`, whose constructors a signature does not list: specify it with \
       `datatype option = datatype option`" );
    (* The advice names the type as its structure does.  An instance of a
       built-in datatype is not that datatype. *)
    ( "structure S : sig structure X : sig datatype b = T | F end end = \
       struct structure X = struct datatype b = datatype bool end end",
      "test.sml:1:46: the structure's type `X.b` is the built-in datatype \
       `bool`, whose constructors a signature does not list: specify it with \
       `datatype b = datatype bool`" );
    (* Where another type has the built-in's name, or the name without the
       constructors, a replication of that name would not name the
       built-in. *)
    ( "structure O = struct datatype t = datatype option end datatype option \
       = N structure S : sig datatype 'a t = NONE | SOME of 'a end = O",
      "test.sml:1:102: the structure's type `t` is the built-in datatype \
       `option`, whose constructors a signature does not list, and another \
       declaration of `option` hides it from the signature: rename that \
       type, and specify `t` with `datatype t = datatype option`" );
    ( "structure O = struct datatype t = datatype option end structure S : \
       sig type 'a option = 'a list datatype 'a t = NONE | SOME of 'a end = O",
      "test.sml:1:107: the structure's type `t` is the built-in datatype \
       `option`, whose constructors a signature does not list, and another \
       declaration of `option` hides it from the signature: rename that \
       type, and specify `t` with `datatype t = datatype option`" );
    ( "structure S : sig datatype t = A end = struct type t = int option end",
      "test.sml:1:28: the structure declares the type `t` as int option, and \
       its signature specifies a datatype: declare `t` with `datatype` in the \
       structure, or specify it with `type`" );
    ( "datatype u = A structure S : sig structure X : sig \
       datatype t = datatype u end end = struct structure X = struct \
       type t = int end end",
      "test.sml:1:52: the structure declares the type `X.t` as int, which is \
       not the datatype `u` its signature names, and a datatype declared \
       again with equal constructors is another type: write `datatype t = \
       datatype ...` in the structure, naming that datatype" );
    ( "datatype u = A structure S :> sig datatype t = A end = struct \
       datatype t = datatype u end val x : u = S.A",
      "test.sml:1:95: type mismatch in a `val` pattern and its definition: \
       expected u, found S.t" ) ]


let () =
  Alcotest.run
    "typing"
    [ ("types", List.map type_test type_cases);
      ( "bit patterns",
        List.map type_test bit_type_cases
        @ List.map error_test bit_error_cases
        @ List.map type_test build_type_cases
        @ List.map type_test parse_type_cases
        @ List.map error_test parse_error_cases
        @ List.map error_test build_error_cases );
      ( "structures",
        List.map type_test structure_cases
        @ List.map error_test structure_error_cases
        @ [ Alcotest.test_case "@ ignores a user List" `Quick
              append_ignores_user_list;
            Alcotest.test_case "evaluation order" `Quick evaluation_order;
            Alcotest.test_case "basis scope" `Quick basis_scope;
            Alcotest.test_case "open bound" `Quick open_bound;
            Alcotest.test_case "alias paths" `Quick alias_paths ] );
      ( "signatures",
        List.map type_test signature_cases
        @ List.map error_test signature_error_cases );
      ("errors", List.map error_test error_cases);
      ( "regions",
        List.map type_test region_cases
        @ List.map error_test region_error_cases );
      ( "marks",
        List.map type_test mark_cases
        @ List.map error_test mark_error_cases
        @ List.map type_test mark_solving_cases
        @ List.map error_test mark_solving_error_cases );
      ( "bounds",
        [ Alcotest.test_case "too deep" `Quick too_deep;
          Alcotest.test_case "deep but within" `Quick deep_but_within;
          Alcotest.test_case "too much work" `Quick too_much_work;
          Alcotest.test_case "doubling abbreviations" `Quick
            doubling_abbreviations;
          Alcotest.test_case "doubling parameterized abbreviations" `Quick
            doubling_parameterized_abbreviations;
          Alcotest.test_case "doubling sealed" `Quick doubling_sealed;
          Alcotest.test_case "doubling includes" `Quick doubling_includes;
          Alcotest.test_case "doubling large signatures" `Quick
            doubling_large_signatures;
          Alcotest.test_case "doubling deep variables" `Quick
            doubling_deep_variables;
          Alcotest.test_case "doubling long paths" `Quick doubling_long_paths;
          Alcotest.test_case "long names shared" `Quick long_names_shared;
          Alcotest.test_case "including chain" `Quick including_chain;
          Alcotest.test_case "nested signatures" `Quick nested_signatures;
          Alcotest.test_case "doubling constructor argument" `Quick
            doubling_constructor_argument;
          Alcotest.test_case "deep sealed" `Quick deep_sealed;
          Alcotest.test_case "doubling eqtype equality" `Quick
            doubling_eqtype_equality;
          Alcotest.test_case "wide datatype" `Quick wide_datatype;
          Alcotest.test_case "wide record" `Quick wide_record;
          Alcotest.test_case "large sealed body" `Quick large_sealed_body;
          Alcotest.test_case "long type variable list" `Quick
            long_type_variable_list;
          Alcotest.test_case "listed type variables bound" `Quick
            listed_type_variables_bound;
          Alcotest.test_case "regular shared parts" `Quick
            regular_shared_parts;
          Alcotest.test_case "regular closed abbreviation" `Quick
            regular_closed_abbreviation;
          Alcotest.test_case "regular same-shaped parts" `Quick
            regular_same_shaped_parts;
          Alcotest.test_case "regular many parameters" `Quick
            regular_many_parameters;
          Alcotest.test_case "regular one parameter reused" `Quick
            regular_one_parameter_reused ] );
      ( "typed tree",
        List.map meaning_test meaning_cases );
      ("closed trees", List.map closed_test type_cases);
      ( "generated",
        [ QCheck_alcotest.to_alcotest
            ~rand:(Random.State.make [| 17 |])
            generated_answers ] ) ]
