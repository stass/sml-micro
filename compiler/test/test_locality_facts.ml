(* Tests of the locality facts (Locality_facts): the print of the core
   program of small programs, compared whole with rows worked out by hand
   from the fact schema, and the same text from two lowerings of one
   program.  And the cost of the checker that reads those rows
   (Locality_check): how often it evaluates a function and computes the
   provenance of a value. *)

let checked_exn text =
  let program =
    match Parse.program ~path:"test.sml" text with
    | Ok program -> program
    | Error error -> Alcotest.fail (Parse.describe error)
  in
  let closed =
    match Basis_fixture.closed program with
    | Ok closed -> closed
    | Error error -> Alcotest.fail (Type_error.describe error)
  in
  match Match_check.closed closed with
  | Ok checked -> checked
  | Error errors -> Alcotest.fail (String.concat "\n" (List.map Match_check.describe errors))

(* The rows of the facts of [text] with the entry [fun main () = call]
   after it, lowered with fresh names each time, [drawn] of them made and
   dropped first so the core program numbers its names otherwise. *)
let rows ?(drawn = 0) ~call text =
  let closed = checked_exn (text ^ "fun main () = " ^ call ^ "\n") in
  let written =
    match Write_back.program closed with
    | Ok written -> written
    | Error stopped -> Alcotest.fail (Eval.describe_stop stopped)
  in
  let names, authority = Core_name.program_names () in
  let span = Span.of_lexing (Lexing.dummy_pos, Lexing.dummy_pos) in
  for _ = 1 to drawn do
    ignore (Core_name.func names "drawn" span)
  done;
  match Mono.program names written [ { qualifiers = []; name = "main" } ] with
  | Error error -> Alcotest.fail (Mono.describe_error error)
  | Ok mono -> (
      match Lower.program authority (Combinator_expansion.of_checked closed) mono with
      | Error error -> Alcotest.fail (Lower.describe_error error)
      | Ok program -> (
          match Core_check.check program with
          | Ok checked -> Locality_facts.rows (Mono.layout mono) checked
          | Error failure -> Alcotest.fail (Core_check.invariant_name failure.invariant)))

let facts ?drawn ~call text = Locality_facts.text (rows ?drawn ~call text)

(* With FACTS set, every print is appended to the file it names, the
   expected rows of a new test being worked out against it. *)
let check_facts ~call text expected =
  let actual = facts ~call text in
  (match Sys.getenv_opt "FACTS" with
  | Some path ->
      let out = open_out_gen [ Open_append; Open_creat ] 0o644 path in
      output_string out (actual ^ "=====\n");
      close_out out
  | None -> ());
  Alcotest.(check string) "facts" (String.concat "\n" expected ^ "\n") actual

let regions_source =
  "datatype t = Leaf | Node of t * int\n\
   fun cell (r : region, x : int) = !(ref x at r)\n\
   fun keep (n : t) = n\n\
   fun f (x : int) =\n\
  \  region r limit 64 in\n\
  \    let val c = ref (Node (Leaf, x)) at r\n\
  \        val n = Node (Leaf, x) at r\n\
  \        val k = (fn (y : int) => y + x) at r\n\
  \        val g = fn (s : region, y : int) => !(ref y at s)\n\
  \        val m = case keep n of Node (p, _) => p | Leaf => n\n\
  \        val outer = region q limit 32 in Node (Leaf, x) end\n\
  \    in cell (r, x) + k 1 + g (r, x) end\n\
  \  end\n"

let regions () =
  check_facts ~call:"f 1" regions_source
    [
      "fntype(id: :t0).";
      "fntype(id: :t1).";
      "type_region(type: :t1).";
      "fntype(id: :t2).";
      "type_param(type: :t2, index: 1, mark: :local).";
      "fn(id: :deref_t2).";
      "native(fn: :deref_t2, type: :t2).";
      "fn(id: :f0).";
      "call(id: :c0, fn: :f0).";
      "direct(call: :c0, callee: :f1).";
      "tail(site: :c0).";
      "fn(id: :f1).";
      "block(id: :r0, fn: :f1).";
      "tail(site: :r0).";
      "value(id: :v0, fn: :f1).";
      "within(site: :v0, block: :r0).";
      "value(id: :v1, fn: :f1).";
      "within(site: :v1, block: :r0).";
      "standalone(value: :v1).";
      "heap_alloc(value: :v0).";
      "part(whole: :v0, part: :v1).";
      "value(id: :v2, fn: :f1).";
      "within(site: :v2, block: :r0).";
      "region_alloc(value: :v2, region: :r0).";
      "store(id: :s0, fn: :f1, target: :v2, value: :v0).";
      "within(site: :s0, block: :r0).";
      "value(id: :v3, fn: :f1).";
      "within(site: :v3, block: :r0).";
      "value(id: :v4, fn: :f1).";
      "within(site: :v4, block: :r0).";
      "standalone(value: :v4).";
      "region_alloc(value: :v3, region: :r0).";
      "part(whole: :v3, part: :v4).";
      "value(id: :v5, fn: :f1).";
      "within(site: :v5, block: :r0).";
      "closure(value: :v5, code: :f2, type: :t0).";
      "region_alloc(value: :v5, region: :r0).";
      "call(id: :c1, fn: :f1).";
      "direct(call: :c1, callee: :f4).";
      "call_arg(call: :c1, index: 1, value: :v3).";
      "within(site: :c1, block: :r0).";
      "value(id: :v6, fn: :f1).";
      "call_result(call: :c1, index: 1, value: :v6).";
      "value(id: :v7, fn: :f1).";
      "within(site: :v7, block: :r0).";
      "value(id: :v8, fn: :f1).";
      "within(site: :v8, block: :r0).";
      "flow(from: :v6, to: :v8).";
      "flow(from: :v8, to: :v7).";
      "flow(from: :v3, to: :v7).";
      "block(id: :r1, fn: :f1).";
      "within(site: :r1, block: :r0).";
      "value(id: :v9, fn: :f1).";
      "within(site: :v9, block: :r1).";
      "value(id: :v10, fn: :f1).";
      "within(site: :v10, block: :r1).";
      "standalone(value: :v10).";
      "heap_alloc(value: :v9).";
      "part(whole: :v9, part: :v10).";
      "value(id: :v11, fn: :f1).";
      "block_result(block: :r1, index: 1, value: :v9, out: :v11).";
      "call(id: :c2, fn: :f1).";
      "direct(call: :c2, callee: :f5).";
      "call_region(call: :c2, region: :r0).";
      "within(site: :c2, block: :r0).";
      "call(id: :c3, fn: :f1).";
      "direct(call: :c3, callee: :f2).";
      "call_env(call: :c3, value: :v5).";
      "within(site: :c3, block: :r0).";
      "value(id: :v12, fn: :f1).";
      "within(site: :v12, block: :r0).";
      "standalone(value: :v12).";
      "closure(value: :v12, code: :f3, type: :t1).";
      "call(id: :c4, fn: :f1).";
      "direct(call: :c4, callee: :f3).";
      "call_env(call: :c4, value: :v12).";
      "call_region(call: :c4, region: :r0).";
      "within(site: :c4, block: :r0).";
      "fn(id: :f2).";
      "fn(id: :f3).";
      "region_param(fn: :f3, id: :r2).";
      "value(id: :v13, fn: :f3).";
      "region_alloc(value: :v13, region: :r2).";
      "call(id: :c5, fn: :f3).";
      "direct(call: :c5, callee: :deref_t2).";
      "call_arg(call: :c5, index: 1, value: :v13).";
      "tail(site: :c5).";
      "fn(id: :f4).";
      "value(id: :v14, fn: :f4).";
      "param(fn: :f4, index: 1, value: :v14, mark: :plain).";
      "return(fn: :f4, index: 1, value: :v14).";
      "fn(id: :f5).";
      "region_param(fn: :f5, id: :r3).";
      "value(id: :v15, fn: :f5).";
      "region_alloc(value: :v15, region: :r3).";
      "call(id: :c6, fn: :f5).";
      "direct(call: :c6, callee: :deref_t2).";
      "call_arg(call: :c6, index: 1, value: :v15).";
      "tail(site: :c6).";
    ]

let functions_source =
  "datatype t = Leaf | Node of t * int\n\
   fun size (n : local t) = case n of Leaf => 0 | Node (_, k) => k\n\
   fun apply (g : local t -> int, v : local t) = g v\n\
   fun adder (n : int) = fn (m : int) => n + m\n\
   fun f (x : int) =\n\
  \  let val box = Node (Leaf, x)\n\
  \      val pick = fn () => box\n\
  \      fun count n = if n = 0 then size (pick ()) else count (n - 1)\n\
  \      val ap = apply\n\
  \      val h = adder\n\
  \  in count 3 + ap (size, box) + h x 1 end\n"

let functions () =
  check_facts ~call:"f 1" functions_source
    [
      "fntype(id: :t0).";
      "type_result(type: :t0, index: 1, mark: :plain).";
      "fntype(id: :t1).";
      "type_param(type: :t1, index: 1, mark: :local).";
      "fntype(id: :t2).";
      "type_param(type: :t2, index: 1, mark: :plain).";
      "type_param_function(type: :t2, index: 1, of: :t1).";
      "type_param(type: :t2, index: 2, mark: :local).";
      "fntype(id: :t3).";
      "fntype(id: :t4).";
      "type_result(type: :t4, index: 1, mark: :plain).";
      "type_result_function(type: :t4, index: 1, of: :t3).";
      "fn(id: :f0).";
      "call(id: :c0, fn: :f0).";
      "direct(call: :c0, callee: :f1).";
      "tail(site: :c0).";
      "fn(id: :f1).";
      "value(id: :v0, fn: :f1).";
      "value(id: :v1, fn: :f1).";
      "standalone(value: :v1).";
      "heap_alloc(value: :v0).";
      "part(whole: :v0, part: :v1).";
      "value(id: :v2, fn: :f1).";
      "closure(value: :v2, code: :f2, type: :t0).";
      "heap_alloc(value: :v2).";
      "capture(closure: :v2, index: 1, value: :v0).";
      "call(id: :c1, fn: :f1).";
      "direct(call: :c1, callee: :f9).";
      "call_arg(call: :c1, index: 2, value: :v2).";
      "value(id: :v3, fn: :f1).";
      "standalone(value: :v3).";
      "closure(value: :v3, code: :f3, type: :t2).";
      "call(id: :c2, fn: :f1).";
      "indirect(call: :c2, target: :v3).";
      "value(id: :v4, fn: :f1).";
      "standalone(value: :v4).";
      "closure(value: :v4, code: :f5, type: :t1).";
      "call_arg(call: :c2, index: 1, value: :v4).";
      "call_arg(call: :c2, index: 2, value: :v0).";
      "value(id: :v5, fn: :f1).";
      "standalone(value: :v5).";
      "closure(value: :v5, code: :f4, type: :t4).";
      "call(id: :c3, fn: :f1).";
      "indirect(call: :c3, target: :v5).";
      "value(id: :v6, fn: :f1).";
      "function(value: :v6, type: :t3).";
      "call_result(call: :c3, index: 1, value: :v6).";
      "call(id: :c4, fn: :f1).";
      "indirect(call: :c4, target: :v6).";
      "fn(id: :f2).";
      "value(id: :v7, fn: :f2).";
      "env(fn: :f2, index: 1, value: :v7).";
      "return(fn: :f2, index: 1, value: :v7).";
      "fn(id: :f3).";
      "value(id: :v8, fn: :f3).";
      "function(value: :v8, type: :t1).";
      "param(fn: :f3, index: 1, value: :v8, mark: :plain).";
      "value(id: :v9, fn: :f3).";
      "param(fn: :f3, index: 2, value: :v9, mark: :local).";
      "call(id: :c5, fn: :f3).";
      "direct(call: :c5, callee: :f6).";
      "call_arg(call: :c5, index: 1, value: :v8).";
      "call_arg(call: :c5, index: 2, value: :v9).";
      "tail(site: :c5).";
      "fn(id: :f4).";
      "call(id: :c6, fn: :f4).";
      "direct(call: :c6, callee: :f7).";
      "tail(site: :c6).";
      "value(id: :v10, fn: :f4).";
      "function(value: :v10, type: :t3).";
      "call_result(call: :c6, index: 1, value: :v10).";
      "return(fn: :f4, index: 1, value: :v10).";
      "fn(id: :f5).";
      "value(id: :v11, fn: :f5).";
      "param(fn: :f5, index: 1, value: :v11, mark: :local).";
      "call(id: :c7, fn: :f5).";
      "direct(call: :c7, callee: :f10).";
      "call_arg(call: :c7, index: 1, value: :v11).";
      "tail(site: :c7).";
      "fn(id: :f6).";
      "value(id: :v12, fn: :f6).";
      "function(value: :v12, type: :t1).";
      "param(fn: :f6, index: 1, value: :v12, mark: :plain).";
      "value(id: :v13, fn: :f6).";
      "param(fn: :f6, index: 2, value: :v13, mark: :local).";
      "call(id: :c8, fn: :f6).";
      "indirect(call: :c8, target: :v12).";
      "call_arg(call: :c8, index: 1, value: :v13).";
      "tail(site: :c8).";
      "fn(id: :f7).";
      "value(id: :v14, fn: :f7).";
      "closure(value: :v14, code: :f8, type: :t3).";
      "heap_alloc(value: :v14).";
      "return(fn: :f7, index: 1, value: :v14).";
      "fn(id: :f8).";
      "fn(id: :f9).";
      "value(id: :v15, fn: :f9).";
      "function(value: :v15, type: :t0).";
      "param(fn: :f9, index: 2, value: :v15, mark: :plain).";
      "known_code(value: :v15, code: :f2).";
      "call(id: :c9, fn: :f9).";
      "direct(call: :c9, callee: :f2).";
      "call_env(call: :c9, value: :v15).";
      "value(id: :v16, fn: :f9).";
      "call_result(call: :c9, index: 1, value: :v16).";
      "call(id: :c10, fn: :f9).";
      "direct(call: :c10, callee: :f10).";
      "call_arg(call: :c10, index: 1, value: :v16).";
      "tail(site: :c10).";
      "call(id: :c11, fn: :f9).";
      "direct(call: :c11, callee: :f9).";
      "call_arg(call: :c11, index: 2, value: :v15).";
      "tail(site: :c11).";
      "fn(id: :f10).";
      "value(id: :v17, fn: :f10).";
      "param(fn: :f10, index: 1, value: :v17, mark: :local).";
    ]

let operations_source =
  "datatype t = Leaf | Node of t * int\n\
   datatype w = W of t\n\
   fun keep (n : t) = n\n\
   fun f (x : int) =\n\
  \  let val a = Array.array (2, Leaf)\n\
  \      val c = ref Leaf\n\
  \      val _ = c := Node (Leaf, x)\n\
  \      val _ = Array.update (a, 0, !c)\n\
  \      val e = Array.sub (a, 1)\n\
  \      val v = W e\n\
  \  in region r limit 16 in\n\
  \       let val m = Array.length a in keep (case v of W y => y) end\n\
  \     end\n\
  \  end\n"

let operations () =
  check_facts ~call:"f 1" operations_source
    [
      "fntype(id: :t0).";
      "type_param(type: :t0, index: 2, mark: :plain).";
      "type_result(type: :t0, index: 1, mark: :plain).";
      "fntype(id: :t1).";
      "type_param(type: :t1, index: 1, mark: :local).";
      "type_result(type: :t1, index: 1, mark: :plain).";
      "fntype(id: :t2).";
      "type_param(type: :t2, index: 1, mark: :local).";
      "type_param(type: :t2, index: 3, mark: :plain).";
      "fntype(id: :t3).";
      "type_param(type: :t3, index: 1, mark: :local).";
      "fn(id: :array_t0).";
      "native(fn: :array_t0, type: :t0).";
      "fn(id: :deref_t1).";
      "native(fn: :deref_t1, type: :t1).";
      "fn(id: :arrayUpdate_t2).";
      "native(fn: :arrayUpdate_t2, type: :t2).";
      "fn(id: :arraySub_t1).";
      "native(fn: :arraySub_t1, type: :t1).";
      "fn(id: :arrayLength_t3).";
      "native(fn: :arrayLength_t3, type: :t3).";
      "fn(id: :f0).";
      "call(id: :c0, fn: :f0).";
      "direct(call: :c0, callee: :f1).";
      "tail(site: :c0).";
      "value(id: :v0, fn: :f0).";
      "call_result(call: :c0, index: 1, value: :v0).";
      "return(fn: :f0, index: 1, value: :v0).";
      "fn(id: :f1).";
      "call(id: :c1, fn: :f1).";
      "direct(call: :c1, callee: :array_t0).";
      "value(id: :v1, fn: :f1).";
      "standalone(value: :v1).";
      "call_arg(call: :c1, index: 2, value: :v1).";
      "value(id: :v2, fn: :f1).";
      "call_result(call: :c1, index: 1, value: :v2).";
      "value(id: :v3, fn: :f1).";
      "heap_alloc(value: :v3).";
      "value(id: :v4, fn: :f1).";
      "standalone(value: :v4).";
      "store(id: :s0, fn: :f1, target: :v3, value: :v4).";
      "value(id: :v5, fn: :f1).";
      "value(id: :v6, fn: :f1).";
      "standalone(value: :v6).";
      "heap_alloc(value: :v5).";
      "part(whole: :v5, part: :v6).";
      "store(id: :s1, fn: :f1, target: :v3, value: :v5).";
      "call(id: :c2, fn: :f1).";
      "direct(call: :c2, callee: :deref_t1).";
      "call_arg(call: :c2, index: 1, value: :v3).";
      "value(id: :v7, fn: :f1).";
      "call_result(call: :c2, index: 1, value: :v7).";
      "call(id: :c3, fn: :f1).";
      "direct(call: :c3, callee: :arrayUpdate_t2).";
      "call_arg(call: :c3, index: 1, value: :v2).";
      "call_arg(call: :c3, index: 3, value: :v7).";
      "call(id: :c4, fn: :f1).";
      "direct(call: :c4, callee: :arraySub_t1).";
      "call_arg(call: :c4, index: 1, value: :v2).";
      "value(id: :v8, fn: :f1).";
      "call_result(call: :c4, index: 1, value: :v8).";
      "value(id: :v9, fn: :f1).";
      "flow(from: :v8, to: :v9).";
      "block(id: :r0, fn: :f1).";
      "tail(site: :r0).";
      "call(id: :c5, fn: :f1).";
      "direct(call: :c5, callee: :arrayLength_t3).";
      "call_arg(call: :c5, index: 1, value: :v2).";
      "within(site: :c5, block: :r0).";
      "value(id: :v10, fn: :f1).";
      "within(site: :v10, block: :r0).";
      "value(id: :v11, fn: :f1).";
      "within(site: :v11, block: :r0).";
      "flow(from: :v9, to: :v11).";
      "flow(from: :v11, to: :v10).";
      "call(id: :c6, fn: :f1).";
      "direct(call: :c6, callee: :f2).";
      "call_arg(call: :c6, index: 1, value: :v10).";
      "within(site: :c6, block: :r0).";
      "tail(site: :c6).";
      "value(id: :v12, fn: :f1).";
      "call_result(call: :c6, index: 1, value: :v12).";
      "value(id: :v13, fn: :f1).";
      "block_result(block: :r0, index: 1, value: :v12, out: :v13).";
      "return(fn: :f1, index: 1, value: :v13).";
      "fn(id: :f2).";
      "value(id: :v14, fn: :f2).";
      "param(fn: :f2, index: 1, value: :v14, mark: :plain).";
      "return(fn: :f2, index: 1, value: :v14).";
    ]

(* A name bound to a [fn] inside a function is known code, so [g 1] is a
   direct call of its closure; [h], an alias of it bound inside the
   function, is a function value, so [h 2] is a call through its type, as
   is the call through [h] inside [twice], which takes [h] as a captured
   parameter. *)
let alias_source =
  "fun f (x : int) =\n\
  \  let val g = fn (y : int) => y + x\n\
  \      val h = g\n\
  \      fun twice n = if n = 0 then h 3 else twice (n - 1)\n\
  \  in g 1 + h 2 + twice 1 end\n"

let alias () =
  check_facts ~call:"f 1" alias_source
    [
      "fntype(id: :t0).";
      "fn(id: :f0).";
      "call(id: :c0, fn: :f0).";
      "direct(call: :c0, callee: :f1).";
      "tail(site: :c0).";
      "fn(id: :f1).";
      "value(id: :v0, fn: :f1).";
      "closure(value: :v0, code: :f2, type: :t0).";
      "heap_alloc(value: :v0).";
      "call(id: :c1, fn: :f1).";
      "direct(call: :c1, callee: :f2).";
      "call_env(call: :c1, value: :v0).";
      "call(id: :c2, fn: :f1).";
      "indirect(call: :c2, target: :v0).";
      "call(id: :c3, fn: :f1).";
      "direct(call: :c3, callee: :f3).";
      "call_arg(call: :c3, index: 2, value: :v0).";
      "fn(id: :f2).";
      "fn(id: :f3).";
      "value(id: :v1, fn: :f3).";
      "function(value: :v1, type: :t0).";
      "param(fn: :f3, index: 2, value: :v1, mark: :plain).";
      "known_code(value: :v1, code: :f2).";
      "call(id: :c4, fn: :f3).";
      "indirect(call: :c4, target: :v1).";
      "tail(site: :c4).";
      "call(id: :c5, fn: :f3).";
      "direct(call: :c5, callee: :f3).";
      "call_arg(call: :c5, index: 2, value: :v1).";
      "tail(site: :c5).";
    ]

let deterministic () =
  Alcotest.(check string) "facts" (facts ~call:"f 1" regions_source)
    (facts ~drawn:5 ~call:"f 1" regions_source)

(* The functions of code the rows name: every [fn] row but those of
   native functions, which have a [native] row each. *)
let code_functions rows =
  let count relation =
    String.split_on_char '\n' (Locality_facts.text rows)
    |> List.filter (String.starts_with ~prefix:(relation ^ "("))
    |> List.length
  in
  count "fn" - count "native"

(* The tail-call rule computes the components of the direct calls only
   where a region block exists: a recursive program without one computes
   none and is accepted; one whose recursive call is the last thing its
   region block does computes them over every function and is refused. *)
let components_only_with_a_region () =
  let region_free =
    rows ~call:"walk (Leaf, Leaf)"
      "datatype t = Leaf | Node of t * int\n\
       fun walk (n : t, acc : t) =\n\
      \  case n of Leaf => acc | Node (m, k) => walk (m, Node (acc, k))\n"
  in
  let result = Locality_check.check region_free in
  Alcotest.(check int) "components without a region" 0 result.components;
  Alcotest.(check (list string)) "findings without a region" []
    (List.map Locality_check.label result.findings);
  let in_a_region =
    rows ~call:"loop 3"
      "fun loop (n : int) : int =\n\
      \  region r limit 64 in if n = 0 then 0 else loop (n - 1) end\n"
  in
  let result = Locality_check.check in_a_region in
  Alcotest.(check bool) "components with a region" true (result.components > 0);
  Alcotest.(check (list string)) "findings with a region" [ "region_never_left" ]
    (List.map Locality_check.label result.findings)

(* With no cycle of calls, each function is evaluated once: after every
   function whose summary it reads. *)
let evaluations_without_a_cycle () =
  let rows = rows ~call:"f 1" regions_source in
  Alcotest.(check int) "evaluations" (code_functions rows) (Locality_check.check rows).evaluations

(* A function that calls itself and whose summary grows is evaluated once
   more, to find its summary unchanged; the function that calls it, after
   it in the worklist, only once. *)
let evaluations_with_recursion () =
  let rows =
    rows ~call:"walk (Leaf, Leaf)"
      "datatype t = Leaf | Node of t * int\n\
       fun walk (n : t, acc : t) =\n\
      \  case n of Leaf => acc | Node (m, k) => walk (m, Node (acc, k))\n"
  in
  Alcotest.(check int) "evaluations" (code_functions rows + 1)
    (Locality_check.check rows).evaluations

(* Each value's provenance is computed once in an evaluation, however many
   paths of operands reach it: [grow] builds a chain of objects in its
   region, each holding the one before twice, and returns the last, so
   its summary reads 2^depth paths through [depth] values.  With no cycle
   each function is evaluated once, so the visits are at most the values
   the rows name. *)
let visits_with_shared_operands () =
  let depth = 16 in
  let lines =
    List.init depth (fun i -> Printf.sprintf "      val n%d = Two (n%d, n%d) at r\n" (i + 1) i i)
  in
  let source =
    "datatype t = Leaf | Two of t * t\n\
     fun grow (r : region, n0 : t) =\n\
    \  let\n" ^ String.concat "" lines
    ^ Printf.sprintf "  in n%d end\n" depth
  in
  let rows =
    rows source
      ~call:"region r limit 4096 in (case grow (r, Leaf) of Leaf => 0 | Two _ => 1) end"
  in
  let values =
    String.split_on_char '\n' (Locality_facts.text rows)
    |> List.filter (String.starts_with ~prefix:"value(")
    |> List.length
  in
  let result = Locality_check.check rows in
  Alcotest.(check int) "evaluations" (code_functions rows) result.evaluations;
  Alcotest.(check bool)
    (Printf.sprintf "visits %d at least the chain %d, at most the values %d" result.visits depth
       values)
    true
    (result.visits >= depth && result.visits <= values)

(* Each operation that keeps a value beyond its function, as a body that
   keeps the parameter [n], with the parameters it needs before [n].  A body
   with [n] marked local is a violation where it stands, the finding
   named; the same body with [n] unmarked makes its function retain [n],
   so a caller that passes it a local value violates at the call. *)
(* A parameter of the body, and the argument [main] passes it. *)
type param = { name : string; type_ : string; argument : string }

type retaining = {
  operation : string;
  before : param list;
  body : string;
  finding : string;
}

let retaining_operations =
  let c = { name = "c"; type_ = "t ref"; argument = "ref Leaf" } in
  [
    {
      operation = "a part of a heap object";
      before = [];
      body = "size (Node (n, 0))";
      finding = "local_in_heap_object";
    };
    {
      operation = "a capture of a heap closure";
      before = [];
      body = "let val h = fn (y : int) => size n + y in h 1 end";
      finding = "heap_closure_captures_local";
    };
    {
      operation = "a capture of a region closure whose code keeps it";
      before = [ c ];
      body =
        "region s limit 64 in\n\
        \  let val k = (fn (y : int) => let val _ = c := n in y end) at s in k 3 end\n\
         end";
      finding = "closure_retains_local_capture";
    };
    {
      operation = "an argument a type leaves unmarked";
      before = [ { name = "g"; type_ = "t -> int"; argument = "size" } ];
      body = "g n";
      finding = "local_argument_retained";
    };
    {
      operation = "a value stored in a mutable field";
      before = [ c ];
      body = "c := n";
      finding = "local_in_mutable_field";
    };
  ]

let retaining_prefix =
  "datatype t = Leaf | Node of t * int\nfun size (n : t) = case n of Leaf => 0 | Node (_, k) => k\n"

let found_labels ~call text =
  List.map Locality_check.label (Locality_check.check (rows ~call text)).findings

let retaining_call op fn =
  Printf.sprintf "%s (%s)" fn
    (String.concat ", " (List.map (fun param -> param.argument) op.before @ [ "Node (Leaf, 1)" ]))

let retaining_params op n_type =
  String.concat ", "
    (List.map (fun param -> param.name ^ " : " ^ param.type_) op.before @ [ "n : " ^ n_type ])

let retained_directly op () =
  let source =
    retaining_prefix ^ "fun direct (" ^ retaining_params op "local t" ^ ") =\n" ^ op.body ^ "\n"
  in
  Alcotest.(check (list string)) op.operation [ op.finding ]
    (found_labels ~call:(retaining_call op "direct") source)

let retained_through_a_caller op () =
  let source =
    retaining_prefix ^ "fun keep (" ^ retaining_params op "t" ^ ") =\n" ^ op.body ^ "\n"
    ^ "fun caller (" ^ retaining_params op "local t" ^ ") =\n  keep ("
    ^ String.concat ", " (List.map (fun param -> param.name) op.before @ [ "n" ])
    ^ ")\n"
  in
  Alcotest.(check (list string)) op.operation [ "local_argument_retained" ]
    (found_labels ~call:(retaining_call op "caller") source)

(* A program has no writer of its own: it is lent one, at a [local]
   parameter.  [lent] stands for what lends it, a call that never returns. *)
let lending =
  "fun lent () : Buffer.writer = lent ()\n\
   fun lend (f : (local Buffer.writer) -> int) = f (lent ())\n"

(* Each way a value outlives a call, at a writer: the operation, the program
   with the [use] that does it, and the one finding; no finding where the
   program only uses the writer it is lent. *)
let writers_lent =
  [
    ( "a ref",
      "fun use w = lend (fn w => let val r = ref w in 0 end)",
      [ "local_in_mutable_field" ] );
    ( "an option in a ref",
      "fun use w = let val kept = ref NONE in lend (fn w => (kept := SOME w; 0)) end",
      [ "local_in_mutable_field" ] );
    ( "an array",
      "fun use w = let val a = Array.array (1, w) in lend (fn w => (Array.update (a, 0, w); 0)) end",
      [ "local_argument_retained" ] );
    ( "a new array",
      "fun use w = lend (fn w => Array.length (Array.array (2, w)))",
      [ "local_argument_retained" ] );
    ("a list", "fun use w = lend (fn w => List.length [w])", [ "local_in_heap_object" ]);
    ( "a closure",
      "fun use w = let val later = ref (fn () => 0) in\n\
      \  lend (fn w => (later := (fn () => case Buffer.buildInto (w, <<1:u8>>) of _ => 1); 0)) end",
      [ "heap_closure_captures_local" ] );
    ( "a closure in a region whose code keeps it",
      "fun use w = let val kept = ref w in lend (fn w => region r limit 64 in\n\
      \  let val k = (fn () => (kept := w; 0)) at r in k () end end) end",
      [ "closure_retains_local_capture" ] );
    ( "a result",
      "fun back (f : (local Buffer.writer) -> Buffer.writer) = f (lent ())\n\
       fun use w = let val _ = back (fn w => w) in 0 end",
      [ "fn_use_result_borrows" ] );
    ( "a function that keeps it",
      "fun keep (w : Buffer.writer) = ref w\n\
       fun use w = lend (fn w => let val _ = keep w in 0 end)",
      [ "local_argument_retained" ] );
    ( "an abstract type",
      "structure S :> sig type t val up : local Buffer.writer -> local t end =\n\
      \  struct type t = Buffer.writer fun up (w : local t) = w end\n\
       fun use w = lend (fn w => let val r = ref (S.up w) in 0 end)",
      [ "local_in_mutable_field" ] );
    ( "appends, alone and in a loop",
      "fun put (w : Buffer.writer, n : int) =\n\
      \  if n = 0 then 0 else case Buffer.buildInto (w, <<n:i32>>) of Ok () => put (w, n - 1) | Err _ => n\n\
       fun use w = lend (fn w => put (w, 3))",
      [] );
    ( "an option handed to a function",
      "fun put (w : Buffer.writer option) =\n\
      \  case w of SOME w => (case Buffer.buildInto (w, <<1:u8>>) of _ => 1) | NONE => 0\n\
       fun use w = lend (fn w => put (SOME w))",
      [] );
    ( "a closure in a region",
      "fun use w = lend (fn w => region r limit 64 in\n\
      \  let val k = (fn () => case Buffer.buildInto (w, <<1:u8>>) of _ => 1) at r in k () + k () end end)",
      [] );
  ]

let writer_lent (name, source, findings) =
  Alcotest.test_case name `Quick (fun () ->
      Alcotest.(check (list string)) name findings
        (found_labels ~call:"use (lent ())" (lending ^ source ^ "\n")))

let () =
  Alcotest.run "locality facts"
    [
      ( "print",
        [
          Alcotest.test_case "region blocks, placement and region parameters" `Quick regions;
          Alcotest.test_case "function values, marks and known code" `Quick functions;
          Alcotest.test_case "operations on refs and arrays, a flat value, a tail call in a block"
            `Quick operations;
          Alcotest.test_case "a call through an alias bound inside a function" `Quick alias;
          Alcotest.test_case "the same text from two lowerings" `Quick deterministic;
        ] );
      ( "check",
        [
          Alcotest.test_case "each function evaluated once with no cycle" `Quick
            evaluations_without_a_cycle;
          Alcotest.test_case "a recursive function evaluated once more" `Quick
            evaluations_with_recursion;
          Alcotest.test_case "each value visited once however many paths reach it" `Quick
            visits_with_shared_operands;
          Alcotest.test_case "components of the calls only with a region block" `Quick
            components_only_with_a_region;
        ] );
      ( "retention",
        List.concat_map
          (fun op ->
            [
              Alcotest.test_case ("directly: " ^ op.operation) `Quick (retained_directly op);
              Alcotest.test_case ("through a caller: " ^ op.operation) `Quick
                (retained_through_a_caller op);
            ])
          retaining_operations );
      ("a writer lent", List.map writer_lent writers_lent);
    ]
