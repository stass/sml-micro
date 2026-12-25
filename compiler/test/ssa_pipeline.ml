(* The stages before slot assignment, as the tests of Slots and Emit run
   them: typing and the match check, the evaluator's write-back,
   monomorphization, lowering with the locality verdict and the verdict on
   the limits of a call, every call through a known closure made direct,
   match compilation and SSA construction, each checked where the compiler
   checks it. *)

let typed ?(basis = false) text =
  let closed =
    if basis then Basis_fixture.closed text else Infer.program ~basis:[] text
  in
  match closed with
  | Error error -> Error (Type_error.describe error)
  | Ok closed -> (
      match Match_check.closed closed with
      | Ok checked -> Ok checked
      | Error errors ->
          Error
            (String.concat "\n" (List.map Match_check.describe errors)))

let core_refused (failure : Core_check.failure) =
  "Core_check: "
  ^ Core_check.invariant_name failure.invariant
  ^ ": " ^ failure.what

(* The stages through the core program the locality rules accepted and
   the verdict on the limits of a call: the program the effect check
   reads, before any optimization. *)
let through_acceptance (names, authority) (closed : Match_check.checked) =
  let ( let* ) = Result.bind in
  let* written =
    Result.map_error Eval.describe_stop (Write_back.program closed)
  in
  let* mono =
    Result.map_error Mono.describe_error
      (Mono.program names written [ { qualifiers = []; name = "main" } ])
  in
  let* lowered = Result.map_error Lower.describe_error (Lower.program authority
          (Combinator_expansion.of_checked closed)
          mono) in
  let* checked = Result.map_error core_refused (Core_check.check lowered) in
  let locality_refused (_facts, findings) =
    "Locality_check: "
    ^ String.concat "; " (List.map Locality_check.text findings)
  in
  let* accepted =
    Result.map_error locality_refused
      (Locality_check.verdict (Mono.layout mono) checked)
  in
  let* () =
    Result.map_error Call_limits.describe_error
      (Call_limits.check (Mono.layout mono) checked)
  in
  Ok (mono, checked, accepted)

(* The stages through arity raising, taken as [arity] says, with the program the
   locality rules accepted and its shapes. *)
let through_raising arity closed =
  let ((names, _) as program_names) = Core_name.program_names () in
  let ( let* ) = Result.bind in
  let* mono, checked, accepted = through_acceptance program_names closed in
  let* shapes =
    Result.map_error Layout.describe_too_large_object
      (Layout.shapes (Mono.layout mono) ~messages:[] checked)
  in
  let* direct =
    Result.map_error core_refused
      (Arity_raising.program arity names (Mono.layout mono)
         (Known_closures.direct_calls All checked))
  in
  Ok (Mono.layout mono, shapes, accepted, names, direct)

let raised closed =
  Result.map
    (fun (layout, _, _, names, raised) -> (names, layout, raised))
    (through_raising Raise closed)

(* The stages through the core program SSA construction takes, with the
   arity of known functions raised as [arity] says. *)
let core arity closed =
  let ( let* ) = Result.bind in
  let* layout, shapes, accepted, names, direct = through_raising arity closed in
  let* decided =
    Result.map_error Match_compile.describe_error
      (Match_compile.program names Heuristic Shared
         ~limit:Match_compile.max_work
         direct)
  in
  let* decided = Result.map_error core_refused (Core_check.check decided) in
  Ok (layout, shapes, accepted, names, decided)

let accepted closed =
  Result.map
    (fun (mono, _, accepted) -> (Mono.layout mono, Locality_check.program accepted))
    (through_acceptance (Core_name.program_names ()) closed)

let decided ?(arity = Arity_raising.Raise) closed =
  Result.map (fun (layout, _, _, _, decided) -> (layout, decided)) (core arity closed)

let compiled ?(switches = Switch_folding.Fold) ?(refs = Local_refs.Keep_refs) ?(lengths = Known_lengths.Read_each_time)
    ?(objects = Separate_objects.Tell_apart) ?(repeats = Value_numbering.Compute_again)
    ?(flat_refs = Flat_refs.Keep_objects) ?(forwarding = Forwarding.Read_after_joins)
    ?(constructions = Constant_objects.Build_each) ?(sinking = Sinking.Keep_places) self closed =
  let ( let* ) = Result.bind in
  let* layout, shapes, accepted, names, decided = core Keep_arity closed in
  let ssa_refused stage (failure : Ssa_check.failure) =
    "Ssa_check: " ^ stage ^ Ssa_check.invariant_name failure.invariant
  in
  let* form =
    Result.map_error
      (fun ({ operation; _ } : Ssa_build.not_compiled) ->
        Device_kind.spelled operation ^ " has no SSA form")
      (Ssa_build.program self names decided)
  in
  let* built =
    Result.map_error (ssa_refused "") (Ssa_check.check (Ssa_check.captures accepted) form)
  in
  let* folded = Result.map_error (ssa_refused "after switch folding: ") (Switch_folding.program switches built) in
  let* held =
    Result.map_error (ssa_refused "after local refs: ") (Local_refs.program refs names folded)
  in
  let* measured =
    Result.map_error (ssa_refused "after known lengths: ") (Known_lengths.program lengths held)
  in
  let* numbered =
    Result.map_error (ssa_refused "after value numbering: ")
      (Value_numbering.program repeats objects measured)
  in
  let* held =
    Result.map_error
      (ssa_refused "after constant objects: ")
      (Constant_objects.program constructions layout numbered)
  in
  let* flat, layout =
    Result.map_error (ssa_refused "after flat refs: ") (Flat_refs.program flat_refs layout held)
  in
  let* forwarded =
    Result.map_error (ssa_refused "after forwarding: ")
      (Forwarding.program forwarding objects names flat)
  in
  let* sunk =
    Result.map_error
      (ssa_refused "after sinking: ")
      (Sinking.program sinking layout names forwarded)
  in
  Ok (layout, shapes, sunk)
