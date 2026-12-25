(** Driver: one program from its source text to the function table and
    the code section of its image, and the image around them, the stages in
    their one order, each refusal as its diagnostic.  The caller reads the
    source and writes the image; the driver does no I/O. *)

(** Why no sections: the program is refused, with the diagnostics of the
    stage that refused it, at least one, in source order (the match check
    gives one for each match the program gets wrong, up to
    Match_check.max_refusals and a last one if it stops there; every
    other stage one); or a check of the compiler's own output failed, a
    defect of the compiler rather than of the program.  Each text is one
    line without a newline, naming a place only through [Span.describe]. *)
type refusal = Refused of string list | Internal of string

(** The longest source path [program] takes, in bytes.  The path is the
    user's text, which every diagnostic copies escaped (Span.describe), so
    a bound on it bounds each diagnostic, and with the bound on their
    count, all of them. *)
val max_path_bytes : int

(** A compiled program: its sections, and what its listing is made of. *)
type t

(** The compiler's optional optimizations, each with its off switch,
    which the differential test also runs: [search] is how a switch that
    compares decides ([Search_tree], or its off switch [Compare_chain]),
    [order] how a function's blocks are laid out ([Tests_last], or its off
    switches [Chained] and [Ssa_order]), [jumps] whether a branch to a
    jump goes where that goes ([Jump_past_jumps], or its off switch
    [Jump_as_written]),
    [merging] whether functions with equal keys are one function
    ([Merge_equal], or its off switch [Emit_every]), [fields] how neighboring
    fields of one object are moved ([Fields_together], or its off switch
    [Fields_apart]), [field_sums] how a constant is added to a field
    ([Add_in_place], or its off switch [Add_apart]), and [arity] whether
    a full application of a function that only builds a closure calls a
    clone of the closure's code
    ([Raise], see Arity_raising, or its off switch [Keep_arity]), and
    [value_calls] whether every call through a closure of known code is
    made a direct call after the core program is validated ([All], see
    Known_closures, or its off switch [Known_names], which leaves the calls
    the source makes through a function value calls through it), and
    [refs] whether a ref that never leaves its function is a value and no
    object ([Hold_values], see Local_refs, or its off switch [Keep_refs]),
    [switches] whether a switch on an integer, [bool] or character
    constant a jump already knows, or on a negated comparison, is
    folded ([Fold], see Switch_folding, or
    its off switch [Keep_switches]),
    [ranges] whether the work that the ranges of integers make needless is
    left out (Known_ranges),
    [objects] whether two refs or arrays that can never be one object are told
    apart by where they were made, or by their types alone,
    [repeats] whether a value the program has already is used again
    (Value_numbering),
    [loop_tests] whether a loop that goes on while a value is above a
    constant holds it, so that its test can be written last ([Hold_bounds],
    or its off switch [Keep_tests]),
    [loop_constants] whether a constant that every pass of a loop would load
    is loaded before it and held ([Load_before_loops], see Loop_constants, or
    its off switch [Load_at_uses]),
    [constructions] whether an object built of constants alone is one of the
    image ([Hold_in_image], see Constant_objects, or its off switch
    [Build_each]),
    [sinking] whether a load of a match and other work that cannot fault is
    done where a path first needs it ([Sink], see Sinking, or its off switch
    [Keep_places]; [Sink_loads] moves the loads alone),
    [forwarding] whether what a ref holds is followed over joins and loops, so
    it is not loaded again,
    [flat_refs] whether a ref that lives only in the object that holds it is
    a field of that object ([Store_flat], see Flat_refs, or its off switch
    [Keep_objects]),
    [coalescing] whether slot assignment puts a value where its one move
    would take it ([Coalesce], see Slots, or its off switch
    [Keep_moves]), and
    [bit_tests] whether the rules of a match share the loads and content
    checks of bit patterns ([Shared], see Match_compile, or its off switch
    [Each_rule]),
    [closures] whether the program compiled is the one with functions as
    code ([Give_code], see Mono, or its off switch [Keep_closures]): the
    program as written is made and put to every check first
    either way, so no verdict on the source depends on the choice; two
    families of instructions:
    [branches] whether a comparison and the branch on it, and a switch's
    test of a key, are one instruction where one computes them
    ([Compare_and_branch], see Branch_fusion and Select.key_test, or its
    off switch [Compare_then_branch]), and
    [additions] whether a checked
    addition or subtraction of a small constant is one instruction
    ([Add_constant], see Select.added_constant, or its off switch
    [Load_constant]);
    [elements] whether an element access reads its array and its index
    from their own slots ([Access_in_place]) or, its off switch, from
    copies ([Copy_operands]);
    [calls] whether calls of small functions get their own copies
    ([Copy_calls], see Inlining, or its off switch [Keep_calls]); and
    [first_tests] whether a call makes the test that can end its callee at
    once ([Test_at_call], see Inlining, or its off switch
    [Test_in_callee]). *)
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

(** The compiler's choice of each option: [Search_tree], [Tests_last],
    [Jump_past_jumps], [Merge_equal], [Fields_together], [Raise], [All],
    [Hold_values], [Fold], [Use_ranges], [Constants_in_steps], [Reuse_values], [Hold_in_image],
    [Sink], [Store_flat], [Hold_bounds], [Load_before_loops], [Coalesce], [Shared],
    [Give_code] at [Mono.chosen_figures], [Compare_and_branch],
    [Add_constant], and [Copy_calls] and [Test_at_call] at [Inlining.chosen_figures]. *)
val chosen : options

(** What a program that a limit refuses is built without, a choice or a few that
    go together at a time: each function gives its own up, whatever options it is
    given, and turns none on.  A new choice goes to the front. *)
val choices_given_up : (options -> options) list

(** The options with every choice given up that holds a value in slots for
    longer, or can take more slots or code in some programs: what all of
    {!choices_given_up} make of them. *)
val plainest : options -> options

(** [program options ~path text] is the program [text] spells, built with no
    project file: [app] of {!Manifest.none} and the release's kinds, compiled
    after the Basis with [main] as its one entry, or its refusal.
    A program that match compilation or a later stage refuses is built
    again: without each of {!choices_given_up} alone, then the same of the
    build without the first of them, and so on to {!plainest}.  The program
    with the copies of [Copy_calls] and [Test_at_call] and the code of
    [Give_code] is built so as far as [repeats]; then the program as written
    with every call kept, without all of them.  It is
    refused only where each of these builds is, with the
    diagnostic of the first of the program as written with every call kept.
    The checks of a core program can refuse the one with functions as code
    too, and that build is given up alike.  So the first of these choices refuses no
    program that compiles where it is off from the start, nor do the
    first few together, as far as [repeats].
    [path] names the file in every diagnostic.  [text] and [path] are
    untrusted: any strings get an answer.  The same arguments give the
    same bytes. *)
val program : options -> path:string -> string -> (t, refusal) result

(** A program that [program] would compile, with everything done that no
    option changes: checked, instantiated and lowered. *)
type prepared

(** [prepared ~path text] is the program [text] spells, prepared to be built,
    or its refusal, which every build of it would give. *)
val prepared : path:string -> string -> (prepared, refusal) result

(** [build options prepared] is [program options] of the program [prepared]
    was made of: the same image, to the byte, or the same refusal, whatever
    was built of it before.  Only the numbers that a listing gives names
    count on through the builds made before. *)
val build : options -> prepared -> (t, refusal) result

(** [app options ~manifest ~path text] is [program] with the entries of the
    manifest's classes as its entries, a function that several classes name
    compiled once, and, in its image, those process classes in the
    manifest's order; refused too when the stack of a class cannot hold its
    entry's frame, a refusal of a build, so the program is built again as
    [program] says.  The need of each device is with its request, which the
    manifest's table of devices states and [Device_table] judges. *)
val app :
  options ->
  kinds:Device_kind.structure list ->
  manifest:Manifest.t ->
  path:string ->
  string ->
  (t, refusal) result

(** The kinds of the devices that the processes of [t] are handed, among
    [kinds], in the order of their names. *)
val device_kinds : kinds:Device_kind.structure list -> t -> Device_kind.t list

(** [sections t] is the function table and the code section of [t]. *)
val sections : t -> Code_sections.t

(** How deep the calls of a process of each class go, in the order of the classes. *)
val depths : t -> Call_depth.depth list

(** What the build says of a program that it does not refuse, a line each: a class
    whose stated stack the deepest calls of its processes do not fit. *)
val warnings : t -> string list

(** Whether [t] was compiled from the program with functions as code: false
    where [closures] was [Keep_closures], where no call gives code, and where
    that program was refused. *)
val gives_code : t -> bool

(** Whether [t] has functions split at their first test: false where
    [first_tests] was [Test_in_callee], where the pass takes no function, and
    where the program with them was refused. *)
val tests_at_calls : t -> bool

(** The instances of the program with functions as code, where the build made
    it, whether [t] was compiled from it or not. *)
val instances : t -> Mono.t option

(** [shapes t] is the shape section of [t]: the shapes of the objects its
    code creates and reads, empty when it names none. *)
val shapes : t -> Shape_section.t

(** [constants t] is the constant section of [t]: its constant objects,
    empty when it has none. *)
val constants : t -> string

(** [duplicate_bytes t] is the duplicate function bytes of [t]
    (Emit.program): zero when its functions were merged. *)
val duplicate_bytes : t -> int

(** [closure_sites t] is each closure site of [t]'s code (Emit.closure_site)
    by the PC of its instruction in the code section of [sections t], in
    order: the closure part of the placement report, which the counting
    tests join with the instructions a run starts at each PC. *)
val closure_sites : t -> (int * Emit.closure_site) list

(** [stop t ~pc ~continuations] is what a stop shows, innermost first: the
    place of the instruction at [pc], where the process stopped, and then
    for each frame below, whose continuation is the PC given in
    [continuations], the place of its call, the instruction that ends
    there; each followed by the calls the copy that holds it was entered by
    (Place.chain).  PCs are of the code section of [sections t].  One that
    names no instruction, or no call, is an [Invalid_argument]. *)
val stop : t -> pc:int -> continuations:int list -> Place.t list

(** [image ?debug t] is the image of [t]: its sections in their container
    (Container.write), the bytes [smlmc build] writes, with the place of every
    instruction (Debug_section) if [debug], which is false left out. *)
val image : ?debug:bool -> t -> (string, refusal) result

(** [listing t] is the listing of [t] (Listing), its text made only when
    asked for; or [Internal] when a
    check of the listing finds the compiler's output inconsistent.  The
    same [t] gives the same text, and making it changes no byte of
    [sections t]. *)
val listing : t -> (string, refusal) result

(** [places ~kinds t] is where the project file of [t] states what its image
    holds of it (Project_places); [kinds] are those [t] was built with. *)
val places : kinds:Device_kind.structure list -> t -> string
