(* Driver: one program from its source text to the two sections of its
   image.

   The stages, in order: the Basis and the source are typed as one closed
   program (Parse, Basis, Infer); its matches are checked (Match_check),
   the one way to the evaluator's write-back of the top-level values
   (Write_back); monomorphization from the entry (Mono); lowering (Lower),
   validated (Core_check), and on the lowered program the locality rules
   (Locality_check), the limits of a call (Call_limits) and the effect
   annotations (Effect_summary), before any optimization; calls through
   known closures made direct (Known_closures), from the closure
   identities the validated program carries, and arity raising
   (Arity_raising), which validates its output, and match compilation
   (Match_compile), validated; SSA construction (Ssa_build),
   validated (Ssa_check), its closures held to the captures the locality
   check read, and switch folding (Switch_folding) and the sinking of
   field loads (Load_sinking), each of which takes
   the verdict before it and validates its own output; slot assignment
   (Slots), validated (Slots_check); emission (Emit); and the
   sections (Code_sections).  A self tail call is built as a jump to the
   function's entry and a match compiled by the column heuristic, the
   compiler's choices; the other settings are tests' off switches.  How a
   switch searches its keys is the caller's [search]: the command line
   passes the compiler's choice, the differential test both.

   A stage that refuses the program stops with [Refused] and its
   diagnostics, one line each: one for each refusal of Match_check, which
   reports every match the program gets wrong, one for each finding of the
   locality check, and one from any other stage, which stops at the first
   problem.  A validator that refuses a
   stage's output, or the compiler's internal-error funnel
   (Internal_error), stops with
   [Internal]: the program may be correct, the compiler is not.  [program]
   and [listing] catch both, through the module's one exit [caught].
   Each stage's describe function writes the text; one that leaves out
   its span gets it here, first, as every diagnostic starts.

   Entry points: [program]; [sections] and [listing] of what it built.
   Caller: Cli (smlmc build). *)

type refusal = Refused of string list | Internal of string

exception Stopped of refusal

let max_path_bytes = 4096

let entry = { Ast.qualifiers = []; name = "main" }

type options = {
  search : Emit.switch_search;
  order : Emit.block_order;
  merging : Emit.merging;
  arity : Arity_raising.switch;
  value_calls : Known_closures.calls;
  switches : Switch_folding.switch;
  field_loads : Load_sinking.switch;
  coalescing : Slots.coalescing;
  bit_tests : Match_compile.bit_tests;
  closures : Mono.switch;
  branches : Slots_ir.branches;
  additions : Slots.additions;
}

let chosen =
  {
    search = Search_tree;
    order = Chained;
    merging = Merge_equal;
    arity = Raise;
    value_calls = All;
    switches = Fold;
    field_loads = Sink;
    coalescing = Coalesce;
    bit_tests = Shared;
    closures = Keep_closures;
    branches = Compare_then_branch;
    additions = Load_constant;
  }

let refuse_each texts = raise (Stopped (Refused texts))

let refuse text = refuse_each [ text ]

let internal text = raise (Stopped (Internal text))

let at span text = Span.describe span ^ ": " ^ text

let parsed ~path text =
  if String.length path > max_path_bytes then
    refuse
      (Printf.sprintf "the source path is longer than %d bytes" max_path_bytes)
  else
    match Parse.program ~path text with
    | Ok program -> program
    | Error error -> refuse (Parse.describe error)

let typed program =
  match Infer.program ~basis:(Basis.declarations ()) program with
  | Ok closed -> closed
  | Error error -> refuse (Type_error.describe error)

let checked closed =
  match Match_check.closed closed with
  | Ok checked -> checked
  | Error errors -> refuse_each (List.map Match_check.describe errors)

(* The program written back. *)
let written checked =
  match Write_back.program checked with
  | Ok written -> written
  | Error stopped -> refuse (Eval.describe_stop stopped)

let settled names ~entry written =
  match Mono.program names written [ entry ] with
  | Ok mono -> mono
  | Error (Entry _ as error) -> refuse (Mono.describe_error error)
  | Error (Walk walk as error) ->
      refuse (at walk.span (Mono.describe_error error))

let validated (verdict : (Core_check.t, Core_check.failure) result) =
  match verdict with
  | Ok checked -> checked
  | Error failure ->
      internal
        (at failure.span
           ("Core_check: "
           ^ Core_check.invariant_name failure.invariant
           ^ ": " ^ failure.what))

(* The locality rules checked on the validated core program: the verdict's
   token, or a refusal with a diagnostic for each finding. *)
let locality_checked layout checked =
  match Locality_check.verdict layout checked with
  | Ok accepted -> accepted
  | Error (facts, findings) ->
      refuse_each
        (List.map
           (fun (span, text) -> at span text)
           (Locality_diagnostic.diagnostics facts findings))
  | exception Invalid_argument what -> Internal_error.unlocated what

(* Refuses each violation of an annotation that a function of [checked],
   the core program the locality rules accepted, carries: at the
   annotation, with its path.  The check runs before every optimization,
   so no optimization or off switch of one changes its verdict; no later
   stage gives a function an effect its summary lacks, so the verdict
   holds for the emitted code. *)
let effects_held layout checked =
  match Effect_summary.check layout checked with
  | [] -> ()
  | violations ->
      refuse_each
        (List.map
           (fun (violation : Effect_summary.violation) ->
             at violation.annotation.span (Effect_summary.describe violation))
           violations)

(* The core program the locality rules accepted, after its verdicts on the
   limits of a call and on the effect annotations, which no later stage
   changes, and the shapes of its objects. *)
let lowered authority expansion mono =
  match Lower.program authority expansion mono with
  | Error error -> refuse (at error.span (Lower.describe_error error))
  | Ok lowered -> (
      let accepted =
        locality_checked (Mono.layout mono) (validated (Core_check.check lowered))
      in
      let checked = Locality_check.program accepted in
      match Call_limits.check (Mono.layout mono) checked with
      | Error error -> refuse (at error.span (Call_limits.describe_error error))
      | Ok () -> (
          effects_held (Mono.layout mono) checked;
          match Layout.shapes (Mono.layout mono) checked with
          | Error too_large ->
              refuse
                (at too_large.span (Layout.describe_too_large_object too_large))
          | Ok shapes -> (accepted, shapes)))

let decided bit_tests names checked =
  match
    Match_compile.program names Heuristic bit_tests ~limit:Match_compile.max_work
      checked
  with
  | Ok decided -> validated (Core_check.check decided)
  | Error error -> refuse (at error.span (Match_compile.describe_error error))

let validated_ssa stage (verdict : (Ssa_check.t, Ssa_check.failure) result) =
  match verdict with
  | Ok checked -> checked
  | Error failure ->
      internal
        (at failure.span
           ("Ssa_check: " ^ stage
           ^ Ssa_check.invariant_name failure.invariant
           ^ ": " ^ failure.what))

(* The SSA form of [decided], whose values [names] numbered, its closures
   held to [captures], those of the core program the locality verdict
   read. *)
let ssa options layout names captures decided =
  let built =
    validated_ssa ""
      (Ssa_check.check captures (Ssa_build.program Jump_to_entry names decided))
  in
  let folded =
    validated_ssa "after switch folding: " (Switch_folding.program options.switches built)
  in
  validated_ssa "after load sinking: "
    (Load_sinking.program options.field_loads layout names folded)

let validated_slots layout checked slots =
  match Slots_check.check layout checked slots with
  | Ok assigned -> assigned
  | Error failure ->
      internal ("Slots_check: " ^ Slots_check.invariant_name failure.invariant)

(* The slots of [built] under the two families of instructions
   [options.branches] and [options.additions] turn on.  Either can need a
   slot more than going without: a test made at its branch keeps two
   operands live where one result was, and places taken one by one can fall
   out worse for a smaller need.  So a function whose frame is too large
   under them is compiled as if both were off, one of [apart], and is
   refused only if it is too large so. *)
let assigned options layout built =
  let rec assign apart =
    let checked =
      validated_ssa "after branch fusion: "
        (Branch_fusion.program options.branches layout ~apart built)
    in
    match
      Slots.program options.coalescing ~apart options.branches options.additions layout checked
    with
    | Ok slots -> validated_slots layout checked slots
    | Error { func; _ }
      when (options.branches = Compare_and_branch || options.additions = Add_constant)
           && not (List.exists (Core_name.same_func func) apart) ->
        assign (func :: apart)
    | Error refusal -> refuse (Slots.describe refusal)
  in
  assign []

(* The validated core program, after the verdict on the limits of a call,
   with the calls through a value of known code made direct as
   [options.value_calls] says (Known_closures): under [All] every one, the
   calls the locality rules read through a value's type among them, under
   [Known_names] only the calls lowering made direct; each read from the
   closure identities [checked] carries, which lowering's fixpoint marked,
   so nothing is solved again.  Then each full application of a function
   that only builds a closure made a call of the closure's code
   (Arity_raising), whose own validation of its output is the one taken. *)
let raised options names layout checked =
  validated
    (Arity_raising.program options.arity names layout
       (Known_closures.direct_calls options.value_calls checked))

let emitted options layout shapes constants assigned =
  match
    Emit.program options.search options.order options.merging layout shapes
      constants assigned
  with
  | Ok program -> program
  | Error refusal -> refuse (Emit.describe refusal)

let sections (functions : Emit.func list) =
  match
    Code_sections.write
      (List.map (fun (func : Emit.func) -> func.code) functions)
  with
  | Ok sections -> sections
  | Error rule ->
      refuse
        ((Image.form_rule_info rule).name
        ^ ": the program's code does not fit an image")

(* Every field of Layout's shapes fits once the count does, so an argument
   error of the writer is the compiler's. *)
let shape_section (emitted : Emit.program) shapes =
  match
    Shape_section.write
      (Shape_entries.entries ~function_id:emitted.function_id shapes)
  with
  | exception Invalid_argument what -> Internal_error.unlocated what
  | Ok section -> section
  | Error rule ->
      refuse
        ((Image.shape_rule_info rule).name
        ^ ": the program's shapes do not fit an image")

(* The constant section, placed from the SSA program's objects: the ones
   liveness and emission look constructors up in. *)
let placed_constants shapes assigned =
  match Constant_section.place shapes (Slots_check.program assigned).objects with
  | Ok placed -> placed
  | Error refusal -> refuse (Constant_section.describe refusal)

type t = {
  assigned : Slots_check.t;
  emitted : Emit.program;
  sections : Code_sections.t;
  shapes : Shape_section.t;
  constants : string;
  classes : Container.process_class list;
  functions_as_code : string option;  (* for the listing *)
}

(* The program with functions as code, made from the program as written
   [mono], lowered and put to every check of a core program: its instances and
   the checks' verdict on it, or why it has none, for the listing.  Nothing is
   compiled from it. *)
let functions_as_code expansion mono = function
  | Mono.Keep_closures -> None
  | Give_code -> (
      let names, authority = Core_name.program_names () in
      match
        Mono.with_code names Mono.chosen_figures
          ~expanded:(Combinator_expansion.expands expansion)
          mono
      with
      | Error error -> Some ("refused: " ^ Mono.describe_error error ^ "\n")
      | Ok coded ->
          let verdict =
            match lowered authority expansion coded with
            | _ -> "checks: accepted\n"
            | exception Stopped (Refused texts) ->
                "checks: refused: " ^ String.concat "; " texts ^ "\n"
          in
          Some (Mono.describe coded ^ verdict))

let compiled options ~entry ~path text =
  let names, authority = Core_name.program_names () in
  let elaborated = checked (typed (parsed ~path text)) in
  let program = written elaborated in
  let mono = settled names ~entry program in
  let layout = Mono.layout mono in
  let expansion = Combinator_expansion.of_checked elaborated in
  let accepted, shapes = lowered authority expansion mono in
  let functions_as_code = functions_as_code expansion mono options.closures in
  let raised = raised options names layout (Locality_check.program accepted) in
  let decided_by bit_tests = decided bit_tests names raised in
  let built decided =
    let assigned =
      assigned options layout
        (ssa options layout names (Ssa_check.captures accepted) decided)
    in
    let constants = placed_constants shapes assigned in
    let emitted = emitted options layout shapes constants assigned in
    {
      assigned;
      emitted;
      sections = sections emitted.functions;
      shapes = shape_section emitted shapes;
      constants = Emit.constant_bytes layout constants;
      classes = [];
      functions_as_code;
    }
  in
  (* Trees that share bit tests can take more code and more slots than each
     rule's own, and many small ones in a function can pass what a branch
     spans or a frame holds, which only the stages after them count.  So a
     program they refuse is built again with no test shared; where that is
     refused too, for a match that compiles only shared perhaps, the first
     refusal is the program's. *)
  let first = decided_by options.bit_tests in
  match options.bit_tests with
  | Each_rule -> built first
  | Shared -> (
      match built first with
      | shared -> shared
      | exception (Stopped (Refused _) as refusal) -> (
          match built (decided_by Each_rule) with
          | own -> own
          | exception Stopped (Refused _) -> raise refusal))

(* The module's one exit: a refusal or the internal-error funnel's stop as
   its [refusal]. *)
let caught run =
  match run () with
  | result -> Ok result
  | exception Stopped refusal -> Error refusal
  | exception Internal_error.Stop { span = Some span; what } ->
      Error (Internal (at span what))
  | exception Internal_error.Stop { span = None; what } ->
      Error (Internal what)

let program options ~path text =
  caught (fun () -> compiled options ~entry ~path text)

(* The function of an app's one entry, the first root, which is emitted
   first. *)
let entry_function = 0

(* The words of the entry function's frame. *)
let entry_frame (emitted : Emit.program) =
  (List.nth emitted.functions entry_function).code.last_slot + 1

let app options ~(manifest : Manifest.t) ~path text =
  caught (fun () ->
      let t = compiled options ~entry:manifest.entry ~path text in
      let frame = 4 * entry_frame t.emitted in
      if manifest.stack_bytes < frame then
        refuse
          (Printf.sprintf
             "process class %s: stack_bytes is %d, and the frame of its entry function alone needs %d"
             manifest.name manifest.stack_bytes frame);
      { t with
        classes =
          [ { Container.entry = entry_function;
              stack_bytes = manifest.stack_bytes;
              heap_space_bytes = manifest.heap_space_bytes;
              scratch_bytes = manifest.scratch_bytes } ] })

let sections t = t.sections
let shapes t = t.shapes
let constants t = t.constants
let duplicate_bytes t = t.emitted.duplicate_bytes

let closure_sites t =
  let functions = t.emitted.functions in
  let entries =
    Code_sections.entries (List.map (fun (func : Emit.func) -> func.code) functions)
  in
  List.concat
    (List.map2
       (fun entry (func : Emit.func) ->
         List.map (fun (pc, site) -> (entry + pc, site)) func.closure_sites)
       entries functions)

let image t = caught (fun () -> Container.write t.sections t.shapes ~constants:t.constants
    ~classes:t.classes)

let listing t =
  caught (fun () ->
      Listing.text t.assigned t.emitted t.sections
      ^
      match t.functions_as_code with
      | None -> ""
      | Some program -> "functions as code, not compiled:\n" ^ program)
