(* Driver: one program from its source text to the two sections of its
   image.

   The stages, in order: the Basis and the source are typed as one closed
   program (Parse, Basis, Infer); its matches are checked (Match_check),
   the one way to the evaluator's write-back of the top-level values
   (Write_back); monomorphization from the entry (Mono); the types of the
   messages it sends (App_messages); lowering (Lower),
   validated (Core_check), and on the lowered program the locality rules
   (Locality_check), the limits of a call (Call_limits) and the effect
   annotations (Effect_summary), before any optimization; calls through
   known closures made direct (Known_closures), from the closure
   identities the validated program carries, arity raising
   (Arity_raising), which validates its output, the functions nothing
   reaches dropped and copies of small functions made for the calls
   Inlining chooses, validated, the copies off among the compiler's
   choices, and match compilation (Match_compile), validated; SSA
   construction (Ssa_build),
   validated (Ssa_check), its closures held to the captures the locality
   check read, and switch folding (Switch_folding), the refs that never
   leave their function made values (Local_refs), the work that the
   ranges of integers make needless left out (Known_ranges), the values the
   program has already used again (Value_numbering), the objects built of
   constants alone held in the image (Constant_objects), the refs that live only in
   their object stored flat in it (Flat_refs), what refs hold followed over
   joins and loops (Forwarding) and the moving of work to the
   paths that need it (Sinking), each of which takes
   the verdict before it and validates its own output; slot assignment
   (Slots), validated (Slots_check); emission (Emit); and the
   sections (Code_sections).  A self tail call is built as a jump to the
   function's entry and a match compiled by the column heuristic, the
   compiler's choices; the other settings are tests' off switches.

   Where functions are given as code (Mono), the program as written is made and
   put to every check of a core program first; then a second core program is
   made with its functions as code, put to the same checks, and sent through
   the rest.  Where a stage refuses it, or refuses the copies Inlining makes,
   the program as written is built with every call kept, and then with further
   choices given up in turn ([in_order]).  How a
   switch searches its keys is the caller's [search]: the command line
   passes the compiler's choice, the differential test both.

   A stage that refuses the program stops with [Refused] and its
   diagnostics, one line each: one for each refusal of Match_check, which
   reports every match the program gets wrong, one for each finding of the
   locality check, one for each message operation whose type no message has,
   and one from any other stage, which stops at the first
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

type options = {
  search : Emit.switch_search;
  order : Emit.block_order;
  jumps : Emit.jumps;
  merging : Emit.merging;
  fields : Emit.field_steps;
  field_sums : Emit.field_additions;
  arity : Arity_raising.switch;
  value_calls : Known_closures.calls;
  refs : Local_refs.switch;
  switches : Switch_folding.switch;
  lengths : Known_lengths.switch;
  ranges : Known_ranges.switch;
  addresses : Known_ranges.addresses;
  objects : Separate_objects.switch;
  repeats : Value_numbering.switch;
  constructions : Constant_objects.switch;
  sinking : Sinking.switch;
  flat_refs : Flat_refs.switch;
  forwarding : Forwarding.switch;
  loop_tests : Held_bounds.switch;
  loop_constants : Loop_constants.switch;
  coalescing : Slots.coalescing;
  bit_tests : Match_compile.bit_tests;
  closures : Mono.switch;
  branches : Slots_ir.branches;
  additions : Slots.additions;
  elements : Slots.elements;
  calls : Inlining.switch;
  first_tests : Inlining.first_tests;
}

let chosen =
  {
    search = Search_tree;
    order = Tests_last;
    jumps = Jump_past_jumps;
    merging = Merge_equal;
    fields = Fields_together;
    field_sums = Add_in_place;
    arity = Raise;
    value_calls = All;
    refs = Hold_values;
    switches = Fold;
    lengths = Reuse_lengths;
    ranges = Use_ranges;
    addresses = Constants_in_steps;
    objects = Tell_apart;
    repeats = Reuse_values;
    constructions = Hold_in_image;
    sinking = Sink;
    flat_refs = Store_flat;
    forwarding = Follow_paths;
    loop_tests = Hold_bounds;
    loop_constants = Load_before_loops;
    coalescing = Coalesce;
    bit_tests = Shared;
    closures = Give_code Mono.chosen_figures;
    branches = Compare_and_branch;
    additions = Add_constant;
    elements = Access_in_place;
    calls = Copy_calls Inlining.chosen_figures;
    first_tests = Test_at_call Inlining.chosen_figures;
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

let typed (answer : (Infer.closed, Type_error.t) result) =
  match answer with
  | Ok closed -> closed
  | Error error -> refuse (Type_error.describe error)

(* What a judge says of the project file, a refusal at the place it names. *)
let placed judge =
  match Toml_table.judged judge with Ok answer -> answer | Error reason -> refuse reason

(* Why the entry that [stated] names, or that its table leaves out, is no entry
   of a process class, if so. *)
let entry_refusal (closed : Infer.closed) (stated : Manifest.process_class) =
  let described text =
    Printf.sprintf "process class %s: its entry %s %s" stated.name
      (Process_entry.spelled stated.entry) text
  in
  let is_stated = Toml_table.states stated.table "entry" in
  let without = Toml_table.without stated.table "entry" ^ ", so the entry is main" in
  let absent ~found ~where_stated =
    if is_stated then Some (described where_stated)
    else
      match
        Toml_table.judged (fun () ->
            Toml_table.refuse_without stated.table "entry"
              ~line:"entry = \"NAME\", the function that the process starts at"
              "so the entry is main, and %s" found)
      with
      | Ok no_text -> no_text
      | Error text -> Some text
  in
  let refused (var : Value_var.t) ty text =
    let shown =
      match Types.describe [ ty ] with
      | [ shown ] -> shown
      | _ -> Internal_error.unlocated "describe answered the wrong count"
    in
    let text = described (Printf.sprintf text shown) in
    Some (at (Value_var.span var) (if is_stated then text else text ^ "; " ^ without))
  in
  match Process_entry.find closed.environment closed.typed stated.entry with
  | Ok { form = Process { devices = _ :: _ as devices; message = _ }; _ } ->
      let count = List.length devices in
      if count > Image.greatest_needs then
        Some
          (described
             (Printf.sprintf "takes %d devices, and a process has at most %d" count
                Image.greatest_needs))
      else if stated.start <> 1 || stated.slots <> 1 then
        Some
          (described
             "takes devices, which one process holds at a time, so the class states start = 1 \
              and slots = 1")
      else None
  | Ok { form = Process { devices = []; message = _ } | Unit_function; _ } -> None
  | Ok { form = Other_type; var; ty } ->
      refused var ty
        "has type %s; expected unit * t mailbox -> unit, where t is the type of the \
         process's messages, or with a record of the devices of the process in the \
         place of unit, each field of the type of a kind of device, such as Pin.output"
  | Error (Polymorphic { var; ty }) ->
      refused var ty
        "has the polymorphic type %s; only the messages and the result may be of a free \
         type, which is then unit: write the type of the first parameter, () or a record \
         of devices such as {led : Pin.output}, annotate a mailbox whose messages hold a \
         free type, as in `mailbox : t Process.mailbox`, and return ()"
  | Error Unbound -> absent ~where_stated:"names no value" ~found:"the program has no function main"
  | Error Not_function ->
      let where_stated = "is not a function that a top-level fun declares" in
      absent ~where_stated ~found:("main " ^ where_stated)

(* A class with one started process has a service, and services are numbered
   through these classes in the manifest's order. *)
let service_of (stated : Manifest.process_class) : Infer.service option =
  if stated.start = 1 then Some { class_name = stated.name; entry = stated.entry } else None

let typed_app ~kinds (classes : Manifest.process_class list) program =
  let closed =
    typed
      (Infer.app ~basis:(Basis.declarations ()) ~kinds
         ~services:(List.filter_map service_of classes)
         program)
  in
  match List.filter_map (entry_refusal closed) classes with
  | [] -> closed
  | refusals -> refuse_each refusals

let checked closed =
  match Match_check.closed closed with
  | Ok checked -> checked
  | Error errors -> refuse_each (List.map Match_check.describe errors)

(* The program written back. *)
let written checked =
  match Write_back.program checked with
  | Ok written -> written
  | Error stopped -> refuse (Eval.describe_stop stopped)

(* The messages the program sends, with their descriptors, checked under the
   app's limit, as are those of each entry's mailbox.  [class_names] gives the
   process class of each entry, in order, and [on_limit] what a refusal adds
   where another limit could admit the type. *)
let sendable ~message_limit ~on_limit ~class_names mono =
  match App_messages.check mono ~limit:message_limit with
  | Ok messages -> messages
  | Error refusals ->
      refuse_each
        (List.map
           (fun (refusal : App_messages.refusal) ->
             let text = App_messages.describe refusal ^ on_limit refusal.error.refusal in
             at refusal.error.span
               (match refusal.met with
               | Operation | Registration | Watch _ -> text
               | Mailbox { entry } -> (
                   match List.nth_opt class_names entry with
                   | Some name ->
                       Printf.sprintf "process class %s: the messages of its mailbox: %s" name text
                   | None -> "the messages of the entry's mailbox: " ^ text)))
           refusals)

(* The instances of a program, or the refusal to make them. *)
let settled : (Mono.t, Mono.error) result -> Mono.t = function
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

(* Refuses, in [checked], the core program the locality rules accepted, each
   violation of an annotation, at the annotation, and each function that may
   be the callback of a scoped call and waits, at the function, with its path.  The check runs before every optimization,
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
             at (Effect_summary.place violation) (Effect_summary.describe violation))
           violations)

(* The shapes of the objects of [checked] and of its messages. *)
let shapes_of layout descriptors checked =
  match
    Layout.shapes layout ~messages:(Schema_entries.vectors descriptors) checked
  with
  | Ok shapes -> shapes
  | Error too_large ->
      refuse (at too_large.span (Layout.describe_too_large_object too_large))

(* The core program the locality rules accepted, after its verdicts on the
   limits of a call, on the effect annotations and on the sizes of its
   objects, which no later stage changes. *)
let lowered authority expansion ~services messages mono =
  let needs =
    List.concat_map
      (List.map (fun ({ kind; _ } : Process_entry.device) -> kind))
      (Mono.needs mono)
  in
  let descriptors = App_messages.descriptors messages in
  match Lower.program ~processes:{ messages = Some messages; services; needs } authority expansion mono with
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
          let (_ : Layout.shapes) = shapes_of (Mono.layout mono) descriptors checked in
          accepted))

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
   read, and the layout of its objects. *)
let ssa options layout names captures decided =
  let form =
    match Ssa_build.program Jump_to_entry names decided with
    | Ok form -> form
    | Error { operation; span } ->
        refuse
          (at span
             (Device_kind.spelled operation
             ^ " is not compiled yet: the compiler makes no code for an operation whose driver \
                lends memory to a callback, only for one of the form call"))
  in
  let built =
    validated_ssa ""
      (Ssa_check.check captures form)
  in
  let folded =
    validated_ssa "after switch folding: " (Switch_folding.program options.switches built)
  in
  let held =
    validated_ssa "after local refs: " (Local_refs.program options.refs names folded)
  in
  let measured =
    validated_ssa "after known lengths: " (Known_lengths.program options.lengths held)
  in
  let ranged =
    validated_ssa "after known ranges: " (Known_ranges.program options.ranges options.addresses names measured)
  in
  let numbered =
    validated_ssa "after value numbering: "
      (Value_numbering.program options.repeats options.objects ranged)
  in
  let held =
    validated_ssa "after constant objects: "
      (Constant_objects.program options.constructions layout numbered)
  in
  let flat, layout =
    match Flat_refs.program options.flat_refs layout held with
    | Ok flat -> flat
    | Error failure -> (validated_ssa "after flat refs: " (Error failure), layout)
  in
  let flat =
    validated_ssa "after forwarding: "
      (Forwarding.program options.forwarding options.objects names flat)
  in
  ( validated_ssa "after sinking: " (Sinking.program options.sinking layout names flat),
    layout )

let validated_slots layout checked slots =
  match Slots_check.check layout checked slots with
  | Ok assigned -> assigned
  | Error failure ->
      internal ("Slots_check: " ^ Slots_check.invariant_name failure.invariant)

(* The slots of [built], its tests made at their branches first where
   [options.branches] says so, its loops then turned where
   [options.loop_tests] does, and the constants a loop loads each pass
   loaded before it where [options.loop_constants] does. *)
let assigned options names layout built =
  let fused =
    validated_ssa "after branch fusion: " (Branch_fusion.program options.branches layout built)
  in
  let checked =
    validated_ssa "after held bounds: "
      (Held_bounds.program options.loop_tests layout names fused)
  in
  let checked =
    validated_ssa "after loop constants: "
      (Loop_constants.program options.loop_constants
         (Slots.func options.coalescing options.branches options.additions options.elements)
         options.additions layout names checked)
  in
  match Slots.program options.coalescing options.branches options.additions options.elements layout checked with
  | Ok slots -> validated_slots layout checked slots
  | Error refusal -> refuse (Slots.describe refusal)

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
    Emit.program options.search options.order options.jumps options.merging options.fields
      options.field_sums layout shapes constants assigned
  with
  | Ok program -> program
  | Error refusal -> refuse (Emit.describe refusal)

let sections (functions : Emit.func list) =
  let codes = List.map (fun (func : Emit.func) -> func.code) functions in
  match Code_sections.write codes with
  | Ok sections -> sections
  | Error rule -> refuse (Code_sections.describe codes rule)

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

(* The constant section, placed from the SSA program's objects, the ones
   liveness and emission look constructors up in, and the singletons that
   only a message names. *)
let placed_constants shapes descriptors assigned =
  match
    Constant_section.place shapes
      (Schema_entries.with_singletons descriptors
         (Slots_check.program assigned).objects)
  with
  | Ok placed -> placed
  | Error refusal -> refuse (Constant_section.describe refusal)

type t = {
  assigned : Slots_check.t;
  emitted : Emit.program;
  sections : Code_sections.t;
  shapes : Shape_section.t;
  schemas : Schema_section.t;
  constants : string;
  messages : string;  (* what the listing says of the descriptors *)
  message_limit : int;
  classes : Container.process_class list;
  depths : Call_depth.depth list;  (* of the calls of each class *)
  warnings : string list;
  manifest : Manifest.t;
  services : string list;  (* the classes that have one, by its number *)
  gives_code : bool;  (* it is of the program with functions as code *)
  tests_at_calls : bool;  (* it has functions split at their first test *)
  instances : Mono.t option;  (* that program's, where it was made *)
  choices : Listing.choices;
}

(* [run ()], or the diagnostics of a stage that refused it.  An internal error
   is no answer: it stops the build. *)
let unless_refused run =
  match run () with
  | made -> Ok made
  | exception Stopped (Refused texts) -> Error texts

(* A core program that match compilation and the stages after it take: [core],
   made with names from [names] over the datatypes [layout] lays out, its
   closures held to [captures], those that the locality verdict on it read.
   [messages] are its own: a descriptor names the program's instances of the
   datatypes, which two programs do not share. *)
type source = {
  names : Core_name.supply;
  layout : Layout.t;
  captures : Ssa_check.captures;
  messages : App_messages.t;
  core : Core_check.t;
}

(* The source of the program [mono], which lowering made [accepted] of, with
   every call kept. *)
let source options names mono messages accepted =
  let layout = Mono.layout mono in
  {
    names;
    layout;
    captures = Ssa_check.captures accepted;
    messages;
    core =
      Inlining.reached (raised options names layout (Locality_check.program accepted));
  }

(* The program with functions as code within [figures], made from the program
   as written [mono]: its instances, and its names with the authority to lower it. *)
let with_functions_as_code figures expansion mono =
  let names, authority = Core_name.program_names () in
  let coded =
    settled
      (Mono.with_code names figures
         ~expanded:(Combinator_expansion.expands expansion)
         mono)
  in
  (names, authority, coded)

(* What the first build compiles, and what Inlining did to make it.  [build] is
   its options without the choices that change nothing in this program, so that
   the build with those choices given up is not made a second time. *)
type first = { build : options; from : source; report : Inlining.report }

(* The first build, of the program with functions as code [coded] where a call
   of it gives any, and of [written] otherwise, with the copies of
   [options.calls]. *)
let first_build options expansion ~services ~sendable ~written coded =
  let kept, closures =
    match coded with
    | Some (Error texts) -> refuse_each texts
    | Some (Ok (names, authority, mono)) when Mono.gives_code mono ->
        let messages = sendable mono in
        ( source options names mono messages (lowered authority expansion ~services messages mono),
          options.closures )
    | Some (Ok _) | None -> (Lazy.force written, Keep_closures)
  in
  let core, report = Inlining.program options.calls kept.names kept.layout kept.core in
  let calls = if report.copies > 0 || report.in_guards > 0 then options.calls else Keep_calls in
  let core, first_tests =
    match Inlining.with_first_tests options.first_tests kept.names kept.layout core with
    | Some core -> (core, options.first_tests)
    | None -> (core, Test_in_callee)
  in
  { build = { options with closures; calls; first_tests }; from = { kept with core }; report }

(* Whether [build] compiles the program as written with every call kept. *)
let as_written build =
  build.closures = Mono.Keep_closures
  && build.calls = Inlining.Keep_calls
  && build.first_tests = Inlining.Test_in_callee

(* The plainest build of the program that [build] is of: every choice that
   holds a value in slots for longer is off, and so is each that can take
   more slots or code in some programs.  Every option is named, so that a new one
   states here whether it is such a choice; one kept as [build] has it is not.
   [closures], [calls], [first_tests], [arity] and [value_calls] say which
   program is built, which is settled before a build starts. *)
let plainest build =
  {
    search = build.search;
    order = build.order;
    jumps = Jump_as_written;
    merging = build.merging;
    fields = build.fields;
    arity = build.arity;
    value_calls = build.value_calls;
    refs = Keep_refs;
    switches = build.switches;
    lengths = Read_each_time;
    ranges = build.ranges;
    addresses = build.addresses;
    objects = By_type_alone;
    repeats = Compute_again;
    constructions = build.constructions;
    sinking = Keep_places;
    flat_refs = Keep_objects;
    forwarding = Read_after_joins;
    loop_tests = Keep_tests;
    loop_constants = Load_at_uses;
    coalescing = build.coalescing;
    bit_tests = Each_rule;
    closures = build.closures;
    branches = Compare_then_branch;
    additions = Load_constant;
    elements = build.elements;
    field_sums = build.field_sums;
    calls = build.calls;
    first_tests = build.first_tests;
  }

(* What a refused program is built without, each step one choice, or those that
   go together, at its setting in [plainest].  A new choice goes to the
   front of this list: see [in_order].  These are given up before the program
   with functions as code and copies is. *)
let given_up_first =
  [
    (* What a ref was loaded or stored with is held to its last read, over
       joins and loops. *)
    (fun build -> { build with forwarding = (plainest build).forwarding });
    (* What an array or a ref holds is held over the writes of others of its
       type. *)
    (fun build -> { build with objects = (plainest build).objects });
    (* A length read before a loop is held over it, for each array the loop asks. *)
    (fun build -> { build with lengths = (plainest build).lengths });
    (* What a ref holds takes a slot for each word while it is read later, or
       while its holder is built, where the object takes one. *)
    (fun build ->
      { build with refs = (plainest build).refs; flat_refs = (plainest build).flat_refs });
    (* Work done later holds what it reads for longer, two operands where one
       result was, and a jump passed goes further than the jump.  The loads of
       matches still move. *)
    (fun build ->
      { build with
        sinking =
          (match build.sinking with
          | Sinking.Sink | Sink_loads -> Sinking.Sink_loads
          | Keep_places -> Keep_places);
        jumps = (plainest build).jumps });
    (* A constant or a bound that a loop holds takes a slot over the loop, and a
       value used again one from its first use to its last. *)
    (fun build ->
      { build with
        loop_constants = (plainest build).loop_constants;
        loop_tests = (plainest build).loop_tests;
        repeats = (plainest build).repeats });
  ]

(* What is given up only of the program as written with every call kept: the
   first of these gains as many steps as copies do, and shortens the code.  A
   new choice put here could refuse programs that compiled before it. *)
let given_up_last =
  [
    (* A test made at its branch keeps two operands where one result was, and
       the place of an added constant can leave a later value less room. *)
    (fun build ->
      { build with
        branches = (plainest build).branches;
        additions = (plainest build).additions });
    (* Bit tests that trees share can take more code and slots than each
       rule's own. *)
    (fun build -> { build with bit_tests = (plainest build).bit_tests });
    (* A moved load is a copy on each path that needs it. *)
    (fun build -> { build with sinking = (plainest build).sinking });
  ]

let choices_given_up = given_up_first @ given_up_last

(* [build], then without each of [choices] alone, then the same of the build
   without the first of them.  What follows [build] and the builds without one is
   every build that a compiler without the first choice would try, so a choice
   put to the front refuses no program that compiled before it.  A choice that
   takes slots in one program saves them in another, so no single line of builds
   that only gives up more would do. *)
let rec in_order choices build =
  match choices with
  | [] -> [ build ]
  | first :: others ->
      (build :: List.map (fun give_up -> give_up build) others) @ in_order others (first build)

(* [items] without each that an earlier one equals. *)
let distinct items =
  List.rev
    (List.fold_left
       (fun earlier item -> if List.mem item earlier then earlier else item :: earlier)
       [] items)

(* The builds of the program as written with every call kept, tried in order
   after those with its functions as code and copies, which fill a caller's
   frame.  Only the stages after a choice count what a frame holds, a branch
   spans and an app's stack has room for. *)
let builds_as_written options =
  distinct
    (in_order choices_given_up
       { options with closures = Keep_closures; calls = Keep_calls; first_tests = Test_in_callee })

(* [first_accepted run ~refused builds]: [run ~refused build from] of the first
   of [builds] that no stage refuses, where [refused] holds each build refused
   before it with its diagnostics, the last first.  Where every build is
   refused, the refusal is that of the first of the program as written with its
   calls kept: the one the program has with both choices off. *)
let rec first_accepted run ~refused = function
  | (build, from) :: rest -> (
      match unless_refused (fun () -> run ~refused build from) with
      | Ok built -> built
      | Error texts -> first_accepted run ~refused:((build, texts) :: refused) rest)
  | [] -> (
      match List.find_opt (fun (build, _) -> as_written build) (List.rev refused) with
      | Some (_, texts) -> refuse_each texts
      | None -> Internal_error.unlocated "Driver: no build is of the program as written")

(* What the listing says of the choices that the program as written has no
   part in: what was made for the first build, and, where [built] is of the
   program as written, why the builds with it were [refused]. *)
let choices_of options instances first ~built ~in_guards ~refused : Listing.choices =
  {
    report =
      (match (options.calls, first) with
      | Copy_calls _, Ok { report; _ } -> Some report
      | Keep_calls, _ | _, Error _ -> None);
    in_guards;
    instances = Option.map Mono.describe instances;
    refused =
      (if as_written built then
         distinct
           (List.concat_map
              (fun (build, texts) -> if as_written build then [] else texts)
              refused)
       else []);
  }

(* A process class as it goes into the image, how deep its calls go, and what the
   build says of its stated stack. *)
type sized = {
  built : Container.process_class;
  depth : Call_depth.depth;
  cautions : string list;
}

(* A program as every build of it starts: checked, instantiated and lowered,
   which no option changes.  A build takes further names from [names], which
   only grows, so the builds of one program do not meet. *)
type prepared = {
  names : Core_name.supply;
  mono : Mono.t;
  sendable : Mono.t -> App_messages.t;
  messages : App_messages.t;
  services : string list;
  message_limit : int;
  classes : App_messages.t -> Emit.program -> Call_depth.t -> int list -> sized list;
  manifest : Manifest.t;
  expansion : Combinator_expansion.t;
  accepted : Locality_check.accepted;
}

(* The program [text], as [typed] types it, prepared to be built from
   [entries], those of the process classes [class_names], its messages under
   [message_limit], its services those of the classes [services] in the order
   of their numbers.  [manifest] is what they were read from.  [classes] gives,
   of the messages of the program, the process classes of an emitted program
   from the function ID of each entry and the depth of its calls, or refuses
   either as a stage does.  The program as written is lowered and put to every
   check here, whatever the options, so no choice changes a verdict on the
   source. *)
let prepare_from ~typed ~class_names ~services ~entries ~message_limit ~on_limit ~classes ~manifest
    ~path text =
  let names, authority = Core_name.program_names () in
  let elaborated = checked (typed (parsed ~path text)) in
  let mono = settled (Mono.program names (written elaborated) entries) in
  let classes = classes mono in
  let sendable = sendable ~message_limit ~on_limit ~class_names in
  let messages = sendable mono in
  (* What the manifest states of the mailboxes is judged here, on the program as
     written; each build then takes its classes from its own messages. *)
  let (_ : Emit.program -> Call_depth.t -> int list -> sized list) = classes messages in
  let expansion = Combinator_expansion.of_checked elaborated in
  let accepted = lowered authority expansion ~services messages mono in
  { names; mono; sendable; messages; services; message_limit; classes; manifest; expansion;
    accepted }

(* The build of a prepared program with [options]. *)
let built options
    { names; mono; sendable; messages; services; message_limit; classes; manifest; expansion;
      accepted } =
  let written = lazy (source options names mono messages accepted) in
  let coded =
    match options.closures with
    | Keep_closures -> None
    | Give_code figures ->
        Some (unless_refused (fun () -> with_functions_as_code figures expansion mono))
  in
  let instances =
    match coded with
    | Some (Ok (_, _, mono)) -> Some mono
    | Some (Error _) | None -> None
  in
  let first = unless_refused (fun () -> first_build options expansion ~services ~sendable ~written coded) in
  let run ~refused build from =
    let { names; layout; captures; messages; core } = Lazy.force from in
    let descriptors = App_messages.descriptors messages in
    let decided, in_guards =
      Inlining.program build.calls names layout (decided build.bit_tests names core)
    in
    (* A closure's shape goes with its code, which the passes drop where
       nothing reaches it. *)
    let built, layout = ssa build layout names captures decided in
    let shapes = shapes_of layout descriptors decided in
    let assigned = assigned build names layout built in
    let constants = placed_constants shapes descriptors assigned in
    let emitted = emitted build layout shapes constants assigned in
    let entries = List.map emitted.function_id (Core_check.program core).entries in
    let depths = Call_depth.of_program emitted (Slots_check.program assigned).functions shapes in
    let classes = classes messages emitted depths entries in
    {
      assigned;
      emitted;
      sections = sections emitted.functions;
      shapes = shape_section emitted shapes;
      schemas =
        Schema_section.write (Schema_entries.entries shapes constants descriptors);
      messages = Message_listing.text ~message_limit shapes descriptors;
      constants = Emit.constant_bytes layout constants;
      message_limit;
      classes = List.map (fun { built; _ } -> built) classes;
      depths = List.map (fun { depth; _ } -> depth) classes;
      warnings = List.concat_map (fun { cautions; _ } -> cautions) classes;
      manifest;
      services;
      gives_code = build.closures <> Keep_closures;
      tests_at_calls = build.first_tests <> Test_in_callee;
      instances;
      choices = choices_of options instances first ~built:build ~in_guards ~refused;
    }
  in
  let of_program from builds = List.map (fun build -> (build, from)) builds in
  let as_written_from from = of_program from (builds_as_written options) in
  match first with
  | Ok { build; from; _ } when as_written build ->
      first_accepted run ~refused:[] (as_written_from (lazy from))
  | Ok { build; from; _ } ->
      first_accepted run ~refused:[]
        (of_program (lazy from) (distinct (in_order given_up_first build)) @ as_written_from written)
  | Error texts -> first_accepted run ~refused:[ (options, texts) ] (as_written_from written)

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

(* What a refusal of a message's type adds where the file leaves out the limit
   and another could admit the type. *)
let limit_unstated (app : Toml_table.t) (refusal : Sendable.refusal) =
  let key = "max_message_bytes" in
  let so limit advice =
    Printf.sprintf "; %s, so the limit is %d: %s" (Toml_table.without app key) limit advice
  in
  let stating figure = Toml_table.adding app (Printf.sprintf "%s = %s" key figure) in
  match refusal with
  | _ when Toml_table.states app key -> ""
  | Beyond_limit { smallest; limit } when smallest <= Image.greatest_message_limit ->
      so limit (stating (string_of_int smallest))
  | Too_many_words { limit; _ } ->
      so limit (stating (Printf.sprintf "FIGURE, below %d, where a smaller one admits it" limit))
  | Beyond_limit _ | Holds _ | Too_many_slots _ | Too_many_objects _ -> ""

(* The mailbox of the class at the position [entry]: the descriptor of its
   messages, and the ring and registrations that its table states or the
   defaults.  A ring holds the largest message that a send under
   [message_limit] lets through and a marker for each registration: a default
   that does not is raised, a stated one refused.  A mailbox that no operation
   of the program uses takes no memory: no process sends to it.  A class has
   registrations by default where the program registers a message of its type, and
   one more for each of its [devices] whose watch the program sets with one, since
   a device has one watch however often it is set.  With it, the count of those. *)
let mailbox_of messages ~message_limit entry (stated : Manifest.process_class)
    (devices : Process_entry.device list) : Container.mailbox option * int =
  let refuse_key key format = Toml_table.refuse_key stated.table key format in
  match (App_messages.mailbox messages ~entry, stated.mailbox_bytes, stated.registrations) with
  | No_mailbox, None, Some registrations when registrations > 0 ->
      refuse_key "registrations"
        ": the entry of the class takes no mailbox, which a registration delivers to"
  | No_mailbox, Some _, _ ->
      refuse_key "mailbox_bytes" ": the entry of the class takes no mailbox"
  | (No_mailbox | Never_used), _, _ -> (None, 0)
  | Used { message = { number; figures }; registers; watched }, stated_bytes, stated_registrations
    ->
      let watches =
        List.length
          (List.filter (fun ({ kind; _ } : Process_entry.device) -> List.mem kind watched) devices)
      in
      let registrations =
        Option.value stated_registrations
          ~default:((if registers then Budget.default_registrations else 0) + watches)
      in
      let largest = min figures.largest message_limit in
      let least =
        Image.record_framing_bytes + (Image.word_bytes * ((largest + Image.word_bytes - 1) / Image.word_bytes))
        + (Image.marker_bytes * registrations)
      in
      let of_bytes bytes : Container.mailbox option * int =
        (Some { descriptor = number; bytes; registrations }, watches)
      in
      (match stated_bytes with
      | None -> of_bytes (max least Budget.default_mailbox_bytes)
      | Some bytes when bytes >= least -> of_bytes bytes
      | Some bytes when registrations = 0 ->
          refuse_key "mailbox_bytes" " is %d, and the mailbox needs %d, for its largest message"
            bytes least
      | Some bytes ->
          refuse_key "mailbox_bytes"
            " is %d, and the mailbox needs %d, for its largest message and the markers of %d \
             registrations%s"
            bytes least registrations
            (if Option.is_some stated_registrations then ""
             else
               Printf.sprintf
                 ", as many as a class has that states none: write mailbox_bytes = %d, or add \
                  registrations = COUNT, the most timers, reply targets and watches of devices \
                  that a process of it holds at once"
                 least))

let bytes_of (depth : Call_depth.depth) = Image.word_bytes * depth.words

(* The stack of a class: what its table states; or what the calls occupy, where
   that has a bound; or the default, or the part that is known where it is more. *)
let stack_of (stated : Manifest.process_class) (depth : Call_depth.depth) =
  match (stated.stack_bytes, depth.unbounded) with
  | Some bytes, _ -> bytes
  | None, None -> bytes_of depth
  | None, Some _ -> max Budget.default_stack_bytes (bytes_of depth)

(* What a slot of a class takes beside its heap. *)
let beside_heap (stated : Manifest.process_class) mailbox depth =
  let ring = Option.fold ~none:0 ~some:(fun (m : Container.mailbox) -> m.bytes) mailbox in
  stack_of stated depth + stated.scratch_bytes + ring

(* What to say of a stated stack that the deepest calls do not fit.  It is no
   refusal: the program may never make those calls. *)
let short_stack (stated : Manifest.process_class) (depth : Call_depth.depth) =
  let key = "stack_bytes" and needed = bytes_of depth in
  match (stated.stack_bytes, depth.unbounded) with
  | Some bytes, None when bytes < needed -> (
      match
        Toml_table.judged (fun () ->
            Toml_table.refuse_key stated.table key
              " is %d, and the calls %s need %d: a process that gets that deep stops with \
               StackLimit; write %s = %d, or remove the line and the build writes it"
              bytes (Project_listing.chain depth) needed key needed)
      with
      | Ok no_warning -> no_warning
      | Error text -> Some text)
  | Some _, _ | None, _ -> None

(* What to say of stated registrations that are fewer than the [watches] that a
   process of the class can set.  It is no refusal: the build knows the kinds that
   the program watches and not the devices, so the class may set fewer. *)
let few_registrations (stated : Manifest.process_class) ~watches =
  let key = "registrations" in
  match stated.registrations with
  | Some registrations when registrations < watches -> (
      match
        Toml_table.judged (fun () ->
            Toml_table.refuse_key stated.table key
              " is %d, and the class is handed %d of a kind of device that the program watches, \
               each watch taking one: a process that watches them all stops with Quota; write %s = \
               %d, and one more for each timer and reply target, or remove the line and the build \
               writes it"
              registrations watches key watches)
      with
      | Ok no_warning -> no_warning
      | Error text -> Some text)
  | Some _ | None -> None

(* The app of the source [text] and of [manifest], prepared to be built. *)
let prepare ~kinds ~(manifest : Manifest.t) ~path text =
  let need_of requests ({ field; kind } : Process_entry.device) : Container.need =
    { kind = (Device_kind.named kinds kind).identification; name = field;
      request = Some (List.assoc field requests) }
  in
  let class_of (emitted : Emit.program) (stated : Manifest.process_class) (mailbox, watches) needs entry depth
      ~shared_heap =
    let frame = Image.word_bytes * ((List.nth emitted.functions entry).code.last_slot + 1) in
    (match stated.stack_bytes with
    | Some bytes when bytes < frame ->
        refuse
          (Printf.sprintf
             "process class %s: stack_bytes is %d, and the frame of its entry function alone needs %d"
             stated.name bytes frame)
    | Some _ | None -> ());
    let built : Container.process_class =
      {
        entry;
        start = stated.start;
        slots = stated.slots;
        memory = stated.memory;
        mailbox;
        restart = stated.restart;
        stack_bytes = stack_of stated depth;
        heap_space_bytes = Option.value stated.heap_space_bytes ~default:shared_heap;
        scratch_bytes = stated.scratch_bytes;
        needs;
      }
    in
    { built;
      depth;
      cautions = List.filter_map Fun.id [ short_stack stated depth; few_registrations stated ~watches ]
    }
  in
  let entries = List.map (fun (stated : Manifest.process_class) -> stated.entry) manifest.classes in
  let message_limit = manifest.max_message_bytes in
  let classes mono messages =
    let taken = Mono.needs mono in
    let mailboxes =
      placed (fun () ->
          List.mapi
            (fun entry (stated, devices) -> mailbox_of messages ~message_limit entry stated devices)
            (List.combine manifest.classes taken))
    in
    let requests =
      match
        Device_table.requests manifest.devices ~kinds
          (List.map2
             (fun (stated : Manifest.process_class) devices ->
               (stated.name, stated.table, devices))
             manifest.classes taken)
      with
      | Ok requests -> requests
      | Error reason -> refuse reason
    in
    let given = List.combine mailboxes (List.map (List.map (need_of requests)) taken) in
    fun emitted depths ids ->
      let classes =
        List.map2
          (fun (stated, (mailbox, needs)) id -> (stated, mailbox, needs, id, Call_depth.from depths id))
          (List.combine manifest.classes given) ids
      in
      let shared_heap =
        Shared_heap.bytes
          (List.map
             (fun (stated, (mailbox, _), _, _, depth) -> (stated, beside_heap stated mailbox depth))
             classes)
      in
      List.map
        (fun (stated, mailbox, needs, id, depth) ->
          class_of emitted stated mailbox needs id depth ~shared_heap)
        classes
  in
  let services =
    List.map (fun (service : Infer.service) -> service.class_name)
      (List.filter_map service_of manifest.classes)
  in
  prepare_from ~typed:(typed_app ~kinds manifest.classes)
    ~class_names:(List.map (fun (stated : Manifest.process_class) -> stated.name) manifest.classes)
    ~services ~entries ~message_limit ~on_limit:(limit_unstated manifest.app) ~classes
    ~manifest ~path text

let app options ~kinds ~manifest ~path text =
  caught (fun () -> built options (prepare ~kinds ~manifest ~path text))

let prepared ~path text =
  caught (fun () -> prepare ~kinds:(Kinds.release ()) ~manifest:Manifest.none ~path text)

let build options prepared = caught (fun () -> built options prepared)
let program options ~path text = Result.bind (prepared ~path text) (build options)

let depths t = t.depths
let warnings t = t.warnings
let gives_code t = t.gives_code

let device_kinds ~kinds ({ classes; _ } : t) =
  let needs = List.concat_map (fun ({ needs; _ } : Container.process_class) -> needs) classes in
  let needed ({ identification; _ } : Device_kind.t) =
    List.exists (fun ({ kind; _ } : Container.need) -> String.equal kind identification) needs
  in
  Kinds_c.by_name kinds |> List.filter needed

let tests_at_calls t = t.tests_at_calls
let instances t = t.instances
let sections t = t.sections
let shapes t = t.shapes
let constants t = t.constants
let duplicate_bytes t = t.emitted.duplicate_bytes

(* What [facts] gives of each function by the PC of its instruction, by the
   PC in the code section. *)
let by_section_pc t facts =
  let functions = t.emitted.functions in
  let entries =
    Code_sections.entries (List.map (fun (func : Emit.func) -> func.code) functions)
  in
  List.concat
    (List.map2
       (fun entry func -> List.map (fun (pc, fact) -> (entry + pc, fact)) (facts func))
       entries functions)

let closure_sites t = by_section_pc t (fun func -> func.closure_sites)

let stop t ~pc ~continuations =
  let origins = by_section_pc t (fun func -> func.origins) in
  (* Each call that returns, by the PC after it. *)
  let calls =
    List.filter_map
      (fun (at, place) ->
        match Instruction.decode t.sections.code_section ~pc:at with
        | Ok instruction
          when List.mem instruction.opcode Isa_types.[ Opcode_call; Opcode_callc ] ->
            Some (at + Instruction.length instruction, place)
        | Ok _ | Error _ -> None)
      origins
  in
  let found places at =
    match List.assoc_opt at places with
    | Some place -> Place.chain place
    | None -> invalid_arg "Driver.stop: no instruction, or no call, there"
  in
  found origins pc @ List.concat_map (found calls) continuations

(* A file of the program is named without its directories, one of the Basis by
   the path that the compiler gives it. *)
let rec debug_place place : Debug_section.place =
  let { Place.span; written_in; reached_by; entered_at = _ } = place in
  let path = Source_text.escaped_path span.file in
  let source, file =
    if List.mem_assoc path Basis_text.files then (Image_types.Library, path)
    else (Image_types.Program, Filename.basename path)
  in
  { file; source; func = Core_name.func_name written_in; line = span.start.line;
    column = span.start.column; entered_at = Option.map debug_place reached_by }

let debug_section t =
  match by_section_pc t (fun func -> func.origins) with
  | [] -> None
  | origins -> Some (Debug_section.write (List.map (fun (pc, place) -> (pc, debug_place place)) origins))

let image ?(debug = false) t = caught (fun () ->
    let debug = if debug then debug_section t else None in
    Container.write ?debug t.sections t.shapes ~schemas:t.schemas ~constants:t.constants
    ~message_limit:t.message_limit ~classes:t.classes)

let places ~kinds t =
  let name_of (need : Container.need) =
    let is_its ({ identification; _ } : Device_kind.t) = String.equal need.kind identification in
    (List.find is_its (device_kinds ~kinds t)).name
  in
  Project_places.text t.manifest ~name_of t.classes

let listing (t : t) =
  caught (fun () ->
      Project_listing.text t.manifest (List.combine t.classes t.depths)
      ^ Listing.text t.choices t.assigned t.emitted t.sections ~messages:t.messages ~services:t.services)
