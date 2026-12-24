(* Tests of the front end and the evaluator over generated well-typed
   programs (Program_gen): each prints as text that parses back to it,
   Infer types it and gives each top-level binder the type the generator
   intended, Match_check accepts every match in it, and Eval answers a
   value for each binder or stops at a language fault, never raising,
   and the same answer each time.  The programs compute with floats as
   well ([Program_gen.generate ~floats:true]), so the last two hold of
   float arithmetic too; and each law holds of programs without objects
   and of programs that build objects and read them back
   ([~objects:true]). *)

(* The parts of a type the generator's types can be: Infer's type and the
   generator's are compared in these terms. *)
type shape =
  | Integer_shape of Types.integer
  | Float_shape of Types.float_format
  | Bool_shape
  | Tuple_shape of shape list
  | Datatype_shape of string
  | Function_shape of { domain : shape; range : shape }
  | Container_shape of { container : string; element : shape }
      (** a list, a ref, an array or a vector *)
  | Region_shape
  | Other_shape of string  (** a type the generator never intends *)

let describe_one ty =
  match Types.describe [ ty ] with
  | [ described ] -> described
  | _ -> Alcotest.fail "describe answered the wrong count"

let rec shape_of_type ty =
  if Types.is_region ty then Region_shape
  else
  match Types.view ty with
  | Constructed { tycon = Builtin (Integer integer); args = _ } ->
      Integer_shape integer
  | Constructed { tycon = Builtin (Float format); args = _ } ->
      Float_shape format
  | Constructed { tycon = Builtin Bool; args = _ } -> Bool_shape
  | Constructed { tycon = Datatype _ | Abstract _; args = _ } ->
      Datatype_shape (describe_one ty)
  | Tuple components -> Tuple_shape (List.map shape_of_type components)
  | Function { domain; range } ->
      Function_shape
        { domain = shape_of_type domain; range = shape_of_type range }
  | Constructed { tycon = Builtin List; args = [ element ] } ->
      container_shape "list" element
  | Constructed { tycon = Builtin Ref; args = [ element ] } ->
      container_shape "ref" element
  | Constructed { tycon = Builtin Array; args = [ element ] } ->
      container_shape "array" element
  | Constructed { tycon = Builtin Vector; args = [ element ] } ->
      container_shape "vector" element
  | Constructed
      {
        tycon =
          Builtin
            ( Char | String | List | Option | Result | Ref | Array | Vector
            | Bytes | Bits | Pid | Mailbox | Service | Reply_to | Device | Kind _ );
        args = _;
      }
  | Variable _ | Record _ ->
      Other_shape (describe_one ty)

and container_shape container element =
  Container_shape { container; element = shape_of_type element }

let rec shape_of_ty : Program_gen.ty -> shape = function
  | Integer integer -> Integer_shape integer
  | Float format -> Float_shape format
  | Bool -> Bool_shape
  | Tuple components -> Tuple_shape (List.map shape_of_ty components)
  | Data datatype -> Datatype_shape datatype.datatype_name
  | Text -> Other_shape "string"
  | List element -> container_shape_of_ty "list" element
  | Ref element -> container_shape_of_ty "ref" element
  | Array element -> container_shape_of_ty "array" element
  | Vector element -> container_shape_of_ty "vector" element
  | Arrow { domain; range } ->
      Function_shape { domain = shape_of_ty domain; range = shape_of_ty range }

and container_shape_of_ty container element =
  Container_shape { container; element = shape_of_ty element }

(* None for a loop, whose type the generator leaves unsaid. *)
let shape_of_binder : Program_gen.binder_ty -> shape option = function
  | Value_ty ty -> Some (shape_of_ty ty)
  | Loop_ty -> None
  | Function_ty { region; params; result } ->
      let params =
        (if region then [ Region_shape ] else []) @ List.map shape_of_ty params
      in
      let domain =
        match params with [ single ] -> single | _ -> Tuple_shape params
      in
      Some (Function_shape { domain; range = shape_of_ty result })

(* The type of every binder of a top-level declaration, in source order;
   a datatype declaration binds none the generator records. *)
let binder_types (dec : Typed_tree.dec) =
  match dec.desc with
  | Val bindings ->
      List.map
        (fun ({ pattern; _ } : Typed_tree.val_binding) -> pattern.ty)
        bindings
  | Fun { functions; _ } ->
      List.map
        (fun (f : Typed_tree.function_binding) -> f.function_ty)
        functions
  | Datatype _ | Local _ -> []

let print (generated : Program_gen.t) = Pretty.program generated.program

let round_trips (generated : Program_gen.t) =
  match Parse.program ~path:"test.sml" (print generated) with
  | Ok reparsed -> Strip.program reparsed = Strip.program generated.program
  | Error error -> QCheck2.Test.fail_report (Parse.describe error)

let typed_exn (generated : Program_gen.t) =
  match Basis_fixture.infer generated.program with
  | Ok typed -> typed
  | Error error -> QCheck2.Test.fail_report (Type_error.describe error)

let has_intended_types (generated : Program_gen.t) =
  let found =
    List.map shape_of_type
      (List.concat_map binder_types
         (Basis_fixture.program_part (typed_exn generated)))
  in
  let intended binder shape =
    match (shape_of_binder binder.Program_gen.binder_ty, shape) with
    | Some intended, _ -> shape = intended
    | None, Function_shape _ -> true
    | ( None,
        ( Integer_shape _ | Float_shape _ | Bool_shape | Tuple_shape _
        | Datatype_shape _ | Container_shape _ | Region_shape
        | Other_shape _ ) )
      ->
        false
  in
  List.compare_lengths generated.binders found = 0
  && List.for_all2 intended generated.binders found

(* The typed tree, which the match check accepts. *)
let checked_exn generated =
  let typed = typed_exn generated in
  match Match_check.program typed with
  | Ok () -> typed
  | Error errors ->
      QCheck2.Test.fail_report
        (String.concat "\n" (List.map Match_check.describe errors))

let passes_match_check generated =
  let (_ : Typed_tree.program) = checked_exn generated in
  true

(* What the evaluator answers, as text: each binding, then the stop. *)
let answer typed =
  let outcome = Eval.program typed in
  let bound =
    List.map
      (fun (binding : Eval.binding) ->
        Value_var.name binding.var ^ " = " ^ Value_text.describe binding.value)
      (Basis_fixture.program_bindings outcome.bindings)
  in
  match outcome.stopped with
  | None -> bound
  | Some stopped -> bound @ [ Eval.describe_stop stopped ]

(* A value for every binder, or a stop at a language fault.  The
   generated programs use nothing the evaluator refuses, and fuel bounds
   their recursion, so any other stop is a failure. *)
let evaluates (generated : Program_gen.t) =
  let outcome = Eval.program (checked_exn generated) in
  match outcome.stopped with
  | None ->
      List.length (Basis_fixture.program_bindings outcome.bindings)
      = List.length generated.binders
  | Some { stop = Fault _; _ } -> true
  | Some
      ({ stop =
            Unsupported _ | Too_deep | Step_bound _ | Region_ended _
            | Region_stored _;
          _ } as
       stopped) ->
      QCheck2.Test.fail_report (Eval.describe_stop stopped)

let evaluates_the_same generated =
  answer (checked_exn generated) = answer (checked_exn generated)

let with_floats = Program_gen.generate ~floats:true ~objects:false

(* [law] of 2000 programs, with objects as [objects] says. *)
let property ~objects name law =
  let named = if objects then name ^ ", with objects" else name in
  QCheck2.Test.make ~name:named ~count:2_000 ~print
    (Program_gen.generate ~floats:true ~objects)
    law

let rec has_float = function
  | Float_shape _ -> true
  | Integer_shape _ | Bool_shape | Datatype_shape _ | Region_shape
  | Other_shape _ ->
      false
  | Tuple_shape components -> List.exists has_float components
  | Function_shape { domain; range } -> has_float domain || has_float range
  | Container_shape { element; _ } -> has_float element

(* The properties above say nothing of floats unless the programs use
   them: some of a fixed sample's binders have a float in their type. *)
let floats_drawn () =
  let sample =
    QCheck2.Gen.generate ~rand:(Random.State.make [| 38 |]) ~n:200 with_floats
  in
  let count =
    List.length
      (List.filter
         (fun (generated : Program_gen.t) ->
           List.exists
             (fun binder ->
               Option.fold ~none:false ~some:has_float
                 (shape_of_binder binder.Program_gen.binder_ty))
             generated.binders)
         sample)
  in
  Alcotest.(check bool)
    (Printf.sprintf "%d of 200 programs bind a float" count)
    true
    (count >= 20)

let properties =
  List.concat_map
    (fun objects ->
      let make = property ~objects in
      [ make "a generated program prints as text that parses back to it"
          round_trips;
        make
          "typing gives each binder of a generated program its intended type"
          has_intended_types;
        make
          "every match of a generated program is exhaustive, none redundant"
          passes_match_check;
        make "evaluation answers a value for each binder, or a fault"
          evaluates;
        make "evaluation answers the same each time" evaluates_the_same ])
    [ false; true ]

let () =
  Alcotest.run
    "program generator"
    [ ( "generated",
        List.map
          (fun test ->
            QCheck_alcotest.to_alcotest
              ~rand:(Random.State.make [| 38 |])
              test)
          properties
        @ [ Alcotest.test_case "floats are drawn" `Quick floats_drawn ] ) ]
