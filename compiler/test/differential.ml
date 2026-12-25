(* The differential test of the compiler (the evaluator is the
   oracle for the compiler): each program of the generator (Program_gen), floats
   drawn too, and each of the written float programs below runs on the reference
   evaluator, which applies [main ()], and is compiled by [Driver.build] and
   run by the differential test runner of the runtime's host tests
   (runtime/test/differential_runner.c), which runs it under every strategy and
   schedule of the VM and checks the VM against itself.  The two answers must
   agree:

   - a value: the words the VM returned, decoded by [main]'s result type
     through [Layout], equal the evaluator's value.  The decoding
     is this file's own, from the words and the type alone, never through
     lowering's constants, and it refuses a word that is not canonical: a
     narrow integer not extended by its sign or by zeros, a [bool] or a tag out
     of range, a payload word that no constructor uses not zero; a float is its
     bit pattern, a [real] low word first, compared bit for bit;
   - a language fault: the same fault (Isa.fault, the evaluator's own
     type).  A resource fault of the VM (RegionLimit, HeapLimit,
     StackLimit, ObjectTooLarge) where the evaluator ended otherwise is the
     stop earlier the contract allows, but the runner's limits, and the
     limits the generator's region blocks state, are far above the
     generator's needs, so it counts as no verdict, under the share
     below;
   - a fault of the evaluator in a top-level value: the build refuses such
     a program, so [Driver.prepared] must refuse it;
   - the evaluator stopping at a region's object used after its block or
     stored where it outlives it: the locality check refuses such a
     program, so [Driver.prepared] must refuse it.

   Each program is compiled under each off switch too (a switch tested
   as a chain, its blocks in SSA order, each loop's test above the loop,
   every function emitted, the
   arity of every function kept, every switch kept unfolded, every move
   of slot assignment kept) and run
   that way too where its code differs; that run must agree with the evaluator as the first must,
   and may give no verdict, as when it stops earlier on a limit.

   The float programs (Float_programs) are judged otherwise: the
   instruction set's float vectors and bit-operation vectors, each computed
   by a top-level value and at run time, every result compared bit for bit
   with the pattern the vector writes down, on the evaluator and on the
   build and the VM alike; and each of their seeded faults must show as
   the one failure it causes.

   The evaluator runs every program after the Basis, as the compiler
   builds it: a generated program names it to build and read objects
   ([Array.array], [Vector.fromList], [!]), a written one to read a float's
   bits ([Real.fromBits]).  The generator's objects never reach [main]'s
   result, which stays words the runner's one line holds.

   Some programs give no verdict and are counted: the evaluator's
   [Too_deep], [Step_bound] or [Unsupported]; a written program the compiler
   refuses (a construct not compiled yet), where a generated one the build
   refuses fails the run, as the generator writes only programs the front
   end and the locality check accept; a run past the runner's fuel cap;
   a result type whose words hold a reference, which the runner's one line
   cannot follow.  The run fails when they exceed [max_no_verdict_share].

   Anything else fails the run, the smallest failing program shown by
   QCheck's shrinking: an internal error of the compiler, code the runtime
   refuses, strategies of the VM that disagree, a value, fault or word that
   differs.  The programs come from fixed seeds, so a run is
   deterministic; the runner's seeded build, whose strategies disagree by
   construction, is run once to see the runner catch it.

   The run is divided into jobs that need nothing of each other: a group of
   written programs or of pinned counts, or a range of the generated programs.
   Each is run by a worker, this program with [--job], and the reports are
   printed in one order, whatever order the workers end in.  A job that fails
   is named and the others still run; a worker that crashes, passes its
   deadline or ends before its report does is a failure too.

     differential.exe [--workers N | --job NAME] RUNNER SEEDED_RUNNER
       NAN_SEEDED_RUNNER START_ONLY_RUNNER VECTORS MATH_VECTORS
       SHORTEST_VECTORS BIT_VECTORS TELEMETRY WORK_DIR [COUNT]

   Run by [make check-differential], which builds the runners. *)

let default_count = 2_000

(* The share of programs that may give no verdict before the run fails:
   most of the rest are programs that use a construct lowering refuses
   today, which the share bounds from above. *)
let max_no_verdict_share = 0.1

let seed = 4_808

(* The runner's exit statuses (differential_runner.c). *)
let runner_ended = 0

let runner_disagree = 1

(* How a failure for [runner_disagree] begins. *)
let strategies_disagree = "the VM's strategies disagree"

let runner_refused = 2

let runner_no_verdict = 3

(* A value as both sides are compared: an integer, a float by its bit
   pattern (compared bit for bit, so a NaN's
   payload and a zero's sign count), a constructor of [bool] or of a
   generated datatype by its number in declaration order with its argument, or a
   tuple. *)
type observed =
  | Int of Exact.t
  | Flt of Float_pattern.t
  | Con of int * observed option
  | Tup of observed list

let rec observed_equal a b =
  match (a, b) with
  | Int a, Int b -> Exact.equal a b
  | Flt a, Flt b ->
      Float_pattern.format a = Float_pattern.format b
      && Int64.equal (Float_pattern.bits a) (Float_pattern.bits b)
  | Con (a, None), Con (b, None) -> a = b
  | Con (a, Some x), Con (b, Some y) -> a = b && observed_equal x y
  | Tup a, Tup b -> List.equal observed_equal a b
  | Int _, (Flt _ | Con _ | Tup _)
  | Flt _, (Int _ | Con _ | Tup _)
  | Con _, (Int _ | Flt _ | Tup _)
  | Con (_, None), Con (_, Some _)
  | Con (_, Some _), Con (_, None)
  | Tup _, (Int _ | Flt _ | Con _) ->
      false

let rec observed_text = function
  | Int n -> Exact.to_string n
  | Flt pattern -> Value_text.describe (Float pattern)
  | Con (index, None) -> Printf.sprintf "C%d" index
  | Con (index, Some arg) -> Printf.sprintf "C%d (%s)" index (observed_text arg)
  | Tup parts -> "(" ^ String.concat ", " (List.map observed_text parts) ^ ")"

(* The [index]th constructor of a generated datatype. *)
let constructor_at (datatype : Program_gen.datatype) index =
  match List.nth_opt datatype.constructors index with
  | Some constructor -> constructor
  | None -> failwith "a constructor its datatype does not declare"

(* A result type reaches no object (Program_gen), so nothing here reads
   one. *)
let object_result () = failwith "a result type that reaches an object"

(* The evaluator's value of type [ty], as observed. *)
let rec of_value (ty : Program_gen.ty) (value : Value.t) =
  let mismatch () = failwith "the evaluator's value does not match its type" in
  let constructed (value : Value.t) =
    match value with
    | Constructed { con; arg; _ } -> (con, arg)
    | Integer _ | Float _ | Char _ | String _ | Record _ | Ref _ | Array _
    | Vector _ | Function _ | Process _ | Region _ | Writer _
    | Bit_string _ ->
        mismatch ()
  in
  match ty with
  | Integer _ -> (
      match value with
      | Integer n -> Int n
      | Float _ | Char _ | String _ | Record _ | Constructed _ | Ref _
      | Array _ | Vector _ | Function _ | Process _ | Region _ | Writer _
    | Bit_string _ ->
          mismatch ())
  | Bool -> Con ((fst (constructed value)).index, None)
  | Tuple tys -> (
      match value with
      | Record fields when List.length tys = Iarray.length fields ->
          Tup (List.map2 of_value tys (Iarray.to_list fields))
      | Record _ -> mismatch ()
      | Integer _ | Float _ | Char _ | String _ | Constructed _ | Ref _
      | Array _ | Vector _ | Function _ | Process _ | Region _ | Writer _
    | Bit_string _ ->
          mismatch ())
  | Data datatype -> (
      let con, arg = constructed value in
      match ((constructor_at datatype con.index).argument, arg) with
      | None, None -> Con (con.index, None)
      | Some ty, Some arg -> Con (con.index, Some (of_value ty arg))
      | None, Some _ | Some _, None -> mismatch ())
  | Text | List _ | Ref _ | Array _ | Vector _ | Arrow _ -> object_result ()
  | Float format -> (
      match value with
      | Float pattern when Float_pattern.format pattern = format -> Flt pattern
      | Float _ | Integer _ | Char _ | String _ | Record _ | Constructed _
      | Ref _ | Array _ | Vector _ | Function _ | Process _ | Region _ | Writer _
    | Bit_string _ ->
          mismatch ())

(* Decoding *)

(* Why the words of a value cannot be compared: they are not canonical,
   which fails the run, or they hold a reference, which gives no
   verdict. *)
type undecoded = Non_canonical of string | Reference

exception Undecoded of undecoded

let non_canonical fmt = Printf.ksprintf (fun s -> raise (Undecoded (Non_canonical s))) fmt

(* The datatype instances of the types [ty] reaches, one for each
   generated datatype, and their layout. *)
type layouts = {
  layout : Layout.t;
  instances : (string * Core_type.datatype) list;
}

let rec datatypes_of (ty : Program_gen.ty) found =
  match ty with
  | Integer _ | Float _ | Bool -> found
  | Text | List _ | Ref _ | Array _ | Vector _ | Arrow _ -> object_result ()
  | Tuple tys -> List.fold_left (fun found ty -> datatypes_of ty found) found tys
  | Data datatype ->
      if List.mem_assoc datatype.datatype_name found then found
      else
        List.fold_left
          (fun found (constructor : Program_gen.constructor) ->
            match constructor.argument with
            | None -> found
            | Some ty -> datatypes_of ty found)
          ((datatype.datatype_name, datatype) :: found)
          datatype.constructors

let instance instances (datatype : Program_gen.datatype) =
  match List.assoc_opt datatype.datatype_name instances with
  | Some instance -> instance
  | None -> failwith "a datatype the result type does not reach"

let rec leaves instances (ty : Program_gen.ty) : Core_type.leaf list =
  match ty with
  | Integer integer -> [ Integer integer ]
  | Bool -> [ Bool ]
  | Tuple tys -> List.concat_map (leaves instances) tys
  | Data datatype -> [ Datatype (instance instances datatype) ]
  | Float format -> [ Float format ]
  | Text | List _ | Ref _ | Array _ | Vector _ | Arrow _ -> object_result ()

let layouts_of ty =
  let datatypes = datatypes_of ty [] in
  let supply = Core_type.supply () in
  let span = Span.of_lexing (Lexing.dummy_pos, Lexing.dummy_pos) in
  let instances =
    List.map
      (fun (name, (datatype : Program_gen.datatype)) ->
        let enumeration =
          List.for_all
            (fun (c : Program_gen.constructor) -> Option.is_none c.argument)
            datatype.constructors
        in
        (name, Core_type.datatype supply name span ~enumeration))
      datatypes
  in
  let declaration (_, (datatype : Program_gen.datatype)) : Core_ir.datatype_declaration =
    { declared = instance instances datatype;
      (* A generated declaration has no type parameter, so it would be
         exempt only by naming no datatype, which puts it on no cycle,
         through a ref or not: its layout is the same either way. *)
      exemption = Not_exempt;
      constructors =
        List.map
          (fun (constructor : Program_gen.constructor) : Core_ir.constructor_declaration ->
            { constructor_name = constructor.constructor_name;
              payload_types =
                (match constructor.argument with
                | None -> []
                | Some ty -> leaves instances ty) })
          datatype.constructors }
  in
  { layout = Result.get_ok (Layout.program (List.map declaration datatypes)); instances }

(* The low [bits] bits of [word] read as a signed number. *)
let signed_of bits word =
  let shift = Sys.int_size - bits in
  (word lsl shift) asr shift

(* The value of a word, from 0 to 2^32 - 1, of an integer type of [bits]
   bits up to 32: canonical only when it is the 32-bit extension of its
   low [bits] bits, by the sign for a signed type and by zeros for an
   unsigned one. *)
let extended ~bits ~signed word =
  let low = word land ((1 lsl bits) - 1) in
  let value = if signed then signed_of bits low else low in
  if word <> value land 0xFFFF_FFFF then
    non_canonical "%08x is not the extension of a %d-bit value" word bits;
  Int (Exact.of_int value)

(* [decode layouts ty words] is the value of type [ty] at the start of
   [words] and the words after it. *)
let rec decode layouts (ty : Program_gen.ty) words =
  let next = function
    | word :: rest -> (word, rest)
    | [] -> non_canonical "fewer words than the type has"
  in
  match ty with
  | Integer ((I8 | I16 | I32 | U8 | U16 | U32) as integer) ->
      let word, words = next words in
      let bits, signed =
        match integer with
        | I8 -> (8, true)
        | I16 -> (16, true)
        | I32 -> (32, true)
        | U8 -> (8, false)
        | U16 -> (16, false)
        | U32 | I64 | U64 -> (32, false)
      in
      (extended ~bits ~signed word, words)
  | Integer ((I64 | U64) as integer) ->
      let low, words = next words in
      let high, words = next words in
      let bits = Int64.(logor (shift_left (of_int high) 32) (of_int low)) in
      let n =
        if integer = U64 then Exact.of_unsigned_int64 bits
        else if Int64.compare bits 0L >= 0 then Exact.of_unsigned_int64 bits
        else
          Exact.subtract (Exact.of_unsigned_int64 bits)
            (Exact.shift_left (Exact.of_int 1) 64)
      in
      (Int n, words)
  | Bool ->
      let word, words = next words in
      if word > 1 then non_canonical "%08x is no bool" word;
      (Con (word, None), words)
  | Tuple tys ->
      let parts, words =
        List.fold_left
          (fun (parts, words) ty ->
            let part, words = decode layouts ty words in
            (part :: parts, words))
          ([], words) tys
      in
      (Tup (List.rev parts), words)
  | Data datatype -> decode_data layouts datatype words
  | Text | List _ | Ref _ | Array _ | Vector _ | Arrow _ -> object_result ()
  | Float F32 ->
      let word, words = next words in
      (Flt (Float_pattern.of_bits F32 (Int64.of_int word)), words)
  | Float F64 ->
      (* Low word first, as a 64-bit integer. *)
      let low, words = next words in
      let high, words = next words in
      let bits = Int64.(logor (shift_left (of_int high) 32) (of_int low)) in
      (Flt (Float_pattern.of_bits F64 bits), words)

and decode_data layouts (datatype : Program_gen.datatype) words =
  let count = List.length datatype.constructors in
  let instance = instance layouts.instances datatype in
  let tag word =
    if word >= count then non_canonical "tag %d of %d constructors" word count;
    word
  in
  match Layout.representation layouts.layout instance with
  | Enumeration -> (
      (* Every payload is of no words, but a constructor may still take
         an argument: a value of a datatype of one constructor whose own
         payload has no words. *)
      match words with
      | word :: words ->
          let index = tag word in
          let arg =
            match (constructor_at datatype index).argument with
            | None -> None
            | Some ty -> Some (fst (decode layouts ty []))
          in
          (Con (index, arg), words)
      | [] -> non_canonical "fewer words than the type has")
  | Nullable _ | Boxed _ -> raise (Undecoded Reference)
  | Flat { tagged; payload } ->
      if List.exists (fun word -> word <> Layout.Scalar) payload then
        raise (Undecoded Reference);
      let index, words =
        if tagged then
          match words with
          | word :: words -> (tag word, words)
          | [] -> non_canonical "fewer words than the type has"
        else (0, words)
      in
      let width = List.length payload in
      if List.length words < width then
        non_canonical "fewer words than the type has";
      let payload_words = List.filteri (fun i _ -> i < width) words in
      let after = List.filteri (fun i _ -> i >= width) words in
      let constructor = constructor_at datatype index in
      let arg, unused =
        match constructor.argument with
        | None -> (None, payload_words)
        | Some ty ->
            let arg, unused = decode layouts ty payload_words in
            (Some arg, unused)
      in
      if List.exists (fun word -> word <> 0) unused then
        non_canonical "a payload word constructor %d does not use is not zero"
          index;
      (Con (index, arg), after)

(* [decode_result layouts ty words]: the whole of [words] is one value of
   [ty]. *)
let decode_result layouts ty words =
  match decode layouts ty words with
  | value, [] -> Ok value
  | _, _ :: _ -> Error (Non_canonical "more words than the type has")
  | exception Undecoded undecoded -> Error undecoded

(* The oracle *)

(* What [main ()] gives: a value or a language fault. *)
type answer = Value of observed | Fault of Isa.fault

(* What the evaluator says of the program: the answer of [main ()], which
   it applies as the program runs (Eval.program's entry); a fault in a
   top-level value, which the build refuses; a region's object used after
   its block or a local stored where it would outlive it, which the
   locality check refuses; or no verdict. *)
type oracle =
  | Answer of answer
  | Build_fault of string
  | Region_stop of string
  | Oracle_no_verdict of string

(* [oracle_main ~basis text]: the program typed after the declarations
   [basis], the Basis as the compiler builds every program after it, or a
   seeded fault's change of it, and its [main]. *)
let oracle_main ~basis text =
  let closed =
    match Parse.program ~path:"generated.sml" text with
    | Error error -> failwith (Parse.describe error)
    | Ok program -> (
        match Infer.program ~basis program with
        | Error error -> failwith (Type_error.describe error)
        | Ok closed -> (
            match Match_check.closed closed with
            | Error errors ->
                failwith
                  (String.concat "\n" (List.map Match_check.describe errors))
            | Ok checked -> Match_check.closed_program checked))
  in
  let main =
    match Env.find closed.environment "main" with
    | Some (Value { var; scheme = _ }) -> var
    | Some (Constructor _ | Constructor_value _ | Primitive _ | Build _) | None ->
        failwith "no value main"
  in
  (closed.typed, main)

(* What [main] of [typed] gives, applied to [writer] where one is given. *)
let oracle_answer ?writer ty (typed, main) =
  let outcome = Eval.program ~entry:main ?writer typed in
  match (outcome.stopped, outcome.entry) with
  | Some ({ stop = Fault _; _ } as stopped), _ ->
      Build_fault (Eval.describe_stop stopped)
  | Some ({ stop = Region_ended _ | Region_stored _; _ } as stopped), _
  | None,
    Some (Error ({ stop = Region_ended _ | Region_stored _; _ } as stopped))
    ->
      Region_stop (Eval.describe_stop stopped)
  | Some ({ stop = Too_deep | Step_bound _ | Unsupported _; _ } as stopped), _
  | None,
    Some
      (Error ({ stop = Too_deep | Step_bound _ | Unsupported _; _ } as stopped))
    ->
      Oracle_no_verdict (Eval.describe_stop stopped)
  | None, Some (Ok value) -> Answer (Value (of_value ty value))
  | None, Some (Error { stop = Fault fault; _ }) -> Answer (Fault fault)
  | None, None -> failwith "the evaluator did not apply main"

(* What [main ()] of [text] gives. *)
let oracle ~basis ty text = oracle_answer ty (oracle_main ~basis text)

(* The VM *)

(* What the runner says: the returned words, or a fault by its name in
   spec/isa; or no verdict. *)
type vm = Returned of int list | Faulted of Isa.fault | Vm_no_verdict of string

(* The resource faults of the VM, whose limits the evaluator does not
   have: a run that stops with one before the evaluator's end stopped
   earlier, which the differential contract allows.  The runner's limits
   are fixed far above what the generator's programs need, so such a stop
   is suspect: it gives no verdict, counted under its own kind and bounded
   by the share, rather than an agreement. *)
let resource_fault : Isa.fault -> bool = function
  | Region_limit | Heap_limit | Stack_limit | Object_too_large -> true
  | Overflow | Divide_by_zero | Bounds | Loan_expired | Quota | Unreachable
  | Bad_message ->
      false

let fault_named name =
  List.find_opt (fun fault -> (Isa.fault_info fault).name = name) Isa.fault_list

let word_of_hex text =
  if String.length text <> 8 then None
  else int_of_string_opt ("0x" ^ text)

(* The block an entry appended to: the count of its writer and all its bytes. *)
type block = { count : int; bytes : string }

(* The work of one run as the runner counts it: the fuel it spent, and the
   window loads, owner resolutions and range tests the interpreter made,
   each summed over the run's calls; and of a fault the PCs of its frames,
   innermost first, the PC that faulted and then each frame's continuation,
   where [deeper] says the runner left more frames out. *)
type work = {
  fuel : int;
  window_loads : int;
  owner_resolutions : int;
  range_tests : int;
  frames : int list;
  deeper : bool;
  block : block option;  (* of a run that was given one *)
}

let decimal text =
  if text <> "" && String.for_all (fun c -> c >= '0' && c <= '9') text then int_of_string_opt text
  else None

(* The work at the end of the runner's line, "fuel F loads L resolutions R
   tests T", given in reverse order of its words, and the words before it
   in their order.  Each count is decimal digits, as the runner prints it. *)
let work_of_reversed = function
  | tests :: "tests" :: resolutions :: "resolutions" :: loads :: "loads" :: fuel :: "fuel" :: before
    -> (
      match List.map decimal [ fuel; loads; resolutions; tests ] with
      | [ Some fuel; Some window_loads; Some owner_resolutions; Some range_tests ] ->
          Some
            ( { fuel; window_loads; owner_resolutions; range_tests; frames = []; deeper = false; block = None },
              List.rev before )
      | _ -> None)
  | _ -> None

(* The words after "at" on the line of a fault: the PCs of its frames, and
   whether "more" ends them. *)
let frames_of_words words =
  let deeper = List.mem "more" words in
  let words = List.filter (fun word -> word <> "more") words in
  let frames = List.filter_map decimal words in
  if frames <> [] && List.compare_lengths frames words = 0 then Some (frames, deeper) else None

(* Its one line, "returned W... WORK" or "faulted NAME WORK at FRAMES",
   WORK as work_of_reversed and FRAMES as frames_of_words reads it: what the
   runner says and the run's work. *)
let parse_line line =
  match String.split_on_char ' ' line with
  | "returned" :: rest -> (
      match work_of_reversed (List.rev rest) with
      | Some (work, words) ->
          let decoded = List.filter_map word_of_hex words in
          if List.compare_lengths decoded words = 0 then Some (Returned decoded, work) else None
      | None -> None)
  | "faulted" :: name :: rest -> (
      let ended = List.take_while (fun word -> word <> "at") rest in
      let stopped = List.drop (List.length ended + 1) rest in
      match (work_of_reversed (List.rev ended), frames_of_words stopped, fault_named name) with
      | Some (work, []), Some (frames, deeper), Some fault ->
          Some (Faulted fault, { work with frames; deeper })
      | _ -> None)
  | _ -> None

(* [line] before its last words, "block COUNT BYTES", and those as the count
   and the bytes, where it ends in them. *)
let block_of_line line =
  match List.rev (String.split_on_char ' ' line) with
  | bytes :: count :: "block" :: before -> (
      let rec decoded at =
        if at = String.length bytes then Some []
        else if at + 2 > String.length bytes then None
        else
          match (int_of_string_opt ("0x" ^ String.sub bytes at 2), decoded (at + 2)) with
          | Some byte, Some rest -> Some (Char.chr byte :: rest)
          | (Some _ | None), _ -> None
      in
      match (decimal count, if bytes = "-" then Some [] else decoded 0) with
      | Some count, Some bytes ->
          (String.concat " " (List.rev before), Some { count; bytes = String.of_seq (List.to_seq bytes) })
      | _ -> (line, None))
  | _ -> (line, None)

exception Failed of string

let fail fmt = Printf.ksprintf (fun s -> raise (Failed s)) fmt

type runner = { path : string; work_dir : string }

(* [run_working runner ~function_table ~code ~shapes ~constants ~root_maps]:
   what the runner says of the image's sections, given as bytes so a seeded
   fault can change them, and the work of the run, which a run without a
   verdict does not report. Given [counts], the runner writes there the
   instructions the run started at each PC.  The run starts at the function
   [entry], on a stack of [stack_words] where they are given; given [room], it takes a writer over a block of that many bytes,
   and the work holds the block. *)
let run_working ?counts ?stack_words ?room ?(entry = 0) runner ~function_table ~code ~shapes ~constants ~root_maps =
  let written name bytes =
    let path = Filename.concat runner.work_dir name in
    Out_channel.with_open_bin path (fun out -> Out_channel.output_string out bytes);
    path
  in
  let functions = written "program.functions" function_table in
  let code = written "program.code" code in
  let shapes = written "program.shapes" shapes in
  let constants = written "program.constants" constants in
  let root_maps = written "program.maps" root_maps in
  match
    Spawn.run ~program:runner.path
      ~arguments:
        ((match stack_words with None -> [] | Some words -> [ "-s"; string_of_int words ])
        @ (match room with None -> [] | Some bytes -> [ "-w"; string_of_int bytes ])
        @ [ functions; code; shapes; constants; root_maps; string_of_int entry ]
        @ Option.to_list counts)
      ~environment:[] ~output_limit:65_536 ~seconds:120.
  with
  | Error reason -> fail "the runner cannot start: %s" reason
  | Ok { ending; output; truncated } -> (
      let line = String.trim output in
      if truncated then fail "the runner wrote too much";
      match ending with
      | Exited status when status = runner_ended -> (
          let line, block = block_of_line line in
          if Option.is_some block <> Option.is_some room then
            fail "the runner's line says nothing of the block it was asked for: %S" line;
          match parse_line line with
          | Some (vm, work) -> (vm, Some { work with block })
          | None -> fail "the runner's line is unreadable: %S" line)
      | Exited status when status = runner_no_verdict -> (Vm_no_verdict line, None)
      | Exited status when status = runner_disagree ->
          fail "%s: %s" strategies_disagree line
      | Exited status when status = runner_refused ->
          fail "the runtime refuses the compiled code: %s" line
      | Exited status -> fail "the runner exited %d: %s" status line
      | Signaled signal -> fail "the runner was killed by signal %d: %s" signal line
      | Timed_out -> fail "the runner timed out")

let run_sections ?counts runner ~function_table ~code ~shapes ~constants ~root_maps =
  fst (run_working ?counts runner ~function_table ~code ~shapes ~constants ~root_maps)

(* Everything the runner receives of a compiled program: two builds whose
   inputs are equal run alike, so a rerun is needed exactly where they
   differ in some byte of these. *)
type runner_input = {
  function_table : string;
  code : string;
  shapes : string;
  constants : string;
  root_maps : string;
  stack_words : int option;  (* where the build bounds the program's calls *)
}

let runner_input compiled =
  let sections = Driver.sections compiled in
  {
    function_table = sections.function_table;
    code = sections.code_section;
    shapes = (Driver.shapes compiled :> string);
    constants = Driver.constants compiled;
    root_maps = sections.root_map_table;
    stack_words =
      (match Driver.depths compiled with
      | [ { unbounded = None; words; _ } ] -> Some words
      | _ -> None);
  }

(* The pattern names every field, so a field added to the input fails to
   compile here until the comparison reads it too. *)
let same_runner_input { function_table; code; shapes; constants; root_maps; stack_words }
    (other : runner_input) =
  String.equal function_table other.function_table
  && String.equal code other.code && String.equal shapes other.shapes
  && String.equal constants other.constants
  && String.equal root_maps other.root_maps
  && Option.equal Int.equal stack_words other.stack_words

(* [run_input runner input]: run_working of what a build hands the runner, on the
   stack that it derives, which no run may exceed. *)
let run_input ?counts runner { function_table; code; shapes; constants; root_maps; stack_words } =
  let vm, work =
    run_working ?counts ?stack_words runner ~function_table ~code ~shapes ~constants ~root_maps
  in
  (match (vm, stack_words) with
  | Faulted fault, Some words when fault = Stack_limit ->
      fail "the program needs more than the %d words of stack that the build derives" words
  | (Faulted _ | Returned _ | Vm_no_verdict _), _ -> ());
  (vm, work)

(* [run_vm_working runner compiled]: run_working of a compiled program. *)
let run_vm_working ?counts runner compiled = run_input ?counts runner (runner_input compiled)

let run_vm ?counts runner compiled = fst (run_vm_working ?counts runner compiled)

(* The comparison *)

(* What one program gave: a verdict, or no verdict and why. *)
type verdict = Agreed of string | No_verdict of string

let words_text words = String.concat " " (List.map (Printf.sprintf "%08x") words)

let fault_text fault = Core_print.fault_name fault

let compare_answers layouts ty answer vm =
  match (answer, vm) with
  | _, Vm_no_verdict line -> No_verdict line
  | Value _, Faulted fault when resource_fault fault ->
      No_verdict ("stopped earlier by " ^ fault_text fault)
  | Fault expected, Faulted fault when resource_fault fault && fault <> expected ->
      No_verdict ("stopped earlier by " ^ fault_text fault)
  | Value expected, Returned words -> (
      match decode_result layouts ty words with
      | Ok got when observed_equal got expected -> Agreed "value"
      | Ok got ->
          fail "the VM returned %s (%s), the evaluator %s" (observed_text got)
            (words_text words) (observed_text expected)
      | Error Reference -> No_verdict "a reference in the result"
      | Error (Non_canonical why) ->
          fail "the VM returned non-canonical words %s: %s" (words_text words) why)
  | Fault expected, Faulted fault when fault = expected -> Agreed "fault"
  | Fault expected, Faulted fault ->
      fail "the VM faulted %s, the evaluator %s" (fault_text fault)
        (fault_text expected)
  | Fault expected, Returned words ->
      fail "the VM returned %s, the evaluator faulted %s" (words_text words)
        (fault_text expected)
  | Value expected, Faulted fault ->
      fail "the VM faulted %s, the evaluator gave %s" (fault_text fault)
        (observed_text expected)

let main_result (generated : Program_gen.t) =
  match
    List.find_map
      (fun (binder : Program_gen.binder) ->
        match binder.binder_ty with
        | Function_ty { region = false; params = []; result }
          when binder.binder_name = "main" ->
            Some result
        | Function_ty _ | Value_ty _ | Loop_ty -> None)
      generated.binders
  with
  | Some ty -> ty
  | None -> failwith "a generated program without main"

(* What the run counts, each count by the words the report gives it, or by
   its kind after one of the prefixes below: a job's worker hands its counts
   over with its report, and the counts of all jobs add up. *)
let tallies : (string, int) Hashtbl.t = Hashtbl.create 64

let tally ?(by = 1) key =
  Hashtbl.replace tallies key (by + Option.value ~default:0 (Hashtbl.find_opt tallies key))

let tallied () = List.sort compare (List.of_seq (Hashtbl.to_seq tallies))

(* The programs run again under another build, by what the build does. *)
let run_again = "run again "

(* The generated programs of each verdict, and those of each kind of
   [code_kinds]. *)
let agreed = "agreed: "

let no_verdict = "no verdict: "

let programs_with_code = "with code: "

(* What the builds that emit every function hold and merged builds do not:
   what merging saves in code. *)
let duplicate_bytes = "duplicate function bytes with merging off, 0 with it on"

(* Figures of inlining far over its own, so that one more build of each
   program holds copies of most callees that may be copied: what a program
   means must not depend on the figures. *)
let generous : Inlining.figures = { small = 100; spread = 400; loops = 400; heads = 400 }

(* What [run_again] calls the builds of [others_of]. *)
let other_builds = "under several choices at once, or with most functions copied"

(* The builds, run again or not, of a program with functions as code. *)
let builds_giving_code = "builds with functions as code"

(* Whether [inner] lies in [outer], a span of the same file. *)
let within (outer : Span.t) (inner : Span.t) =
  let position ({ line; column } : Span.position) = (line, column) in
  Source_text.equal_path inner.file outer.file
  && position outer.start <= position inner.start
  && position inner.stop <= position outer.stop

(* The codes the calls of [mono] give, each with the parameter it is given
   to. *)
let codes_given mono =
  List.concat_map
    (fun instance ->
      List.filter_map
        (fun (given : Mono.given) ->
          Option.map (fun code -> (given.parameter, code)) given.given_code)
        (Mono.given instance))
    (Mono.functions mono)

(* Whether [code] is a [fn], and not a function named where it is given. *)
let is_fn (code : Mono.given_code) =
  Core_name.func_name code.code_func = Mono.literal_name

(* What the calls that give code in [compiled], made from [mono], show of the
   rule, each once: the kind of loop and of function, the leaves held against
   the figure, a function held by another, the calls a figure declined, and
   a build that fell back. *)
let code_kinds compiled mono =
  let given = codes_given mono in
  let written (span : Span.t) =
    Source_text.equal_path span.file (Source_text.path "generated.sml")
  in
  let leaves (code : Mono.given_code) =
    List.fold_left
      (fun sum (held : Mono.held_value) -> sum + List.length held.held_leaves)
      0 code.holds
  in
  let any test = List.exists (fun (parameter, code) -> test parameter code) given in
  let to_loop ~own (parameter : Code_parameter.t) (code : Mono.given_code) =
    written code.given_at
    && List.exists (fun name -> written (Value_var.span name) = own) parameter.names
  in
  let holds_code =
    List.exists
      (fun instance ->
        let place = Mono.function_place instance in
        any (fun _ code ->
            written code.given_at
            && Option.is_some (Mono.code_at mono place code.given_at)
            && List.exists
                 (fun var -> Option.is_some (Mono.code_in place var))
                 code.captured))
      (Mono.functions mono)
  in
  let passed_on =
    List.exists
      (fun instance ->
        let { Typed_tree.var; _ } = Mono.binding instance in
        written (Value_var.span var)
        && String.starts_with ~prefix:Program_gen.passing_on_prefix (Value_var.name var)
        && List.exists
             (fun (given : Mono.given) -> Option.is_some given.given_code)
             (Mono.given instance))
      (Mono.functions mono)
  in
  let declined test =
    List.exists (fun ({ cause; _ } : Mono.declined) -> test cause) (Mono.declined mono)
  in
  List.filter_map
    (fun (kind, holds) -> if holds then Some kind else None)
    [
      ("give code", given <> []);
      ("give code to a loop of the Basis", any (to_loop ~own:false));
      ("give code to a function of their own", any (to_loop ~own:true));
      ("give code to a function that passes it on to itself", passed_on);
      ( "give a named function",
        any (fun _ code -> written code.given_at && not (is_fn code)) );
      ("give a function that holds another", holds_code);
      ( "give code of as many leaves as the figure",
        Driver.gives_code compiled
        && any (fun _ code -> leaves code = Program_gen.figures.leaves) );
      ( "have a function of too many leaves",
        declined (function Leaves _ -> true | Versions | Written_in_callee -> false) );
      ("give one loop too many functions", declined (fun cause -> cause = Versions));
      ( "give a function to the loop it is written in",
        declined (fun cause -> cause = Written_in_callee) );
      ("make a first test at the call", Driver.tests_at_calls compiled);
      ("fell back from code", given <> [] && not (Driver.gives_code compiled));
    ]

(* The fewest programs of each kind in a hundred generated: about half of
   what the generator gives, so a change that stops it reaching one fails here.
   The generator chooses no fallback, which comes seldom. *)
let least_programs_with_code =
  [
    ("give code", 12.);
    ("give code to a loop of the Basis", 9.);
    ("give code to a function of their own", 5.5);
    ("give code to a function that passes it on to itself", 0.5);
    ("give a named function", 7.);
    ("give a function that holds another", 0.8);
    ("give code of as many leaves as the figure", 3.5);
    ("have a function of too many leaves", 2.4);
    ("give one loop too many functions", 1.2);
    ("give a function to the loop it is written in", 0.5);
    ("make a first test at the call", 0.3);
  ]

(* The generated programs whose stack the build derives, and so runs them on. *)
let on_derived_stacks = "on the stack that the build derives"

(* The least share of them, in per cent: most programs of the generator recurse
   by tail calls alone. *)
let least_on_derived_stacks = 40.

let count_code compiled mono =
  if (runner_input compiled).stack_words <> None then tally on_derived_stacks;
  List.iter (fun kind -> tally (programs_with_code ^ kind)) (code_kinds compiled mono)

let emit_every = { Driver.chosen with merging = Emit_every }

(* The off switches, each alone: every switch a chain, the blocks in SSA
   order, each loop's test above it, every function emitted, every full
   application of a function that builds a closure two calls, every call
   through a value left a call through it, every switch on a known constant
   or a negated comparison kept unfolded, every value moved to where it is
   used, every ref an object, each rule of a match making its own loads and
   content checks of bit patterns, every value computed where it is used, all work
   where the program does it, every jump to a jump kept, every loop's test where the
   loop has it, no range of an integer used, and every first test in the
   function called.
   An off switch does more work at run time, so its build can stop at a
   limit the chosen build did not reach; a program the chosen build gives a
   verdict on then gives none, counted under the off switch's name and
   bounded with the rest by the share, rather than passing unseen or failing
   the run. *)
let off_switches : (string * Driver.options) list =
  [
    ("with every switch a chain", { Driver.chosen with search = Compare_chain });
    ("with the blocks in SSA order", { Driver.chosen with order = Ssa_order });
    ("with each loop's test above it", { Driver.chosen with order = Chained });
    ("with every jump to a jump kept", { Driver.chosen with jumps = Jump_as_written });
    ("with every function emitted", emit_every);
    ("with a step for every field", { Driver.chosen with fields = Fields_apart });
    ("with a field loaded, added to and stored apart",
      { Driver.chosen with field_sums = Add_apart });
    ("with the arity of every function kept", { Driver.chosen with arity = Keep_arity });
    ("with the calls through a value kept", { Driver.chosen with value_calls = Known_names });
    ("with every switch kept unfolded", { Driver.chosen with switches = Keep_switches });
    ("with every move of slot assignment kept", { Driver.chosen with coalescing = Keep_moves });
    ("with no bit test shared", { Driver.chosen with bit_tests = Each_rule });
    ("with every object of constants built", { Driver.chosen with constructions = Build_each });
    ("with all work where the program does it", { Driver.chosen with sinking = Keep_places });
    ("with no work moved but loads", { Driver.chosen with sinking = Sink_loads });
    ("with every value computed where it is used", { Driver.chosen with repeats = Compute_again });
    ("with what refs hold read after each join", { Driver.chosen with forwarding = Read_after_joins });
    ("with refs told apart by type alone", { Driver.chosen with objects = By_type_alone });
    ("with every length read where it is written", { Driver.chosen with lengths = Read_each_time });
    ("with every ref an object", { Driver.chosen with refs = Keep_refs; flat_refs = Keep_objects });
    ("with no flat ref", { Driver.chosen with flat_refs = Keep_objects });
    ("with no loop turned", { Driver.chosen with loop_tests = Keep_tests });
    ("with every constant loaded where it is read", { Driver.chosen with loop_constants = Load_at_uses });
    ("with no range of an integer used", { Driver.chosen with ranges = Ignore_ranges });
    ("with every constant of an index added apart", { Driver.chosen with addresses = Constants_apart });
    ("with no range of a loop's counter", { Driver.chosen with ranges = Ranges_without_counters });
    ("with every first test in the callee", { Driver.chosen with first_tests = Test_in_callee });
  ]

(* The builds beside the chosen one and each off switch alone.  Each names
   whether it gives functions as code and copies functions, so it stays what
   it is whatever the compiler's choices are.  [as_written] does neither.  The
   others vary it: [both] does both at the figures of the compiler's choices,
   [code_alone] and [copies_alone] one of them.  [many_copies] copies at the
   generous figures, and gives code within the figures the generated programs
   pass, so that calls are declined often. *)
let as_written : Driver.options =
  { Driver.chosen with
    closures = Keep_closures; calls = Keep_calls; first_tests = Test_in_callee }

let kept = ("as written, with every call kept", as_written)

let code_alone =
  ( "with functions as code, and every call kept",
    { as_written with closures = Give_code Mono.chosen_figures } )

let copies_alone =
  ( "with functions copied, and every closure built",
    { as_written with calls = Copy_calls Inlining.chosen_figures } )

let both =
  { (snd code_alone) with
    calls = Copy_calls Inlining.chosen_figures;
    first_tests = Test_at_call Inlining.chosen_figures }

let many_copies =
  ( "with most functions copied or their first tests, and few versions given code",
    { as_written with
      closures = Give_code Program_gen.figures; calls = Copy_calls generous;
      first_tests = Test_at_call generous } )

(* Those of [both] with other instructions.  [sequences] has neither family of
   them, and [copies_of_sequences] copies at the generous figures as well.
   [branch_rows] and [addition_rows] have one family, with the off switches
   of what that family's selection meets: a chain of tests, blocks in an
   order that leaves an arm behind its branch, a comparison that folding
   would have put in its plain form; a value kept in a place of its own, a
   field in one from its match on. *)

let without_rows : Driver.options =
  { both with branches = Compare_then_branch; additions = Load_constant }

let sequences =
  ("with a test and its branch, and an added constant, each a sequence", without_rows)

let copies_of_sequences =
  ( "with most functions copied, a test and its branch, and an added constant, each a sequence",
    { without_rows with calls = Copy_calls generous } )

let branch_rows =
  ( "with a test and its branch one step, in a chain, its blocks in SSA order, \
     no switch folded, an added constant a sequence",
    { without_rows with
      branches = Compare_and_branch; search = Compare_chain; order = Ssa_order;
      switches = Keep_switches } )

let addition_rows =
  ( "with an added constant one step, a test and its branch a sequence, \
     every element access from copies, every move kept and all work where the program does it",
    { without_rows with
      additions = Add_constant; elements = Copy_operands; coalescing = Keep_moves;
      constructions = Build_each;
      sinking = Keep_places;
      loop_constants = Load_at_uses } )

let every_off_switch =
  ( "with every off switch",
    {
      Driver.search = Compare_chain;
      order = Ssa_order;
      jumps = Jump_as_written;
      merging = Emit_every;
      fields = Fields_apart;
      field_sums = Add_apart;
      arity = Keep_arity;
      value_calls = Known_names;
      refs = Keep_refs;
      flat_refs = Keep_objects;
      switches = Keep_switches;
      lengths = Read_each_time;
      ranges = Ignore_ranges;
      addresses = Constants_apart;
      objects = By_type_alone;
      repeats = Compute_again;
      forwarding = Read_after_joins;
      loop_tests = Keep_tests;
      loop_constants = Load_at_uses;
      constructions = Build_each;
      sinking = Keep_places;
      coalescing = Keep_moves;
      bit_tests = Each_rule;
      closures = Keep_closures;
      branches = Compare_then_branch;
      additions = Load_constant;
      elements = Copy_operands;
      calls = Keep_calls;
      first_tests = Test_in_callee;
    } )

(* What [check] runs the program [text] under beside each off switch
   alone: [kept], [many_copies], and one of the other seven builds for about
   a seventh of the programs each, by a digest of the text, so the suite takes
   three builds more for each program and not nine. *)
let others_of text =
  let rotated =
    [
      sequences; branch_rows; addition_rows; copies_of_sequences; copies_alone; code_alone;
      every_off_switch;
    ]
  in
  let turn = Char.code (Digest.string text).[0] mod List.length rotated in
  [ kept; many_copies; List.nth rotated turn ]

(* The stops of [many_copies], run again or the same as the chosen build.  Only
   that build's count, so that one fault counts once. *)
let stops_counted = "stops"

(* Those of them with a place in a copy. *)
let stops_in_copies = "stops in a copy"

(* Those of them at a construct of a [fn] given as code. *)
let stops_in_code = "stops in a fn given"

(* What the stop of a run of [compiled] shows, where it faulted. *)
let stop_shown compiled = function
  | Some { frames = pc :: continuations; deeper; _ } ->
      Some (Driver.stop compiled ~pc ~continuations, deeper)
  | Some { frames = []; _ } | None -> None

let shown places = String.concat " <- " (List.map Place.describe places)

(* Whether two builds of one program name one construct by [a] and [b].  A
   stop in a [while] names the function that holds the loop where the loop is
   built in place, and the loop where it is a function of its own.  So where
   one names a loop, the construct must lie in that loop, and the function the
   other names is not compared. *)
let same_place (a : Place.t) (b : Place.t) =
  let in_loop (place : Place.t) =
    Core_name.is_loop place.written_in
    && within (Core_name.func_span place.written_in) place.span
  in
  a.span = b.span && (Place.describe a = Place.describe b || in_loop a || in_loop b)

(* Whether the stop [copied] of a build with copies shows every place that
   [kept] shows, of the same program with every call kept, in its order, the
   first first.  It may show more: a call kept in tail position in a copy keeps
   the frame its caller would have given up.  Frames the runner left out are
   not compared. *)
let shows_calls (kept, (_ : bool)) (copied, copied_deeper) =
  let rec shows kept copied =
    match (kept, copied) with
    | [], _ -> true
    | _ :: _, [] -> copied_deeper
    | k :: ks, c :: cs -> shows (if same_place k c then ks else kept) cs
  in
  let same_first =
    match (kept, copied) with
    | k :: _, c :: _ -> same_place k c
    | [], [] -> true
    | [], _ :: _ | _ :: _, [] -> false
  in
  same_first && shows kept copied

(* Fails unless the stop [other] of another build is at the place [kept] of the
   program as written.  The calls around it are not compared: they may differ,
   since a function given as code can be built where it is applied. *)
let compare_places (kept, (_ : bool)) (other, (_ : bool)) =
  match (kept, other) with
  | place :: _, reached :: _ when same_place place reached -> ()
  | _ -> fail "stopped at %s, as written at %s" (shown other) (shown kept)

(* Counts the stop that shows [places] of [compiled], built as [many_copies]. *)
let count_stop compiled (places, (_ : bool)) =
  let in_code (place : Place.t) =
    List.exists
      (fun (_, (code : Mono.given_code)) -> is_fn code && within code.given_at place.span)
      (Option.fold ~none:[] ~some:codes_given (Driver.instances compiled))
  in
  tally stops_counted;
  if List.exists (fun (place : Place.t) -> Option.is_some place.entered_at) places then
    tally stops_in_copies;
  if Driver.gives_code compiled && List.exists in_code (List.take 1 places) then
    tally stops_in_code

(* What the stop of a run of the program [prepared], built with [options], shows,
   if it builds and stops at the fault [answer] names: a run that a limit
   stops earlier has no stop of that fault to compare. *)
let stop_of runner answer options prepared =
  match Driver.build options prepared with
  | Error (Internal why) -> fail "internal error of a build compared at a stop: %s" why
  | Error (Refused _) -> None
  | Ok compiled -> (
      match (answer, run_input runner (runner_input compiled)) with
      | Fault expected, (Faulted fault, work) when fault = expected ->
          stop_shown compiled work
      | (Fault _ | Value _), ((Faulted _ | Returned _ | Vm_no_verdict _), _) -> None)

(* What the stop of one program's language fault shows under the builds that
   the others are compared with: [written] as written with every call kept,
   and [kept options] built with [options] but every call kept; and under the
   compiler's choices, [chosen]. *)
type stops = {
  chosen : (Place.t list * bool) option;
  written : (Place.t list * bool) option;
  kept : Driver.options -> (Place.t list * bool) option;
}

(* The stops of the program [prepared], which the evaluator gives [answer] and
   whose run under the compiler's choices showed [shown]: nothing is built
   where that run did not fault. *)
let stops_of runner answer prepared shown =
  let of_build options =
    Option.bind shown (fun _ -> stop_of runner answer options prepared)
  in
  {
    chosen = shown;
    written = of_build as_written;
    kept = (fun options -> of_build { options with calls = Keep_calls; first_tests = Test_in_callee });
  }

(* Fails unless [stop], the stop of a build with [options], agrees
   with [stops].  A fault is at one place under every build (compare_places).
   With functions copied, it shows the places it shows without the copies
   (shows_calls).  Those are mostly the ones it shows as written; where they
   are not, since the other options too decide which functions are built where
   they are applied, that same build with every call kept is made to tell. *)
let compare_shown stops (options : Driver.options) stop =
  match (stops.written, stop) with
  | Some written, Some stop ->
      compare_places written stop;
      let copies = options.calls <> Keep_calls || options.first_tests <> Test_in_callee in
      if copies && not (shows_calls written stop) then
        Option.iter
          (fun kept ->
            if not (shows_calls kept stop) then
              fail "stopped at %s, with every call kept at %s"
                (shown (fst stop)) (shown (fst kept)))
          (stops.kept options)
  | None, _ | _, None -> ()

(* [again runner ty answer prepared (compiled, stops) (what, options)]: the
   program of [compiled], whose fault, if it has one, shows [stops], is built
   with [options] and run again where anything the runner receives differs:
   why the rerun gave no verdict, if it gave none.  A rerun is counted as
   [counted], which is [what] unless given.
   A refusal of the other build fails, as an internal error does.  An off
   switch may refuse a program at a bound, a frame of 256 slots or the reach
   of a branch, that the compiler's choices just meet; the programs compared
   here are far below both, so a refusal is a fault of the compiler.  An
   effect verdict is taken before every switch, so an annotated program
   keeps it under each.  The stop of a fault agrees with [stops]
   (compare_shown). *)
let again ?counted runner ty answer prepared (compiled, stops) (what, options) =
  match Driver.build options prepared with
  | Error (Internal why) -> fail "%s, internal error: %s" what why
  | Error (Refused _) ->
      fail "%s refused a program the compiler's choices compiled" what
  | Ok other ->
      if Driver.gives_code other then tally builds_giving_code;
      if options = emit_every then tally ~by:(Driver.duplicate_bytes other) duplicate_bytes;
      if options = snd many_copies then
        Option.iter (count_code other) (Driver.instances other);
      let input = runner_input other in
      let count stop =
        if options = snd many_copies then Option.iter (count_stop other) stop
      in
      if same_runner_input input (runner_input compiled) then begin
        count stops.chosen;
        None
      end
      else begin
        tally (run_again ^ Option.value counted ~default:what);
        let vm, work = run_input runner input in
        let compared () =
          let verdict = compare_answers (layouts_of ty) ty answer vm in
          (match verdict with
          | Agreed _ ->
              let stop = stop_shown other work in
              compare_shown stops options stop;
              count stop
          | No_verdict _ -> ());
          verdict
        in
        match compared () with
        | Agreed _ -> None
        | No_verdict why -> Some (what ^ ": " ^ why)
        | exception Failed why -> fail "%s: %s" what why
      end

(* How [check] reads a refusal of the chosen build: as a failure, for a
   program written so that it compiles, or as no verdict. *)
type build_refusal = Refusal_fails | Refusal_no_verdict

(* [check runner ~basis ty text]: the program [text], whose [main]
   gives a value of type [ty], on both sides.  [refusal] reads a refusal of
   the build: a generated program is written so that the front end and the
   locality check accept it, and every construct it uses compiles, so its
   refusal fails.  A program the evaluator stops at a region's end that
   the build compiles fails either way: the locality check missed it.  The
   chosen build is compared with each off switch alone and with [others].
   No option changes how a program is checked and lowered, so that is done
   once and every build is made of it. *)
let check ?(refusal = Refusal_no_verdict) ?others runner ~basis ty text =
  let oracle = oracle ~basis ty text in
  let built =
    Result.bind (Driver.prepared ~path:"generated.sml" text) (fun prepared ->
        Result.map (fun compiled -> (prepared, compiled)) (Driver.build Driver.chosen prepared))
  in
  match (oracle, built) with
  | _, Error (Internal why) -> fail "internal error of the compiler: %s" why
  | Build_fault _, Error (Refused _) -> Agreed "refused at build"
  | Build_fault why, Ok _ ->
      fail "the build compiled a program the evaluator stops: %s" why
  | Region_stop why, Ok _ ->
      fail "the build compiled a program that outlives a region: %s" why
  | _, Error (Refused why) -> (
      let why = String.concat "; " why in
      match refusal with
      | Refusal_no_verdict -> No_verdict ("not compiled: " ^ why)
      | Refusal_fails -> fail "the build refuses a generated program: %s" why)
  | Oracle_no_verdict why, Ok _ -> No_verdict why
  | Answer answer, Ok (prepared, compiled) ->
      let vm, work = run_vm_working runner compiled in
      let verdict = compare_answers (layouts_of ty) ty answer vm in
      let shown = stop_shown compiled work in
      let stops = stops_of runner answer prepared shown in
      (match verdict with
      | Agreed _ -> compare_shown stops Driver.chosen shown
      | No_verdict _ -> ());
      let first = (compiled, stops) in
      if Driver.duplicate_bytes compiled <> 0 then
        fail "the merged build holds %d duplicate function bytes"
          (Driver.duplicate_bytes compiled);
      let others = match others with Some others -> others | None -> others_of text in
      (* The first other build that gave no verdict names the program's. *)
      let off = List.map (again runner ty answer prepared first) off_switches in
      let other = List.map (again ~counted:other_builds runner ty answer prepared first) others in
      let reasons = off @ other in
      (match (verdict, List.filter_map Fun.id reasons) with
       | Agreed _, why :: _ -> No_verdict why
       | (Agreed _ | No_verdict _), _ -> verdict)

(* The run *)

(* Counts a program of the verdict [table], by its kind: the reason without
   its digits, so that the places of one kind count as one. *)
let count table why =
  let kind = String.to_seq why |> Seq.filter (fun c -> c < '0' || c > '9') |> String.of_seq in
  tally (table ^ if String.length kind > 100 then String.sub kind 0 100 else kind)

(* The kinds counted under [table], and their counts. *)
let kinds_of table tallies =
  List.filter_map
    (fun (key, n) ->
      if String.starts_with ~prefix:table key then
        let start = String.length table in
        Some (String.sub key start (String.length key - start), n)
      else None)
    tallies

let total table tallies = List.fold_left (fun sum (_, n) -> sum + n) 0 (kinds_of table tallies)

let print_counts table tallies =
  List.iter (fun (kind, n) -> Printf.printf "  %5d  %s\n" n kind) (kinds_of table tallies)

(* The generated programs that use a region, those of them that agreed, and
   how many runs under an off switch they took. *)
let region_programs_drawn = "programs with a region"

let region_programs_agreed = "programs with a region that agreed"

let region_program_reruns = "reruns of programs with a region"

let reruns () = total run_again (tallied ())

(* Whether a generated program uses a region: [region] is a reserved word,
   and no name the generator writes holds it, so it is in the text exactly
   where a block opens or a parameter takes a region. *)
let uses_region text =
  let word = "region" in
  let last = String.length text - String.length word in
  let rec from i =
    i <= last
    && (String.sub text i (String.length word) = word || from (i + 1))
  in
  from 0

let property runner ~basis (generated : Program_gen.t) =
  let text = Pretty.program generated.program in
  let region = uses_region text in
  let before = reruns () in
  let counted () =
    if region then (
      tally region_programs_drawn;
      tally ~by:(reruns () - before) region_program_reruns)
  in
  match
    check ~refusal:Refusal_fails runner ~basis (main_result generated) text
  with
  | Agreed kind ->
      counted ();
      count agreed kind;
      if region then tally region_programs_agreed;
      true
  | No_verdict why ->
      counted ();
      count no_verdict why;
      true
  | exception Failed why -> QCheck2.Test.fail_report why

(* The decoder's refusals bite: words a broken emission could leave are
   refused, and canonical words read back as the values they encode. *)
let decoder_checks () =
  let flat : Program_gen.datatype =
    { datatype_name = "t";
      constructors =
        [ { constructor_name = "A"; argument = Some (Integer I8) };
          { constructor_name = "B"; argument = None } ] }
  in
  let unit_like : Program_gen.datatype =
    { datatype_name = "u"; constructors = [ { constructor_name = "U"; argument = None } ] }
  in
  let over_unit_like : Program_gen.datatype =
    { datatype_name = "v";
      constructors =
        [ { constructor_name = "V"; argument = Some (Data unit_like) };
          { constructor_name = "W"; argument = None } ] }
  in
  let int n = Int (Exact.of_int n) in
  let power_63 = Exact.shift_left (Exact.of_int 1) 63 in
  let cases : (Program_gen.ty * int list * (observed, undecoded) result) list =
    [ (Integer I8, [ 0xFFFF_FF80 ], Ok (int (-128)));
      (Integer I8, [ 0x80 ], Error (Non_canonical ""));
      (Integer U8, [ 0x180 ], Error (Non_canonical ""));
      (Integer I16, [ 0xFFFF_8000 ], Ok (int (-32768)));
      (Integer U16, [ 0xFFFF ], Ok (int 0xFFFF));
      (* low word first *)
      (Integer I64, [ 0xFFFF_FFFF; 0x7FFF_FFFF ],
       Ok (Int (Exact.subtract power_63 (Exact.of_int 1))));
      (Integer I64, [ 0; 0x8000_0000 ], Ok (Int (Exact.negate power_63)));
      (Integer U64, [ 0; 0x8000_0000 ], Ok (Int power_63));
      (Bool, [ 2 ], Error (Non_canonical ""));
      (Data flat, [ 0; 5 ], Ok (Con (0, Some (int 5))));
      (Data flat, [ 1; 0 ], Ok (Con (1, None)));
      (Data flat, [ 1; 7 ], Error (Non_canonical ""));
      (Data flat, [ 2; 0 ], Error (Non_canonical ""));
      (Data flat, [ 0 ], Error (Non_canonical ""));
      (Data flat, [ 0; 0; 0 ], Error (Non_canonical ""));
      (* an enumeration whose constructor takes a value of no words *)
      (Data over_unit_like, [ 0 ], Ok (Con (0, Some (Con (0, None)))));
      (Data over_unit_like, [ 1 ], Ok (Con (1, None)));
      (* a real low word first; an f32 in one word *)
      (Float F64, [ 0x0000_0ABC; 0x7FF0_0000 ],
       Ok (Flt (Float_pattern.of_bits F64 0x7FF0_0000_0000_0ABCL)));
      (Float F32, [ 0x8000_0000 ], Ok (Flt (Float_pattern.of_bits F32 0x8000_0000L)));
      (Float F64, [ 0 ], Error (Non_canonical ""));
      (Float F32, [ 0; 0 ], Error (Non_canonical "")) ]
  in
  List.for_all
    (fun (ty, words, want) ->
      match (decode_result (layouts_of ty) ty words, want) with
      | Ok got, Ok want -> observed_equal got want
      | Error (Non_canonical _), Error (Non_canonical _)
      | Error Reference, Error Reference ->
          true
      | Ok _, Error _
      | Error _, Ok _
      | Error (Non_canonical _), Error Reference
      | Error Reference, Error (Non_canonical _) ->
          false)
    cases

(* Written programs: floats at the operands that tell one pattern from
   another, which the generator draws too
   rarely or not at all: a NaN's payload, quiet and signaling, of either
   sign; both zeros; the infinities; the smallest subnormal.  Each must
   give a value, compared bit for bit.  Arithmetic and [/] in both formats,
   arguments and results of calls, top-level values the build writes back
   as constants; every ordering and [==] with a NaN and with zeros, where
   an ordering built as the negation of another, or an equality of
   patterns, gives another answer; a [real] at an odd word, in a tuple
   and in a flat datatype's payload. *)
let real = Program_gen.Float F64

let f32 = Program_gen.Float F32
let int = Program_gen.Integer I32

(* The declarations each written program of a format starts with. *)
let real_operands =
  {|val nan = Real.fromBits 0wx7FF0000000000ABC
val negNan = Real.fromBits 0wxFFF8000000000123
val negZero = Real.fromBits 0wx8000000000000000
val inf = Real.fromBits 0wx7FF0000000000000
val tiny = Real.fromBits 0wx0000000000000001
val third = 1.0 / 3.0
fun quotient (a : real, b) = a / b
|}

let f32_operands =
  {|val nan = F32.fromBits 0wx7F800001
val negNan = F32.fromBits 0wxFFC00ABC
val negZero = F32.fromBits 0wx80000000
val inf = F32.fromBits 0wxFF800000
val tiny = F32.fromBits 0wx00000001
val third = (1.0 : f32) / 3.0
fun quotient (a : f32, b) = a / b
|}

(* Boxed datatypes: a list (null N and the cons cell C), built by a loop,
   reversed, wrapped in an option and taken apart; a tree whose Leaf is
   null and whose two other constructors are told apart by their tags. *)
let boxed_list_text =
  {|datatype l = N | C of int * l
fun upto (n : int) = if n = 0 then N else C (n, upto (n - 1))
fun len (x : l) = case x of N => 0 | C (_, t) => 1 + len t
fun sum (x : l) = case x of N => 0 | C (h, t) => h + sum t
fun rev (x : l, acc : l) = case x of N => acc | C (h, t) => rev (t, C (h, acc))
fun first (x : l) = case x of N => 0 - 1 | C (h, _) => h
fun some (x : l) = if len x > 3 then SOME x else NONE
fun size (x : l option) = case x of NONE => 0 | SOME y => len y
fun main () =
  let
    val xs = upto 10
    val ys = rev (xs, N)
  in
    (len xs, sum xs, first ys, first xs, sum (C (100, ys)), size (some ys) + size (some N))
  end|}

let boxed_tree_text =
  {|datatype t = Leaf | One of int | Node of t * int * t
fun insert (x : int, s : t) =
  case s of
    Leaf => One x
  | One y => if x < y then Node (One x, y, Leaf) else Node (Leaf, y, One x)
  | Node (l, y, r) => if x < y then Node (insert (x, l), y, r) else Node (l, y, insert (x, r))
fun total (s : t) = case s of Leaf => 0 | One y => y | Node (l, y, r) => total l + y + total r
fun count (s : t) = case s of Leaf => 0 | One _ => 1 | Node (l, _, r) => count l + 1 + count r
fun leftmost (s : t) = case s of Leaf => 0 - 1 | One y => y | Node (Leaf, y, _) => y | Node (l, _, _) => leftmost l
fun build (n : int, s : t) = if n = 0 then s else build (n - 1, insert (n * 7 - (n * 7 div 13) * 13, s))
fun main () =
  let val s = build (20, Leaf) in (total s, count s, leftmost s, total (insert (1000, s))) end|}

(* A call returns at most 12 words, so each program returns 12 or
   fewer, and a float program 6 floats or fewer, so that one given words
   it should not have still returns a value to compare. *)
let written_programs : (string * Program_gen.ty * string) list =
  let tuple n ty = Program_gen.Tuple (List.init n (fun _ -> ty)) in
  (* Refs, observed through the scalars the program computes from them:
     a counter written and read in a loop; a ref of two leaves, one a
     [real], assigned whole; a ref of a list, of a boxed datatype; a ref of
     a ref; a ref of [unit], whose read and write move nothing; and an
     assignment of constants, loaded into scratch words first. *)
  [ (* The [fn] and the call that raises its arity both hold the loop.  Where a
       build keeps both, the loop is a function of its own; where it keeps one,
       the loop is made where it stands. *)
    ( "a fault in a function built in place in a while of a function that returns a fn",
      Integer I32,
      "fun h (z : int) = fn (n : int) =>\n\
      \  let val i = ref 0 in\n\
      \    while !i < 1 do\n\
      \      let fun once (y : int) = y div n in i := once (!i) end;\n\
      \    !i end\n\
       fun main () = let val r = ref 0 in h 0 (!r) + h 2 (!r) end\n" );
    ( "a fault in a while of a function that returns a fn",
      Integer I32,
      "fun h (f : int -> unit) = fn (n : int, a : int array) =>\n\
      \  let val i = ref 0 in\n\
      \    while !i < n do (f 1; f 2; Array.update (a, 3, 0); i := !i + 1); !i end\n\
       fun main () =\n\
      \  h (fn _ => ()) (0, Array.array (1, 0)) + h (fn _ => ()) (1, Array.array (1, 0))\n" );
    (* What a call given a copy of its callee must keep: arguments that
       write, in their order and once; a callee with a loop of its own, one
       that opens a region, one that calls another small one; and a fault
       in a callee after its caller has written. *)
    ( "calls of small functions",
      int,
      {|datatype list = Nil | Cons of int * list
fun note (log : int ref, n : int) = (log := !log * 10 + n; n)
fun less (x : int, y : int) = x - y
fun twice (x : int) = less (x, less (0, x))
fun digits (n : int) =
  let fun go (n : int, acc : int) = if n = 0 then acc else go (n div 10, acc + 1) in go (n, 0) end
fun held (n : int) =
  region r limit 64 in case Cons (n, Nil) at r of Nil => 0 | Cons (x, _) => x + 1 end
fun main () =
  let
    val log = ref 0
    val a = less (note (log, 1), note (log, 2))
    val b = less (note (log, 3), twice (note (log, 4)))
    val c = digits 1234 + digits (!log)
    val d = held (note (log, 5)) * held (note (log, 6))
  in !log + 7 * a + 11 * b + 13 * c + 17 * d end
|} );
    (* A callee in tail position whose own tail call goes back to the loop
       through a function value: each round must give its frame back. *)
    ( "tail calls through a small function",
      int,
      {|fun apply (f : int * int -> int, n : int, acc : int) = f (n, acc)
fun loop (n : int, acc : int) = if n = 0 then acc else apply (loop, n - 1, acc + n)
fun main () = loop (30000, 0)
|} );
    (* The last level of the recursion faults in one of its many calls, in
       the copy of a function that also runs in the levels above. *)
    ( "a fault in the last level of a recursion",
      int,
      {|fun move (a : int array, i : int) = (Array.update (a, i, 60 div Array.sub (a, i)); Array.sub (a, i))
fun walk (a, n : int, i : int) =
  if n = 1 then move (a, i)
  else walk (a, n - 1, i) + move (a, i) + walk (a, n - 1, if i = 3 then 0 else i + 1)
fun main () = let val a = Array.array (4, 7) in walk (a, 3, 0) + walk (a, 5, 2) end
|} );
    (* Lengths a loop reads: of an array and a vector from outside, in the
       loop of another too, in a loop that makes no pass, of a row that each
       pass chooses, and in one whose pass runs the function again. *)
    ( "lengths read once",
      int,
      {|val primes = Vector.fromList [2, 3, 5, 7, 11]
fun total (a : int array array, i : int, s : int) =
  if i = Array.length a then s
  else
    let val row = Array.sub (a, i)
        fun go (j : int, s : int) =
          if j >= Array.length row then s
          else go (j + 1, s * Vector.length primes + Array.sub (row, j) mod Array.length a)
    in total (a, i + 1, go (0, s mod 1000)) end
fun deep (a : int array, n : int) : int =
  let fun go (i : int, s : int) =
        if i = Array.length a then s else go (i + 1, s + (if n = 0 then i else deep (a, n - 1)))
  in go (0, 0) end
fun same (n : int) =
  let val a = Array.array (n, 1) val b = Array.array (4, 1) val v = Array.vector b
  in Array.length a * 1000 + Array.length b * 100 + Vector.length v * 10 + Array.length a end
fun main () =
  let val a = Array.tabulate (3, fn i => Array.tabulate (i * 2, fn j => i * 7 + j))
      val none = Array.array (0, Array.array (1, 1))
  in total (a, 0, 1) + total (none, 0, 9) + deep (Array.array (3, 0), 3) + same (Array.length a) end
|} );
    ( "lengths of what a closure captured",
      int,
      {|fun mk (a : int array) = fn (k : int) =>
  let fun go (i, s) = if i >= Array.length a then s else go (i + 1, s + Array.sub (a, i) * k) in go (0, 0) end
fun mk2 (v : int vector) = fn (k : int) =>
  let fun go (i, s) = if i >= Vector.length v then s + k else go (i + 1, s + Vector.sub (v, i)) in go (0, 0) end
fun run (fs, x, acc) = case fs of [] => acc | f :: r => run (r, x + 1, acc * 3 + f x)
fun main () =
  let val a = Array.tabulate (5, fn i => i)
      val b = Array.array (0, 1)
  in run ([mk a, mk2 (Vector.fromList [1,2,3]), mk b, mk2 (Array.vector a), fn y => y], 1, 0) end
|} );
    ( "loops of one function with a constant for each",
      int,
      {|fun fill (a : int array, i : int, step : int, v : int) =
  if i >= Array.length a then () else (Array.update (a, i, v); fill (a, i + step, step, v * 3 + step))
fun sum (a : int array, i : int, s : int) =
  if i = Array.length a then s else sum (a, i + 1, s + Array.sub (a, i))
fun main () =
  let val a = Array.array (9, 1) and b = Array.array (0, 1)
  in fill (a, 0, 2, 5); fill (a, 1, 3, 100000); fill (b, 0, 1, 7); sum (a, 0, 0) - sum (b, 0, 4) end
|} );
    ( "a fault in a small function",
      int,
      {|fun part (x : int, y : int) = x div y
fun main () =
  let val log = ref 1 in part (6, !log) + (log := 0; part (3, !log)) + part (1, 1) end
|} );
    (* Effect annotations the build holds: a region allocation under
       @noheap, a partial application of an annotated function built by
       its unannotated caller, a function no entry reaches that would
       break its annotation, and a self-recursive sum under @noalloc and @nosuspend.
       Every off switch keeps these verdicts. *)
    ( "effect annotations held",
      int,
      {|datatype list = Nil | Cons of int * list
@noheap fun first (n : int) =
  region r limit 64 in case Cons (n, Nil) at r of Nil => 0 | Cons (x, _) => x end
@noheap fun add (a : int) (b : int) = a + b
fun apply (f : int -> int) = f 2
@noheap fun unused (n : int) = !(ref n)
@noalloc @nosuspend fun sum (n : int, acc : int) = if n = 0 then acc else sum (n - 1, acc + n)
fun main () = first 5 + apply (add 1) + sum (3, 0)
|} );
    (* A function of 13 argument words entered only by tail calls on the
       paths of a curried function's [fn], directly or one call deeper,
       so built in place there; a full application of the curried
       function must not make it a call. *)
    ( "shared callee over the limits of a call",
      int,
      {|fun wide (a, b, c, d, e, f, g, h, i, j, k, l, m : int) = a + m
fun left n = wide (n, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13)
fun right n = wide (n, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 14)
fun choose flag = fn n => if flag then left n else right n
fun wide2 (a, b, c, d, e, f, g, h, i, j, k, l, m : int) = a * m
fun left2 n = wide2 (n, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13)
fun right2 n = wide2 (n, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 14)
fun deeper flag = fn n => if flag then left2 (n + 1) else right2 (n + 2)
fun main () = choose true 1 + 100 * choose false 2 + 10000 * deeper false 3|} );
    (* Guards: their order observed through a counter each guard
       increments, in [fun] clauses and in [case] rules, a guard reached
       only once its pattern has matched; guards in nested matches, one
       inside another's guard and one reached on several paths of the
       decision tree; and [fun] clauses whose guard or body compares with
       [=] in parentheses, one with a result type before its guard. *)
    (* Switch folding at the edges it must handle: a self tail call
       passing a constant to the entry of e, a function of its own since
       main calls it twice, which switches on it and reads it nowhere else
       (the jump goes to the case; the entry stays block 0);
       the same where the else arm reads it too (left alone: sent to the
       arm, f true would return true); and a loop whose back edge passes
       its header a constant (the back edge goes to the case, and the
       header, left with one incoming edge, loses its parameter). *)
    ( "switch folding through an entry and a loop header",
      int,
      {|fun e b = if b then e false else 7
fun f b = if b then f false else b
fun g (n : int) =
  let fun loop b = if b then loop false else n in loop (n > 0) end
fun main () =
  e true + e false + 10 * (if f true then 1 else if f false then 2 else 3)
  + 100 * g 4|} );
    (* Fields loaded below their match: past a store, while the contents of
       the ref beside them are read where the program reads them; and at
       uses on each side of a loop. *)
    ( "a field read after a store to the ref beside it",
      int,
      {|datatype t = E | T of int ref * int * t
fun f (t, n : int) =
  case t of
    E => 0
  | T (r, k, _) =>
      let val x = !r in (r := 10 * n; if n > 1 then x + k + !r else k) end
fun main () =
  let val r = ref 7
  in f (T (r, 100, E), 3) + 1000 * f (T (r, 5, E), 1) + 10000 * f (E, !r) end|} );
    ( "fields read in a loop, after it and never",
      int,
      {|datatype t = E | T of int * int * int * t
fun f (t, n : int) =
  case t of
    E => 0
  | T (a, b, c, rest) =>
      let
        fun go (i : int, s : int, u : int) = if i = 0 then s else go (i - 1, s + a, u)
        val s = go (n, 0, c)
      in if s > 20 then s + b else case rest of E => s | T (d, _, _, _) => s + d end
fun main () =
  let val t = T (3, 1000, 7, T (50, 0, 0, E))
  in f (t, 2) + f (t, 9) + 10000 * f (T (1, 2, 3, E), 4) end|} );
    ( "guards in order",
      int,
      {|fun tick (c : int ref, b : bool) = (c := !c + 1; b)
fun f (c, x : int) if tick (c, x > 10) = 1
  | f (c, x) if tick (c, x > 5) = 2
  | f _ = 3
fun g (c, a : int option, b : bool) =
  case (a, b) of
    (SOME x, _) if tick (c, x = 0) => 10
  | (_, true) if tick (c, b) => 20
  | (SOME _, _) => 30
  | (NONE, _) => 40
fun main () =
  let val c = ref 0
  in f (c, 20) + f (c, 7) + f (c, 1) + g (c, SOME 0, false)
     + g (c, SOME 1, true) + g (c, SOME 1, false) + g (c, NONE, true)
     + 1000 * !c
  end|} );
    ( "guards in nested matches",
      tuple 6 int,
      {|datatype t = A of int | B of int * int | C
fun classify (x : t, y : t) =
  case (x, y) of
    (A n, _) if n > 0 andalso (case y of B (p, q) if p = q => true | _ => false) => 1
  | (_, B (p, _)) if (case x of C => p > 2 | A m if m < 0 => true | _ => false) => 2
  | (A n, C) => n
  | _ => (case x of B (a, b) if a < b => 3 | B _ => 4 | _ => 5)
fun main () =
  (classify (A 1, B (2, 2)), classify (C, B (3, 0)), classify (A ~1, B (1, 0)),
   classify (A 7, C), classify (B (1, 2), C), classify (B (2, 1), A 1))|} );
    ( "guards on fun clauses",
      tuple 5 int,
      {|fun sign (x : int) if x < 0 = ~1
  | sign 0 = 0
  | sign x : int if (x = 1) = 100
  | sign _ = 1
fun same (a : int, b : int) if a > b = (a = b + 1)
  | same (a, b) = a = b
fun count (s : bool) = if s then 1 else 0
fun main () =
  (sign ~5, sign 0, sign 1, sign 7,
   count (same (3, 2)) + 2 * count (same (4, 4)) + 4 * count (same (5, 3)))|} );
    ( "a counter ref",
      int,
      {|fun count (r : int ref, n : int) =
  if n = 0 then !r else (r := !r + n; count (r, n - 1))
fun main () = count (ref 0, 10) + count (ref 5, 3)|} );
    ( "a ref of two leaves",
      Tuple [ int; real; int ],
      {|fun swap (r : (int * real) ref) =
  let val (n, x) = !r in r := (n * 2, x + 0.5) end
fun main () =
  let val r = ref (3, 1.25) val start = #1 (!r)
  in swap r; swap r; (start, #2 (!r), #1 (!r)) end|} );
    ( "a ref of a list",
      int,
      {|datatype l = N | C of int * l
fun sum (x : l) = case x of N => 0 | C (h, t) => h + sum t
fun push (r : l ref, x : int) = r := C (x, !r)
fun main () =
  let val r = ref N in push (r, 4); push (r, 7); push (r, 9); sum (!r) end|} );
    ( "a ref of a ref and of unit",
      Tuple [ int; int ],
      {|fun main () =
  let val inner = ref 1 val outer = ref inner val u = ref ()
  in (!outer) := 41; u := (); !u; (!inner + 1, !(!outer)) end|} );
    ( "a ref assigned constants",
      Tuple [ int; real; Program_gen.Bool ],
      {|fun main () =
  let val r = ref (0, 0.0, false) in r := (12, ~2.5, true); !r end|} );
    (* Arrays, observed through scalars: one-word elements filled and
       summed in loops; an element of an int, a real and a bool; six reals,
       the element bound's 12 words; seven reals wrapped in a datatype of
       one constructor, a one-word element; packed elements of one and two
       bytes, signed and unsigned; elements of no word, whose read
       and write still test the index; an index at the length, a negative
       index and a negative length, each faulting with Bounds. *)
    ( "an array filled and summed",
      Tuple [ int; int; int ],
      {|fun fill (a : int array, i : int) =
  if i = Array.length a then () else (Array.update (a, i, i * i); fill (a, i + 1))
fun sum (a : int array, i : int) =
  if i = Array.length a then 0 else Array.sub (a, i) + sum (a, i + 1)
fun main () =
  let val a = Array.array (6, 7) in fill (a, 1); (sum (a, 0), Array.length a, Array.sub (a, 0)) end|} );
    ( "an array of three leaves",
      Tuple [ int; real; Program_gen.Bool; Program_gen.Bool ],
      {|fun main () =
  let val a = Array.array (3, (1, 0.5, false))
  in Array.update (a, 2, (9, ~1.5, true));
     let val (n, x, b) = Array.sub (a, 2) val (m, y, c) = Array.sub (a, 0)
     in (n + m, x + y, b, c) end
  end|} );
    ( "an array of six reals",
      tuple 6 real,
      {|fun main () =
  let val a = Array.array (2, (1.0, 2.0, 3.0, 4.0, 5.0, 6.0))
  in Array.update (a, 1, (0.5, 0.25, 0.125, 1.5, 2.5, 3.5));
     let val (p, q, r, s, t, u) = Array.sub (a, 1) val (v, _, _, _, _, w) = Array.sub (a, 0)
     in (p + v, q, r, s, t, u + w) end
  end|} );
    ( "an array of seven reals in a datatype",
      tuple 2 real,
      {|datatype w = W of real * real * real * real * real * real * real
fun main () =
  let val a = Array.array (2, W (1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0))
  in Array.update (a, 0, W (0.5, 0.0, 0.0, 0.0, 0.0, 0.0, 9.5));
     case (Array.sub (a, 0), Array.sub (a, 1)) of
       (W (p, _, _, _, _, _, g), W (x, _, _, _, _, _, y)) => (p + x, g + y)
  end|} );
    ( "packed arrays of bytes and of two-byte integers",
      Tuple
        [
          Program_gen.Integer U8;
          Program_gen.Integer U8;
          Program_gen.Integer I16;
          Program_gen.Integer I16;
          Program_gen.Integer I8;
          int;
        ],
      {|fun main () =
  let val b = Array.array (5, (0w7 : u8)) val h = Array.array (3, (~300 : i16))
      val c = Array.array (2, (~5 : i8))
  in Array.update (b, 1, 0w250); Array.update (b, 4, 0w255); Array.update (h, 2, 32767);
     (Array.sub (b, 1), Array.sub (b, 0) + Array.sub (b, 4), Array.sub (h, 0), Array.sub (h, 2),
      Array.sub (c, 1), Array.length b + Array.length h)
  end|} );
    ( "an array of unit",
      int,
      {|fun main () =
  let val a = Array.array (3, ()) in Array.update (a, 2, ()); Array.sub (a, 1); Array.length a end|} );
    ( "an index at the length",
      int,
      {|fun main () = let val a = Array.array (3, 1) in Array.sub (a, 3) end|} );
    ( "a negative index",
      int,
      {|fun main () = let val a = Array.array (3, 1) in Array.update (a, ~1, 5); 0 end|} );
    ( "a unit element outside the array",
      int,
      {|fun main () = let val a = Array.array (2, ()) in Array.sub (a, 2); 1 end|} );
    ( "a negative length",
      int,
      {|fun main () = Array.length (Array.array (~1, 0.5))|} );
    (* Vectors, built by the body of Vector.fromList and observed through
       scalars: ints read back at each index and summed in a loop; elements
       of two leaves, one a [real]; packed bytes; elements that are
       references, from a 400-element list (the runner's heap holds it
       with no collection); the length; an index at the length,
       faulting with Bounds; the empty list; an app's alias of the
       builder; a top-level scalar computed through the builder, which the
       evaluator settles at build time. *)
    ( "a vector built from a list and read",
      Tuple [ int; int; int; int ],
      {|fun sum (v : int vector, i : int) =
  if i = Vector.length v then 0 else Vector.sub (v, i) + sum (v, i + 1)
fun main () =
  let val v = Vector.fromList [3, 1, 4, 1, 5]
  in (Vector.sub (v, 0), Vector.sub (v, 2), Vector.sub (v, 4), sum (v, 0)) end|} );
    ( "vectors of pairs and of bytes",
      Tuple [ int; real; Program_gen.Integer U8; int ],
      {|fun main () =
  let val p = Vector.fromList [(1, 0.5), (2, ~1.25), (3, 8.0)]
      val b = Vector.fromList [(0w7 : u8), 0w250, 0w255]
      val (n, x) = Vector.sub (p, 1)
  in (n + #1 (Vector.sub (p, 2)), x, Vector.sub (b, 1), Vector.length b) end|} );
    ( "a vector of references from a long list",
      Tuple [ int; int ],
      {|datatype l = N | C of int * l
fun build (n : int, acc : l list) = if n = 0 then acc else build (n - 1, C (n, C (n, N)) :: acc)
fun total (v : l vector, i : int) =
  if i = Vector.length v then 0
  else (case Vector.sub (v, i) of C (a, C (b, _)) => a + b | C (a, N) => a | N => 0) + total (v, i + 1)
fun main () =
  let val v = Vector.fromList (build (400, [])) in (total (v, 0), Vector.length v) end|} );
    (* Top-level vectors, computed at build time and written back as
       constant objects: a table a function reads; one vector reached
       through two bindings and a pair; an i8 table, whose negative
       elements come back sign-extended; a vector of vectors, read with
       two Vector.sub; pairs with a real. *)
    ( "a top-level table a function reads",
      Tuple [ int; int; int ],
      {|val table = Vector.fromList [1, 2, 3]
fun entry i = Vector.sub (table, i)
fun main () = (entry 0 + entry 2, Vector.length table, entry 1)|} );
    ( "one top-level vector reached by several paths",
      Tuple [ int; int; int ],
      {|val shared = Vector.fromList [10, 20, 30]
val alias = shared
val both = (shared, alias)
fun main () = (Vector.sub (#1 both, 0), Vector.sub (#2 both, 2), Vector.sub (alias, 1))|} );
    ( "top-level vectors of i8, of vectors and of pairs",
      Tuple [ Program_gen.Integer I8; int; int; real ],
      {|val signed = Vector.fromList [(1 : i8), ~2, ~128, 127]
val rows = Vector.fromList [Vector.fromList [1, 2], Vector.fromList [3, 4, 5]]
val pairs = Vector.fromList [(1, 0.5), (2, ~1.25)]
fun main () =
  (Vector.sub (signed, 2), Vector.sub (Vector.sub (rows, 1), 2) + Vector.length (Vector.sub (rows, 0)),
   #1 (Vector.sub (pairs, 1)), #2 (Vector.sub (pairs, 1)))|} );
    ( "a top-level vector a function computed, its row shared",
      Tuple [ int; int; int ],
      {|fun squares (0, acc) = acc
  | squares (n, acc) = squares (n - 1, n * n :: acc)
val table = Vector.fromList (squares (6, []))
val rows = Vector.fromList [table, Vector.fromList [7], table]
fun main () =
  (Vector.sub (Vector.sub (rows, 2), 5), Vector.length (Vector.sub (rows, 0)) + Vector.length rows,
   Vector.sub (table, 0) + Vector.sub (Vector.sub (rows, 1), 0))|} );
    (* Top-level values of boxed datatypes, written back as constant
       objects: a list literal, a list sharing it as its tail and a
       constructor over it; a tree holding a singleton, a nullary
       constructor the image holds as an object, used alone as a
       constant, and a case on the top-level tree. *)
    ( "top-level lists, a shared tail and a constructor over one",
      tuple 5 int,
      {|datatype t = C of int * int list | N
fun sum [] = 0 | sum (x :: r) = x + sum r
fun len [] = 0 | len (_ :: r) = 1 + len r
val l = [1, 2, 3]
val shared = 10 :: l
val c = C (1, l)
fun main () =
  (sum l, sum shared, len shared, case c of C (a, r) => a + sum r | N => 0,
   case shared of _ :: r => sum r | [] => 0)|} );
    ( "a top-level tree with a singleton, and a case on it",
      tuple 5 int,
      {|datatype t = Leaf | Mark | Node of t * int * t
val tree = Node (Node (Leaf, 1, Mark), 2, Node (Mark, 3, Leaf))
val m = Mark
fun total (s : t) = case s of Leaf => 0 | Mark => 100 | Node (l, y, r) => total l + y + total r
fun marks (s : t) = case s of Mark => 1 | Leaf => 0 | Node (l, _, r) => marks l + marks r
fun main () =
  (total tree, marks tree, total m,
   case tree of Node (Node (_, a, Mark), b, _) => a * 10 + b | _ => 0,
   marks (Node (m, 0, m)))|} );
    (* Constructors whose payload has no word ([C of unit], [D of u]) are
       image singletons: built at run time, through a function value and
       at top level, and matched. *)
    ( "singletons of a payload of no word",
      tuple 5 int,
      {|datatype u = U
datatype t = Leaf | C of unit | D of u | Node of t * int * t
fun mk n = if n = 0 then Leaf else if n = 1 then C () else if n = 2 then D U
  else Node (mk (n - 3), n, C ())
fun count (s : t) =
  case s of
    Leaf => 0 | C () => 1 | D U => 10
  | Node (l, y, r) => count l + y + count r
fun mapl f [] = [] | mapl f (x :: r) = f x :: mapl f r
fun total [] = 0 | total (x :: r) = count x + total r
val c = C ()
val d = D U
val cs = mapl C [(), ()]
fun main () =
  (count (mk 1), count (mk 2), count (mk 5), count c + count d,
   total cs + total (mapl D [U, U, U]))|} );
    (* The payload of a singleton built at run time is evaluated for its
       effects; a boxed datatype whose null constructor's payload has no
       word keeps that constructor in slots. *)
    ( "effects in a payload of no word, and a null of a payload of no word",
      tuple 5 int,
      {|datatype u = U
datatype t = Leaf | C of unit | D of u | Node of t * int * t
datatype w = WC of unit | WN of w * w
fun size (x : w) = case x of WC () => 1 | WN (a, b) => size a + size b
fun grow n = if n = 0 then WC () else WN (grow (n - 1), WC ())
fun bump (r : int ref) = (r := !r + 1; ())
fun tick (r : int ref) = (r := !r + 10; U)
fun count (s : t) =
  case s of
    Leaf => 0 | C () => 1 | D U => 10
  | Node (l, y, r) => count l + y + count r
val w = WN (WC (), grow 2)
fun main () =
  let
    val r = ref 0
    val a = C (bump r)
    val b = D (tick r)
    val c = C (bump r)
  in
    (count a + count b + count c, !r, size (grow 3), size w, size (WC ()))
  end|} );
    ( "the length of a vector",
      int,
      {|fun main () = Vector.length (Vector.fromList [1.5, 2.5, 3.5, 4.5]) * 10|} );
    ( "an index outside a vector",
      int,
      {|fun main () = let val v = Vector.fromList [1, 2, 3] in Vector.sub (v, 3) end|} );
    ( "a vector of the empty list",
      int,
      {|fun main () = Vector.length (Vector.fromList ([] : int list)) + 7|} );
    ( "an app's alias of Vector.fromList",
      int,
      {|val make = Vector.fromList
fun main () = let val v = make [10, 20, 30] in Vector.sub (v, 1) + Vector.length v end|} );
    ( "a top-level scalar computed through Vector.fromList",
      int,
      {|val n = Vector.length (Vector.fromList [1, 2, 3])
fun main () = n * 2|} );
    (* The hidden part of a top-level [local], read by the functions of
       its visible part: an int, a table, a function and an alias of it,
       an alias of a primitive; a
       structure declared there and opened; and a structure that keeps
       its table and helpers hidden, as the Basis's Math does. *)
    ( "values of a local's hidden part",
      Tuple [ int; int; int ],
      {|local
  val base = 7
  val table = Vector.fromList [1, 4, 9, 16]
  fun scale x = x * base
  val twice = scale
  val len = Vector.length
in
  fun entry i = Vector.sub (table, i) + base
  fun main () = (entry 3, scale 2, twice (len table))
end|} );
    ( "a structure opened from a local's hidden part",
      int,
      {|local structure A = struct val x = 5 val v = Vector.fromList [x, x + 1] end in open A end
fun main () = x + Vector.sub (v, 1)|} );
    ( "a structure whose table and helpers are hidden",
      Tuple [ real; real ],
      {|structure M = struct
  local
    val coefficients = Vector.fromList [1.0, ~0.5, 0.25]
    fun horner (x : real, i : int) =
      if i < 0 then 0.0 else Vector.sub (coefficients, i) + x * horner (x, i - 1)
  in
    fun poly x = horner (x, Vector.length coefficients - 1)
  end
end
fun main () = (M.poly 2.0, M.poly 0.5)|} );
    (* The rest of Vector and Array, Basis code over the builders: maps,
       folds in both directions, searches and walks whose callbacks write
       a ref, so their order shows; an update and a concatenation; copies
       between arrays and from a vector, and an array's vector taken before
       the array changes; a top-level table built by Vector.tabulate; an
       update outside a vector, a copy past an array's end and negative
       tabulate lengths, each faulting with Bounds. *)
    ( "an array filled through a function value",
      int,
      {|fun fill (a : int array, i : int, f : int -> int) =
  if i < Array.length a then (Array.update (a, i, f i); fill (a, i + 1, f)) else ()
fun main () = let val a = Array.array (5, 0) in fill (a, 0, fn i => i * i); Array.sub (a, 4) end|} );
    ( "Vector.tabulate, its maps and its folds",
      tuple 4 int,
      {|fun main () =
  let val v = Vector.tabulate (5, fn i => i * i)
      val m = Vector.map (fn x => x + 1) v
      val w = Vector.mapi (fn (i, x) => i * 10 + x) v
  in (Vector.foldl (fn (x, a) => a * 2 + x) 0 m, Vector.foldr (fn (x, a) => a * 2 + x) 0 m,
      Vector.foldli (fn (i, x, a) => a + i * x) 0 w,
      Vector.foldri (fn (i, x, a) => a * 3 + i + x) 0 v) end|} );
    ( "Vector.update, concat and its searches",
      Tuple [ int; int; int; int; Program_gen.Bool; Program_gen.Bool ],
      {|fun pick NONE = ~1 | pick (SOME x) = x
fun picki NONE = ~1 | picki (SOME (i, x)) = i * 100 + x
fun main () =
  let val v = Vector.fromList [4, 8, 15, 16, 23, 42]
      val u = Vector.update (v, 2, 99)
      val c = Vector.concat [v, u, Vector.fromList []]
  in (Vector.sub (u, 2) + Vector.sub (v, 2), Vector.length c, pick (Vector.find (fn x => x > 15) c),
      picki (Vector.findi (fn (i, x) => i > 6 andalso x > 50) c),
      Vector.exists (fn x => x = 99) v, Vector.all (fn x => x > 3) c) end|} );
    ( "Vector.app and appi in order",
      int,
      {|fun main () =
  let val r = ref 0 val v = Vector.fromList [1, 2, 3]
  in Vector.app (fn x => r := !r * 10 + x) v; Vector.appi (fn (i, x) => r := !r * 2 + i * x) v; !r end|} );
    ( "a top-level table built by Vector.tabulate",
      Tuple [ int; int ],
      {|val squares = Vector.tabulate (5, fn i => i * i)
fun main () = (Vector.sub (squares, 4) + Vector.sub (squares, 1), Vector.length squares)|} );
    ( "arrays built, copied, modified and frozen",
      Tuple [ int; int; int; int; Program_gen.Bool; Program_gen.Bool ],
      {|fun main () =
  let val a = Array.tabulate (4, fn i => i + 1)
      val b = Array.fromList [10, 20, 30, 40, 50, 60]
  in Array.copy {src = a, dst = b, di = 1};
     Array.copyVec {src = Vector.fromList [7, 8], dst = b, di = 4};
     Array.modifyi (fn (i, x) => x + i) a;
     Array.modify (fn x => x * 2) a;
     let val v = Array.vector b
     in Array.update (b, 0, 0);
        (Vector.sub (v, 0), Vector.foldl (fn (x, s) => s * 2 + x) 0 v,
         Array.foldli (fn (i, x, s) => s + i * x) 0 a, Array.foldr (fn (x, s) => s * 3 + x) 0 b,
         Array.exists (fn x => x = 8) b, Array.all (fn x => x > 2) a)
     end
  end|} );
    ( "an array's walks, searches and folds",
      tuple 5 int,
      {|fun pick NONE = ~1 | pick (SOME x) = x
fun picki NONE = ~1 | picki (SOME (i, x)) = i * 100 + x
fun main () =
  let val a = Array.fromList [3, 1, 4, 1, 5, 9]
      val r = ref 0
  in Array.app (fn x => r := !r * 2 + x) a; Array.appi (fn (i, x) => r := !r + i * x) a;
     (!r, pick (Array.find (fn x => x > 4) a), picki (Array.findi (fn (i, x) => x = 1 andalso i > 1) a),
      Array.foldl (fn (x, s) => x - s) 0 a, Array.foldri (fn (i, x, s) => s * 2 + i + x) 0 a) end|} );
    ( "Vector.update outside the vector",
      int,
      {|fun main () = Vector.length (Vector.update (Vector.fromList [1, 2], 2, 0))|} );
    ( "Array.copy past the destination's end",
      int,
      {|fun main () =
  let val a = Array.array (3, 1) val b = Array.array (4, 0) in Array.copy {src = a, dst = b, di = 2}; 0 end|} );
    ( "a negative length for Vector.tabulate",
      int,
      {|fun main () = Vector.length (Vector.tabulate (~1, fn i => i))|} );
    ( "a negative length for Array.tabulate",
      int,
      {|fun main () = Array.length (Array.tabulate (~1, fn i => i))|} );
    (* A builder's callbacks write a ref, so a body that fills from the
       wrong end gives another number; a builder of boxed elements whose
       callback allocates, so a collection runs while the array is only
       partly filled. *)
    ( "tabulate callbacks in index order, writing a ref",
      tuple 3 int,
      {|fun main () =
  let val r = ref 0
      val v = Vector.tabulate (4, fn i => (r := !r * 10 + i + 1; i))
      val s = !r
      val a = Array.tabulate (4, fn i => (r := !r * 10 + i + 1; i * 2))
      val m = Vector.map (fn x => (r := !r mod 1000 * 10 + x; x)) v
  in (s, !r, Vector.sub (m, 3) + Array.sub (a, 3)) end|} );
    ( "tabulate of boxed elements whose callback allocates",
      tuple 2 int,
      {|fun total [] = 0 | total (x :: rest) = x + total rest
fun some NONE = 0 | some (SOME xs) = total xs
fun main () =
  let val v = Vector.tabulate (40, fn i => SOME (List.tabulate (i, fn j => j)))
      val a = Array.tabulate (40, fn i => [i, i + 1, i * 2])
  in (Vector.foldl (fn (x, s) => s + some x) 0 v,
      Array.foldl (fn (x, s) => s + total x) 0 a) end|} );
    ( "real arithmetic",
      tuple 6 real,
      real_operands
      ^ {|fun main () =
  (nan + 1.0, negNan * tiny, negZero + negZero, negZero - negZero,
   negZero * 2.5, inf - inf)|} );
    ( "real division and constants",
      tuple 6 real,
      real_operands
      ^ {|fun main () =
  (quotient (1.0, negZero), quotient (tiny, 2.0), quotient (third, inf),
   tiny * tiny, third, nan)|} );
    ( "lists built and matched",
      tuple 6 int,
      boxed_list_text );
    ( "a tree of three constructors, one null",
      tuple 4 int,
      boxed_tree_text );
    ( "a boxed datatype without null, and one of one constructor",
      tuple 4 int,
      {|datatype shape = Circle of int | Rect of int * int | Tri of int * int * int
datatype quad = Q of int * int * int * int * int
fun pick (k : int, n : int) =
  if k = 0 then Circle n else if k = 1 then Rect (n, n + 1) else Tri (n, k, 3)
fun area (s : shape) =
  case s of Circle r => 3 * r * r | Rect (w, h) => w * h + w | Tri (a, b, c) => a + 10 * b + 100 * c
fun corner (q : quad) = case q of Q (a, _, _, d, e) => a * 100 + d * 10 + e
fun main () =
  (area (pick (0, 5)), area (pick (1, 5)), area (pick (2, 5)),
   corner (Q (area (pick (0, 1)), 2, 3, 4, 5)))|} );
    ( "a tag search over five constructors and null, with a default",
      tuple 7 int,
      {|datatype e = Nil | A of int | B of int * e | Cc of real * int | D of e * e | F of int * int * int
fun score (x : e) =
  case x of
    Nil => 1
  | A n => n
  | B (n, t) => n + score t
  | Cc (r, n) => Real.floor r * 1000 + n
  | D (l, r) => score l * 2 + score r
  | F (a, b, c) => a - b * 10 + c * 100
fun kind (x : e) = case x of B _ => 10 | D _ => 20 | _ => 30
fun mk (k : int, n : int) =
  if k = 0 then Nil else if k = 1 then A n else if k = 2 then B (n, A (n + 1))
  else if k = 3 then Cc (Real.fromInt n + 0.5, n) else if k = 4 then D (A n, Nil)
  else F (n, 2, 3)
fun main () =
  (score (mk (0, 7)), score (mk (1, 7)), score (mk (2, 7)), score (mk (3, 7)),
   score (mk (4, 7)), score (mk (5, 7)),
   kind (mk (0, 1)) + kind (mk (2, 1)) * 100 + kind (mk (4, 1)) * 10000 + kind (mk (5, 1)) * 1000000)|} );
    ( "f32 arithmetic",
      tuple 6 f32,
      f32_operands
      ^ {|fun main () =
  (nan - 1.0, negNan / tiny, negZero + negZero, negZero - negZero,
   negZero * 2.5, inf + inf)|} );
    ( "f32 division and constants",
      tuple 6 f32,
      f32_operands
      ^ {|fun main () =
  (inf * negZero, quotient (1.0, negZero), quotient (tiny, 2.0),
   tiny * 0.5, third, negNan)|} );
    ( "real orderings",
      tuple 10 Bool,
      real_operands
      ^ {|fun main () =
  let
    val one = 1.0
    val zero = 0.0
  in
    (nan < one, nan > one, nan <= one, nan >= one, one > nan, one >= nan,
     negZero < zero, negZero <= zero, negZero >= zero, negZero > zero)
  end|} );
    ( "orderings of unequal operands",
      tuple 10 Bool,
      {|val tiny = Real.fromBits 0wx0000000000000001
val negZero = Real.fromBits 0wx8000000000000000
val fTiny = F32.fromBits 0wx00000001
val fNegZero = F32.fromBits 0wx80000000
fun main () =
  let
    val one = 1.0
    val two = 2.0
    val fOne = (1.0 : f32)
    val fTwo = (2.0 : f32)
  in
    (one < two, two <= one, two > one, one >= two, negZero < tiny,
     fOne < fTwo, fTwo <= fOne, fTwo > fOne, fOne >= fTwo, fNegZero < fTiny)
  end|} );
    ( "== and f32 orderings",
      tuple 12 Bool,
      {|val nan = Real.fromBits 0wx7FF8000000000001
val negZero = Real.fromBits 0wx8000000000000000
val fNan = F32.fromBits 0wxFFC00001
val fNegZero = F32.fromBits 0wx80000000
fun main () =
  let
    val one = 1.0
    val fOne = (1.0 : f32)
    val fZero = (0.0 : f32)
  in
    (Real.== (negZero, 0.0), Real.== (nan, nan), Real.== (one, one),
     one >= one, fNan >= fOne, fOne >= fNan, fNan > fOne, fOne <= fNan,
     F32.== (fNan, fNan), F32.== (fNegZero, fZero), fOne > fZero,
     fZero >= fNegZero)
  end|} );
    ( "a real at an odd word",
      Tuple
        [ f32;
          Data
            { datatype_name = "t";
              constructors =
                [ { constructor_name = "A"; argument = Some (Tuple [ f32; real ]) };
                  { constructor_name = "B"; argument = None } ] };
          real ],
      {|datatype t = A of f32 * real | B
fun pick (x : real) =
  if x < 0.0 then B else A (F32.fromBits 0wx7FC00001, x * 2.0)
fun main () =
  (F32.fromBits 0wx00000001, pick (Real.fromBits 0wx000FFFFFFFFFFFFF),
   Real.fromBits 0wxFFF0000000000001)|} );
    (* The sign operations keep every other bit: a NaN's payload, a
       signaling NaN's included, and both zeros. *)
    ( "real sign operations",
      tuple 6 real,
      real_operands
      ^ {|fun main () =
  (~nan, abs negNan, ~negZero, abs negZero, ~(quotient (0.0, 0.0)),
   abs (~inf))|} );
    ( "f32 sign operations",
      tuple 6 f32,
      f32_operands
      ^ {|fun main () =
  (~nan, abs negNan, ~negZero, abs negZero, ~(F32.fromBits 0wx7FC00042),
   abs (F32.fromBits 0wxFFC00042))|} );
    (* Narrowing at the overflow boundary of f32 and below its least
       subnormal; NaNs of both formats made canonical. *)
    ( "conversions between the formats",
      Tuple [ f32; f32; f32; f32; real; real ],
      {|fun narrow (x : real) = F32.fromReal x
fun main () =
  (narrow (Real.fromBits 0wx47EFFFFFE8000000),
   F32.fromReal (Real.fromBits 0wx47EFFFFFF0000000),
   narrow (Real.fromBits 0wxFFF0000000000ABC),
   narrow (Real.fromBits 0wx3690000000000001),
   F32.toLarge (F32.fromBits 0wx7F800001), F32.toLarge (F32.fromBits 0wx80000001))|}
    );
    (* Integers rounded once to the nearest float, a constant operand and
       a variable one; [2^62 + 2^38 + 1] at f32 rounds up, as it would
       not through a binary64 intermediate. *)
    ( "conversions from integers",
      Tuple [ real; real; f32; f32; real; f32 ],
      {|fun wide (n : int) = Real.fromInt n
fun large (n : i64) = F32.fromLargeInt n
fun main () =
  (wide 2147483647, Real.fromInt ~2147483648, F32.fromInt 16777217,
   F32.fromInt ~2147483647, Real.fromLargeInt (9223372036854775807 : i64),
   large 4611686293305294849)|} );
    (* Each rounding at ties, at negative fractions and at each side of
       the edges of int that it admits. *)
    ( "conversions to int",
      tuple 12 (Integer I32),
      {|fun round (x : real) = Real.round x
fun main () =
  (round 0.5, round 2.5, Real.round ~2.5, Real.trunc ~0.75, Real.floor ~0.75,
   Real.ceil ~0.75, Real.floor 2147483647.0, Real.ceil ~2147483648.9,
   Real.trunc ~2147483648.9, F32.ceil (~0.5 : f32),
   F32.floor (F32.fromBits 0wxCF000000), F32.trunc (F32.fromBits 0wx80000000))|}
    );
    (* [List.collate], whose annotation states SML's type: the first
       element that differs decides, a prefix is less, and a comparison
       built by [collate] compares lists of lists. *)
    ( "List.collate",
      tuple 5 int,
      {|fun rank (x : order) = case x of LESS => ~1 | EQUAL => 0 | GREATER => 1
fun main () =
  (rank (List.collate Int.compare ([1, 2, 3], [1, 2, 4])),
   rank (List.collate Int.compare ([1, 2], [1, 2])),
   rank (List.collate Int.compare ([1, 2, 3], [1, 2])),
   rank (List.collate Int.compare ([], [0])),
   rank (List.collate (List.collate Int.compare) ([[1], [2, 3]], [[1], [2]])))|}
    );
    (* [Vector.collate] and [Array.collate]: the first element that
       differs decides and no comparison follows it (the one after would
       divide by zero), a prefix is less, two empty ones are equal, and
       boxed elements (pairs, vectors, arrays) compare through their own
       comparison. *)
    ( "Vector.collate",
      tuple 6 int,
      {|fun rank (x : order) = case x of LESS => ~1 | EQUAL => 0 | GREATER => 1
fun pairs ((a, b), (c, d)) = case Int.compare (a, c) of EQUAL => Int.compare (b, d) | unequal => unequal
fun main () =
  let val v = Vector.fromList [1, 2, 3]
  in (rank (Vector.collate Int.compare (v, Vector.fromList [1, 2, 4])),
      rank (Vector.collate Int.compare (v, Vector.fromList [1, 2])),
      rank (Vector.collate Int.compare (Vector.fromList [], Vector.fromList [])),
      rank (Vector.collate (fn (x, y) => Int.compare (x div y, 1)) (Vector.fromList [1, 1, 1], Vector.fromList [1, 2, 0])),
      rank (Vector.collate pairs (Vector.fromList [(1, 2), (3, 4)], Vector.fromList [(1, 2), (3, 5)])),
      rank (Vector.collate (Vector.collate Int.compare) (Vector.fromList [v, Vector.fromList [5]], Vector.fromList [v]))) end|}
    );
    ( "Array.collate",
      tuple 6 int,
      {|fun rank (x : order) = case x of LESS => ~1 | EQUAL => 0 | GREATER => 1
fun pairs ((a, b), (c, d)) = case Int.compare (a, c) of EQUAL => Int.compare (b, d) | unequal => unequal
fun main () =
  let val a = Array.fromList [1, 2, 3]
      val r = ref 0
      fun counted (x, y) = (r := !r + 1; Int.compare (x div y, 1))
  in (rank (Array.collate Int.compare (a, Array.fromList [1, 2, 3])),
      rank (Array.collate Int.compare (Array.fromList [], a)),
      rank (Array.collate Int.compare (a, Array.fromList [])),
      rank (Array.collate counted (Array.fromList [1, 1, 1], Array.fromList [1, 2, 0])) * 10 + !r,
      rank (Array.collate pairs (Array.fromList [(2, 0)], Array.fromList [(1, 9), (0, 0)])),
      rank (Array.collate (Array.collate Int.compare) (Array.fromList [a], Array.fromList [Array.fromList [1, 2, 4]]))) end|}
    );
    (* A join whose parameter nothing reads, passed a different
       reference on each path, one passed right after a call; a
       collection follows. *)
    ( "a reference passed to a dead join parameter",
      int,
      {|fun main () =
  let
    val a = ref 0
    val b = ref 1
    val g = fn () => ()
    val _ = if !a = 1 then a else (g (); b)
  in
    !(ref 3)
  end|}
    ) ]

(* Programs whose [main] must fault: a conversion to an integer of a NaN,
   an infinity or a value its rounding takes outside [int], faulting with
   [Overflow], its result used or not;
   a truncation to [int] that [U32.fromInt] refuses; and guards that
   always fault with [Unreachable], directly, through a nested decision
   whose every branch faults, and in a join body. *)
let faulting_programs : (string * string) list =
  [ ("floor of a NaN", "fun main () = Real.floor (Real.fromBits 0wx7FF8000000000001)");
    ("trunc of an infinity", "fun main () = F32.trunc (F32.fromBits 0wxFF800000)");
    ("ceil above int", "fun main () = Real.ceil (Real.fromBits 0wx41E0000000000000)");
    ("floor below int", "fun main () = Real.floor ~2147483648.5");
    ("round to a tie above int", "fun main () = Real.round 2147483647.5");
    ("f32 at 2^31", "fun main () = F32.trunc (F32.fromBits 0wx4F000000)");
    ("ceil of an f32 NaN", "fun main () = F32.ceil (F32.fromBits 0wxFFC00001)");
    ("round of an f32 above int", "fun main () = F32.round (F32.fromBits 0wx4F000000)");
    ("round of a NaN", "fun main () = Real.round (Real.fromBits 0wxFFF0000000000001)");
    ("trunc of a NaN", "fun main () = Real.trunc (Real.fromBits 0wx7FF8000000000000)");
    ("ceil of an infinity", "fun main () = Real.ceil (Real.fromBits 0wxFFF0000000000000)");
    ("floor of an f32 infinity", "fun main () = F32.floor (F32.fromBits 0wx7F800000)");
    ( "an unused conversion",
      "fun main () = let val _ = Real.trunc (Real.fromBits 0wx7FF0000000000000) in 1 end" );
    ("floor of a negative fraction to u32", "fun main () = (U32.fromInt (Real.floor ~0.75); 1)");
    ( "a guard that always faults",
      "fun main () = case true of _ if General.unreachable () => 1 | _ => 2" );
    ( "a guard whose every branch faults",
      "fun main () =\n\
      \  case 3 of\n\
      \    n if (case n of 0 => General.unreachable () | _ => General.unreachable ()) => 1\n\
      \  | _ => 2" );
    ( "a join body whose guard always faults",
      "fun main () =\n\
      \  let val r = ref 0\n\
      \      val x =\n\
      \        case !r of\n\
      \          0 => (case !r of k if General.unreachable () => k | k => k + 1)\n\
      \        | k => k\n\
      \  in x + 1 end" ) ]

(* Programs with function values: each form of making one (a fn, a fun,
   a constructor or an operator used as a value, a partial application)
   and of calling one (where it stands, through a value, directly as a
   known closure, in tail position), with closures capturing scalars,
   refs, two-word values and other closures, and closures kept in a ref
   and a list.  The two "built in place" programs call a value in tail
   position of a let-bound fun whose result the caller then adds to, so
   the call must stay a call followed by a jump, not a return from the
   host.  "a tail call through a
   value at depth" runs 20000 tail calls through a value, each after a
   direct one; were they not tail calls, their 40000 frames would exceed
   the runner's stack and the VM would stop with no verdict, which fails
   the run.  Its depth stays below what the runner's fuel cap lets one
   program spend.  The last two hold a call through a value whose type is
   over the limits of a call, which no value can have: the call never
   runs, and the program gives what the evaluator gives. *)
let function_value_programs : (string * Program_gen.ty * string) list =
  let tuple n ty = Program_gen.Tuple (List.init n (fun _ -> ty)) in
  (* A function named with an argument that writes, given to a loop beside an
     argument that reads: the write happens once, before the read, however
     often the loop applies the function. *)
  let written_once elements =
    Printf.sprintf
      {|fun add (a : int) (b : int) = a + b
fun add3 (a : int) (b : int) (c : int) = a * 3 - b * 2 + c
fun note (r : int ref, v : int) = (r := !r * 10 + v; !r)
fun total (f : int -> int, n : int, xs : int list) =
  let fun go (sum, []) = sum | go (sum, x :: rest) = go (sum + f x, rest) in go (n, xs) end
fun main () = let val r = ref 1 in
  (total (add (note (r, 2)), note (r, 3), %s)
   + total (add3 (note (r, 4)) (note (r, 5)), note (r, 6), %s), !r) end
|}
      elements elements
  in
  (* Functions that pass their parameter on to themselves: in tail position and
     not, from a nested function, from a fn, in an argument of such a call,
     beside another parameter passed on, exchanged or given a new fn, and in a
     function also called with a new fn in its own text.  Each is given two
     functions that hold values of one type and compute differently. *)
  let passed_on =
    {|datatype tree = Node of int * tree list
fun app (f : int -> unit) (x :: xs) = (f x; app f xs) | app _ [] = ()
fun sum (n, {f : int -> int, k : int}) = if n = 0 then k else f n + sum (n - 1, {k = k + n, f = f})
fun walk (f : int -> int) (Node (x, ts)) =
  let fun all [] = 0 | all (t :: ts) = walk f t * 2 + all ts in f x + all ts end
fun each (f : int -> unit) (Node (x, ts)) = (f x; List.app (fn t => each f t) ts)
fun deep (f : int -> int, n) = if n > 40 then n else deep (f, deep (f, f n) + 1)
fun pair (f : int -> int, g : int -> int, n) = if n = 0 then f 1 - g 1 else g n + pair (f, g, n - 1)
fun turn (f : int -> int, g : int -> int, n) = if n = 0 then f 1 else g n + 3 * turn (g, f, n - 1)
fun fold (f : int * int -> int, k : int -> int, n) =
  if n = 0 then k 1 else fold (f, fn x => k (f (n, x)), n - 1)
fun some (f : int -> int, n) =
  if n = 0 then f 0 else if n > 4 then some (f, n - 1) else some (fn x => f x * 2 + n, n - 1)
fun later (f : int -> int) = fn n => if n < 2 then f n else later f (n - 2) + f n
fun main () =
  let
    val r = ref 1 val j = !r + 1 val p = (!r + 4, 2.5)
    val t = Node (1, [Node (2, [Node (3, [])]), Node (4, [])])
    val a = fn x => x + 100
  in
    app (fn x => r := !r + x * j) [1, 2, 3];
    app (fn x => r := !r * 2 - x + #1 p) [4, 5];
    each (fn x => r := !r + x * x) t;
    each (fn x => r := !r - x * j) t;
    (!r,
     sum (4, {f = fn x => x * j, k = 5}) + sum (3, {k = j, f = fn x => x - #1 p}),
     walk (fn x => x * j) t * 1000 + walk (fn x => x + Real.trunc (#2 p * 4.0)) t,
     deep (fn x => x + j, 0) * 1000 + deep (fn x => x * 2 + #1 p, 1),
     pair (fn x => x * j, fn x => x - j, 3) * 1000 + pair (a, fn x => x + j, 2),
     turn (fn x => x * j, fn x => x - j, 3) * 1000 + turn (fn x => x + #1 p, a, 2),
     fold (fn (x, y) => x * j + y, fn x => x - 1, 3) * 1000 + some (fn x => x + j, 7),
     later (fn x => x * j) 5 * 1000 + later (fn x => x + #1 p) 4)
  end
|}
  in
  (* Polymorphic local values whose definitions use known functions or
     declare functions and values of their own, each instance settled
     where it stands: an alias, a fn calling a known function, a nested
     function, a nested polymorphic value, each used at int, bool, a
     tuple and real. *)
  [ ("a written argument of a function given, no element", tuple 2 int, written_once "[]");
    ( "parameters that functions pass on to themselves",
      tuple 8 int,
      passed_on );
    ( "a written argument of a function given, three elements",
      tuple 2 int, written_once "[1, 2, 3]" );
    (* Two arguments missing: applied in full, applied to one with the
       second stage stored and applied twice, and inside a loop that captures;
       a function that captures, and one that captures a given function. *)
    ( "functions given with two arguments missing",
      tuple 4 int,
      {|fun three (r : int ref) (a : int, b : int) (c : int) = (r := !r + 1; a * 100 + b * 10 + c + !r)
fun full (f : int * int -> int -> int) = f (1, 2) 3
fun kept (f : int * int -> int -> int) =
  let val g = ref (f (4, 5)) val h = !g in h 6 - h 7 * 2 end
fun times (f : int -> int, n) = let fun go i = if i = 0 then 0 else f i + go (i - 1) in go n end
fun both (f : int -> int, n) =
  let fun twice k i = f (f (i + k)) in times (twice n, n) end
fun main () = let val r = ref 0 in
  (full (three r), kept (three r), both (three r (7, 8), 3), !r) end
|} );
    (* What a code holds, all of one type: what the function captures, then
       its arguments; and a call that gives code in an argument given to the
       function of another. *)
    ( "functions given that hold several integers",
      tuple 3 int,
      {|fun ap (f : int -> int, n : int) = f n + f (n + 1)
fun add (a : int) (b : int) = a * 7 - b
fun nested (g : int -> int, m : int, y : int) =
  let fun h a b = g a * b + y in ap (h m, 5) end
fun sum (t : int) (acc : int, n : int) = if n = 0 then acc + t else ap (sum (t + 1), (n - 1) * 0 + n - 1)
and ap (f : int * int -> int, n : int) = f (n, n)
fun once (f : int -> int, n : int) = f n
fun main () = let val k = !(ref 3) in
  (nested (fn x => x - k * 2, k * 11, k * 13),
   once (add (once (add (k + 1), k * 5)), k),
   if k < 9 then sum k (1, 2) else 0) end
|} );
    ( "a function given whose missing argument is a region, and in a polymorphic value",
      tuple 3 int,
      {|datatype list = Nil | Cons of int * list
fun within (f : region -> int, n : int) = region r limit 64 in f r + n end
fun size (k : int) (r : region) = case Cons (k, Nil) at r of Cons (n, _) => n | Nil => 0
fun once (f : int -> int) = f 1
fun shift (a : int) (b : int) = a - b * 2
fun main () = let val k = !(ref 5) val keep = fn y => (once (shift k) + k, y) in
  (within (size k, 100), #1 (keep true), #1 (keep 3)) end
|} );
    ( "a fault in an argument given to a function before any use",
      int,
      {|fun add (a : int) (b : int) = a + b
fun none (f : int -> int, n : int) = if n > 9 then f n else n
fun main () = let val r = ref 0 in none (add (1 div !r), 1) end
|} );
    (* A loop's call through its function value whose result only a case
       on it reads, then a switch on [true] that builds a closure in the
       case it takes and passes the function value on in the case it
       never takes: the call's continuation is the closure's reservation,
       so its root map must not keep the function value the reservation's
       map drops. *)
    ( "a call before a switch on a constant that allocates",
      Program_gen.Integer I16,
      {|fun f (n : int, x : i16, g : u16 -> i16) : i16 =
  if n <= 0 then g 5 else f (n - 1, x, case g 1 of _ => if true then fn _ : u16 => x + 1 else g)
fun main () : i16 = f (3, 93, fn _ : u16 => 30)|} );
    (* A call, then a switch on a variable of a datatype of one
       constructor whose case binds no field and allocates: the switch's
       code is a jump that reads nothing of its subject, so the call's
       root map must not keep the subject the reservation's map drops.
       Once with a boxed payload, once with a function value as the
       whole payload. *)
    ( "a call before a switch reading nothing of a boxed one-constructor value",
      Program_gen.Integer I16,
      {|datatype box = Box of (u16 -> i16) * i16
fun f (n : int, x : i16, b : box) : i16 =
  if n <= 0 then (case b of Box (g, y) => g 5 + y)
  else f (n - 1, x, case (case b of Box (g, _) => g 1) of _ => (case b of Box _ => Box (fn _ : u16 => x + 1, 2)))
fun main () : i16 = f (3, 93, Box (fn _ : u16 => 30, 1))|} );
    ( "a call before a switch reading nothing of a one-constructor function value",
      Program_gen.Integer I16,
      {|datatype h = H of u16 -> i16
fun f (n : int, x : i16, h : h) : i16 =
  if n <= 0 then (case h of H g => g 5)
  else f (n - 1, x, case (case h of H g => g 1) of _ => (case h of H _ => H (fn _ : u16 => x + 1)))
fun main () : i16 = f (3, 93, H (fn _ : u16 => 30))|} );
    (* The same switch whose case reads a field: it reads its subject,
       which stays live across the call. *)
    ( "a call before a switch reading a field of a boxed one-constructor value",
      Program_gen.Integer I16,
      {|datatype box = Box of (u16 -> i16) * i16
fun f (n : int, x : i16, b : box) : i16 =
  if n <= 0 then (case b of Box (g, y) => g 5 + y)
  else f (n - 1, x, case (case b of Box (g, _) => g 1) of _ => (case b of Box (_, y) => Box (fn _ : u16 => x + y, 2)))
fun main () : i16 = f (3, 93, Box (fn _ : u16 => 30, 1))|} );
    (* The call allocates enough to collect while f's frame is suspended,
       and what f kept is used up without an instruction before the object
       made next: the case drops b's reference, and the option is dropped.
       The map at that object's reservation leaves the reference out, and
       keep, made after it, has to move and stay right. *)
    ( "a reference used up between a call that collects and an allocation",
      int,
      {|datatype w = W of int ref * int
fun churn (n : int, r : int ref) : int =
  if n = 0 then !r else let val t = ref (n + !r) in churn (n - 1, t) + !t - !t end
fun f (n : int, b : w) : int =
  let val keep = ref (n * 7)
      val c : w = case (case b of W (r, _) => churn (40, r)) of _ => (case b of W (_, y) => W (ref y, y + 2))
  in if n = 0 then (case c of W (r, y) => !r + y + !keep) else f (n - 1, c) + !keep end
fun g (n : int, r : int ref) : int =
  let val keep = ref (n * 5)
      val fresh : int ref = case churn (40, r) of _ => (let val _ = SOME r in ref n end)
  in if n = 0 then !fresh + !keep else g (n - 1, fresh) + !keep end
fun main () = f (30, W (ref 1, 2)) + g (30, ref 3)|} );
    ( "a polymorphic alias of a known function",
      int,
      "fun id x = x\nfun main () = let val f = id in f 1 end\n" );
    ( "a polymorphic fn calling a known function",
      int,
      "fun id x = x\nfun main () = let val f = fn x => id x in f 1 end\n" );
    ( "a polymorphic fn calling a Basis function",
      int,
      "fun main () = let val f = fn x => List.length [x] in f 1 end\n" );
    ( "a function nested in a polymorphic fn",
      Program_gen.Tuple [ int; Program_gen.Bool ],
      {|fun main () =
  let val f = fn x => let fun ret () = x in ret () end
  in (f 1, f true) end|} );
    ( "polymorphic aliases used at several widths",
      Program_gen.Tuple [ tuple 2 int; real; Program_gen.Tuple [ int; real ] ],
      {|fun id x = x
fun main () =
  let
    val f = id
    val g = f
    val h = fn x => id x
    val (a, b) = g (2, 3)
  in ((f 1, a + b), g 2.5, (h 4, h 1.5)) end|} );
    ( "values and functions nested in a polymorphic fn",
      Program_gen.Tuple [ int; Program_gen.Tuple [ real; real ]; int ],
      {|fun main () =
  let
    val f = fn x =>
      let
        val g = fn y => (x, y)
        fun ret () = x
        fun pair y = (y, ret ())
        val (_, q) = g 2.5
        val (_, p) = pair true
      in (ret (), q, p) end
    val (a, c, _) = f 1
    val ((_, b), _, _) = f (true, 3)
    val (r, _, _) = f 4.0
  in (a + b, (c, r), #3 (f 5)) end|} );
    ( "recursion, a loop, a closure and a partial application in a \
       polymorphic fn",
      Program_gen.Tuple
        [ int; Program_gen.Tuple [ Program_gen.Bool; int ]; real ],
      {|fun add (x : int) (y : int) = x + y
fun main () =
  let
    val f = fn x =>
      let
        fun count (n : int) = if n = 0 then x else count (n - 1)
        fun even (n : int) = if n = 0 then true else odd (n - 1)
        and odd (n : int) = if n = 0 then false else even (n - 1)
        val r = ref 0
        val _ = while !r < 3 do r := !r + 1
        fun keep () = x
        val inc = add (!r)
      in (count 2, (even 4, inc 1), keep) end
    val (a, (e, i), k) = f 7
    val (_, _, k2) = f 2.5
  in (a + i, (e, k ()), k2 ()) end|} );
    ( "a fn applied where it stands",
      int,
      "fun main () = (fn (x : int) => x * 3) 7\n" );
    ( "a closed fn bound at top level, called and passed",
      tuple 2 int,
      {|val inc = fn (x : int) => x + 1
fun app (f : int -> int, x : int) = f x
fun main () = (app (inc, 1) + inc 5, app (fn (y : int) => y * 4, 3))|} );
    ( "a closure capturing only a unit",
      int,
      {|fun main () = let val u = () val f = fn () => (u; 7) in f () end|} );
    ( "a partial application whose given argument is a unit",
      int,
      {|fun addOne () x = x + 1
fun main () = let val f = addOne () in f 3 end|} );
    ( "functions in a tuple constant, taken out and called",
      tuple 2 int,
      {|fun double (x : int) = x * 2
val ops = (fn (x : int) => x + 1, double, SOME)
fun main () =
  let val (inc, dbl, some) = ops
  in (inc 4 + dbl 5, case some 3 of SOME v => v | NONE => 0) end|} );
    ( "functions in a list constant",
      int,
      {|val fs = [fn (x : int) => x + 1, fn (x : int) => x * 3, fn (x : int) => x - 7]
fun sum (f :: rest) = f 10 + sum rest
  | sum [] = 0
fun main () = sum fs|} );
    ( "functions in a vector constant",
      tuple 2 int,
      {|val table = Vector.fromList [fn (x : int) => x + 1, fn (x : int) => x * x]
fun main () = (Vector.sub (table, 0) 5, Vector.sub (table, 1) 5)|} );
    ( "functions in constructor constants, a constructor among them",
      tuple 2 int,
      {|datatype shape = Scaled of (int -> int) * int | Plain of int
val s = Scaled (fn (x : int) => x * 10, 4)
val makers = [SOME, fn (_ : int) => NONE]
fun apply (Scaled (f, n)) = f n
  | apply (Plain n) = n
fun pick (m :: _) = (case m 7 of SOME v => v | NONE => 0)
  | pick [] = 0
fun main () = (apply s, pick makers)|} );
    ( "a polymorphic value of functions used at two types",
      tuple 2 int,
      {|fun pair x = (x, x)
val ids = (fn x => x, pair)
val idl = [fn x => x]
fun first y = case idl of f :: _ => f y | [] => y
fun main () =
  let val (a, b) = #2 ids 4
  in (#1 ids 3 + a + b + first 5, if #1 ids true andalso first true then 1 else 0) end|} );
    ( "a builder primitive held in a list",
      int,
      {|val makers = [Vector.fromList]
fun main () =
  case makers of
    m :: _ => Vector.length (m [4, 5, 6]) + Vector.sub (m [7], 0)
  | [] => 0|} );
    ( "operations held in a tuple constant",
      tuple 2 int,
      {|val ops : (int -> int) * (int * int -> bool) = (~, op <)
fun main () = (#1 ops 5, if #2 ops (1, 2) then 1 else 0)|} );
    ( "a list of one polymorphic fn used at two splits of the same layout",
      tuple 3 int,
      {|val swaps = [fn (x, y) => (y, x)]
fun main () =
  let
    val a = hd swaps ((1, 2), 3)
    val b = hd swaps (4, (5, 6))
  in (#1 a, #1 (#2 a), #1 (#1 b)) end|} );
    ( "a tuple of one polymorphic fun used at two splits of the same layout",
      tuple 2 int,
      {|fun swap (x, y) = (y, x)
val two = (swap, swap)
fun main () =
  let
    val a = #1 two ((1, 2), 3)
    val b = #2 two (4, (5, 6))
  in (#1 a, #1 (#1 b)) end|} );
    ( "a constant of functions used by two polymorphic local values",
      tuple 2 int,
      {|val swaps = [fn (x, y) => (y, x)]
fun main () =
  let
    val q = (swaps, 1)
    val p = (swaps, 2)
  in
    (#1 (hd (#1 p) (1, 2)), #1 (hd (#1 q) (3, 4)))
  end|} );
    ( "a constant closure captured by a nested fun",
      tuple 2 int,
      {|fun main () =
  let val f = fn (x : int) => x * 2
      fun g (y : int) = f y + f (y + 1)
  in (g 3, g 10) end|} );
    ( "a fn passed and called through",
      tuple 2 int,
      {|fun app (f : int -> int, x : int) = f x
fun main () =
  let val k = 3 in (app (fn x => x + k, 4), app (fn x => x * k, 5)) end|} );
    ( "a partial application of a two-argument fun",
      tuple 2 int,
      {|fun sub (a : int) (b : int) = a - b
fun app (f : int -> int) = f 2
fun main () = (app (sub 10), app (sub 1))|} );
    ( "a type constraint ends an application",
      tuple 3 int,
      {|fun sub (a : int) (b : int) = a - b
fun digits (a : int) (b : int) (c : int) = a * 100 + b * 10 + c
fun main () =
  ((sub 10 : int -> int) 2, (digits 1 2 : int -> int) 3,
   ((digits 4 : int -> int -> int) 5 : int -> int) 6)|} );
    ( "a type constraint ends an application of a polymorphic fun",
      tuple 2 int,
      {|fun pair x y = (x, y)
fun main () =
  let val (a, b) = (pair 1 : bool -> int * bool) true
  in (a, if b then 2 else 3) end|} );
    ( "a partial application of a three-argument fun",
      tuple 3 int,
      {|fun digits (a : int) (b : int) (c : int) = a * 100 + b * 10 + c
fun main () =
  let val g = digits 1 val h = g 2 in (h 3, g 4 5, digits 6 7 8) end|} );
    ( "a member of a recursive group as a value",
      tuple 2 int,
      {|fun app (f : int -> bool, x : int) = if f x then 1 else 0
fun main () =
  let
    fun even 0 = true | even n = odd (n - 1)
    and odd 0 = false | odd n = even (n - 1)
  in (app (even, 10), app (odd, 10)) end|} );
    ( "a fun used both ways",
      int,
      {|fun inc (x : int) = x + 1
fun app (f : int -> int) = f 1
fun main () = inc 2 + app inc * 10|} );
    ( "a known closure called directly in a loop",
      int,
      {|fun main () =
  let val k = 3
      val f = fn (x : int) => x * 2 + k
      fun loop (i : int, acc : int) =
        if i = 0 then acc else loop (i - 1, f acc mod 1000)
  in loop (1000, 0) + loop (7, 1) end|} );
    ( "a tail call through a value at depth",
      int,
      {|fun down (n : int) : int = if n = 0 then 7 else apply (down, n - 1)
and apply (f : int -> int, x : int) = f x
fun main () = down 20000|} );
    ( "nested closures capturing closures",
      tuple 2 int,
      {|fun main () =
  let val k = 2
      val f = fn (x : int) => x * k
      val g = fn (y : int) => f y + f (y + 1)
      val h = fn (z : int) => g z * 100 + f z
      fun app (h : int -> int) = h 3
  in (app g, app h) end|} );
    ( "a constructor and op + as values",
      tuple 2 int,
      {|fun app (f : int -> int option, x : int) = f x
fun combine (f : int * int -> int, a : int, b : int) = f (a, b)
fun main () =
  ( (case app (SOME, 3) of SOME n => n | NONE => 0),
    combine (op +, 2, 5) + combine (op *, 3, 4) )|} );
    ( "List.map and List.foldl over a fn",
      int,
      {|fun main () =
  let val k = 1
  in List.foldl (fn (x, acc) => acc * 10 + x) 0
       (List.map (fn x => x + k) [1, 2, 3]) end|} );
    ( "closures over a ref, a two-word value and an int",
      tuple 3 int,
      {|fun twice (f : unit -> unit) = (f (); f ())
fun app (f : int -> real) = f 2
fun main () =
  let val r = ref 5
      val d = 2.5
      val k = 4
      val bump = fn () => r := !r + k
  in twice bump;
     (!r, Real.trunc (app (fn x => d * Real.fromInt (x + k))), k) end|} );
    ( "a value call in tail position of a function built in place",
      int,
      {|fun main () =
  let fun go (i, f) = if i = 0 then f i else go (i - 1, f)
  in go (3, fn x => x + 5) + 1 end|} );
    ( "a known closure called in tail position of a function built in place",
      int,
      {|fun main () =
  let val k = 5
      val f = fn (x : int) => x + k
      fun go (i : int) = if i = 0 then f i else go (i - 1)
  in go 3 + 1 end|} );
    ( "closures kept in a ref and in a list, called later",
      int,
      {|fun main () =
  let val k = 3
      val r = ref (fn (x : int) => x + k)
      val fs = [fn (x : int) => x * k, fn x => x - k, !r]
  in
    r := (fn x => x * 100 + k);
    List.foldl (fn (f, acc) => acc * 10 + f 4) 0 fs + (!r) 2
  end|} );
    (* Functions that only build a closure: a full application calls a
       clone of the closure's code, a partial one or a use as a value
       builds the closure; "applied fully at depth" recurses 5000 times
       through one, in tail position. *)
    ( "curried fns applied fully, partially and as values",
      tuple 8 int,
      {|fun sub (a : int) = fn (b : int) => a - b
fun digits (a : int) = fn (b : int) => fn (c : int) => a * 100 + b * 10 + c
val scale = fn (k : int) => fn (x : int) => k * x - 1
fun app (f : int -> int) = f 2
fun main () =
  let val s = sub 10 val p = digits 1 2 in
    (sub 10 3, digits 4 5 6, scale 3 7, app (sub 1), s 4 + s 5, p 7,
     app (digits 8 9), app (scale 5))
  end|} );
    ( "a curried fn applied fully at depth",
      int,
      {|fun sum (n : int) = fn (acc : int) => if n = 0 then acc else sum (n - 1) (acc + n)
fun main () = sum 5000 0|} );
    ( "a nested curried fn over captures, a real and a known closure",
      tuple 3 int,
      {|fun main () =
  let val k = 7
      val f = fn (x : int) => x * 2 + k
      fun mix (a : int) = fn (d : real) => fn (b : int) => a - b + k + Real.trunc d
      fun twice (a : int) = fn (b : int) => f (f (a - b))
  in (mix 1 2.5 30, let val m = mix 2 in m 1.5 4 + m 0.5 5 end, twice 1 2 + twice 9 4) end|} );
    (* A closure of no captures reads no slot: its creation's B, kept at
       zero, is no read.  Here slot 0 of the outer fn's frame holds that
       fn's own closure, dead and so outside the root map when the
       reservation before the creation collects. *)
    ( "a fn returning a fn of no captures, applied curried",
      int,
      "fun main () = (fn (_ : int) => fn (y : int) => y + 1) 0 4\n" );
    ( "a top-level fn with guarded rules, called and passed",
      tuple 3 int,
      {|val sign = fn (x : int) if x > 0 => 1 | x if x < 0 => ~1 | _ => 0
fun app (h : int -> int, x : int) = h x
fun main () = (sign 5, sign (~3), app (sign, 0))|} );
    ( "a top-level fn called, aliased and passed",
      tuple 3 int,
      {|val f = fn (x : int) => x + 1
val g = f
fun app (h : int -> int, x : int) = h x
fun main () = (f 2, g 10, app (g, 20))|} );
    ( "a polymorphic top-level fn of several rules at two types",
      tuple 2 int,
      {|val first = fn ([], d) => d | (x :: _, _) => x
fun main () = (first ([3, 4], 0), if first ([], true) then 1 else 2)|} );
    ( "a top-level alias of a constructor applied and passed",
      int,
      {|val some = SOME
fun get (NONE, d) = d | get (SOME x, _) = x
fun main () = get (some 5, 0) + get (Option.map (fn x => x * 2) (some 4), 0)
  + List.foldl (fn (x, a) => get (x, 0) + a) 0 (List.map some [1, 2])|} );
    ( "top-level fns beside a value of one val, and in a local",
      int,
      {|val n = 4 and f = fn (x : int) => x * 10
local val h = fn (y : int) => y + n in val g = fn (z : int) => h z + f z end
fun main () = g 2 + f n|} );
    ( "a constructor alias of a datatype declared in its definition",
      int,
      {|val mk = let datatype t = A of int | B in A end
fun main () = (mk 1; mk 2; 7)|} );
    ( "a top-level fn reading a top-level vector",
      int,
      {|val table = Vector.fromList [10, 20, 30]
val get = fn i => Vector.sub (table, i)
fun main () = get 0 + get 2 * 100|} );
    ( "a builder applied through a function value",
      int,
      {|fun apply (f, xs : int list) : int vector = f xs
fun main () = let val v = apply (Vector.fromList, [7, 8, 9]) in Vector.sub (v, 2) + Vector.length v end|} );
    ( "a builder passed to a function that never applies it",
      int,
      {|fun ignore (f : int list -> int vector) = 5
fun main () = ignore Vector.fromList|} );
    ( "a call through a value over the argument words of a call",
      int,
      {|fun main () = case NONE of NONE => 0 | SOME f => f (0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12)|} );
    ( "a call through a value over the result words of a call",
      int,
      {|type wide = int * int * int * int * int * int * int * int * int * int * int * int * int
fun pick (g : (unit -> wide) option) = case g of NONE => 1 | SOME f => #13 (f ())
fun main () = pick NONE|} ) ]

(* Programs that put the collector under load, each read back through
   scalars: a graph kept live across collections, and churn, many
   short-lived lists, vectors, arrays, refs and closures made and dropped
   in a loop while little stays live.  Only the runner's checked run
   collects, at every reservation: the other runs' heap holds all they
   allocate; both stay well within the checked run's fuel cap, past which
   it gives no verdict. *)
let stress_programs : (string * Program_gen.ty * string) list =
  let int = Program_gen.Integer I32 in
  [ (* Fields read after a call that collects: of an object nothing else
       reads after it, and of one that lives across it. *)
    ( "fields read after a collection",
      int,
      {|datatype t = E | T of int ref * int * t
fun churn (n : int, r) = if n = 0 then !r else churn (n - 1, ref (!r + 1))
fun size t = case t of E => 0 | T (_, _, u) => 1 + size u
fun gone t = case t of E => 0 | T (r, k, u) => churn (20, ref 0) + k + !r + size u
fun kept (t, b) =
  case t of
    E => 0
  | T (r, k, u) =>
      let val n = churn (20, ref 0) in if b then n + k else n + size t + !r end
fun main () =
  gone (T (ref 3, 100, T (ref 0, 0, E))) + 1000 * kept (T (ref 3, 100, E), true)
  + 1000000 * kept (T (ref 3, 100, E), false)|} );
    (* A tree kept in a local, an array, a list of closures and a ref
       while garbage drives collections; the fn given to List.foldl
       captures nothing, and is made where slot 0 of main holds a dead
       reference. *)
    ( "a retained graph",
      Program_gen.Tuple (List.init 7 (fun _ -> int)),
      {|datatype t = Leaf | Node of t * int * t
fun build (d : int, k : int) =
  if d = 0 then Leaf else Node (build (d - 1, 2 * k), k, build (d - 1, 2 * k + 1))
fun total (s : t) = case s of Leaf => 0 | Node (l, k, r) => total l + k + total r
fun count (s : t) = case s of Leaf => 0 | Node (l, _, r) => count l + 1 + count r
fun garbage (n : int, acc : int) =
  if n = 0 then acc else garbage (n - 1, acc + List.length [n, n, n])
fun main () =
  let
    val s = build (8, 1)
    val cells = Array.array (8, Leaf)
    val () = Array.update (cells, 3, s)
    val fs = [fn (x : int) => x + count s, fn (x : int) => x * 2]
    val g = garbage (500, 0)
    val r = ref (build (5, 1))
    val () = r := Node (!r, 99, Array.sub (cells, 3))
    val h = garbage (500, 0)
  in
    (total s, count s, total (Array.sub (cells, 3)), count (!r), total (!r), g + h,
     List.foldl (fn (f, acc) => acc + f 1) 0 fs)
  end|} );
    ( "churn",
      Tuple [ int; int ],
      {|datatype t = Leaf | Node of t * int * t
fun churn (n : int, acc : int) =
  if n = 0 then acc
  else
    let
      val xs = [n, n + 1, n + 2, n + 3]
      val v = Vector.fromList xs
      val a = Array.array (4, n)
      val r = ref (Node (Leaf, n, Leaf))
      val f = fn (k : int) => k + Vector.sub (v, 2) + Array.sub (a, 3)
      val m = case !r of Node (_, m, _) => m | Leaf => 0
    in
      churn (n - 1, acc + List.length xs + f 1 + m)
    end
fun main () = (churn (1000, 0), churn (10, 7))|} ) ]

(* Programs built on opaque signatures: abstract types, one taking a
   parameter, used at several instances and through a constructor a value
   specification exports; and [eqtype]s, over an integer, a nullary enum
   and another [eqtype], compared by the client. *)
let signature_programs : (string * Program_gen.ty * string) list =
  [ ( "abstract types",
      int,
      {|signature STACK =
sig
  type 'a stack
  val Empty : 'a stack
  val Push : 'a * 'a stack -> 'a stack
  val size : 'a stack -> int
end
structure Stack :> STACK =
struct
  datatype 'a stack = Empty | Push of 'a * 'a stack
  fun size Empty = 0
    | size (Push (_, rest)) = 1 + size rest
end
structure Tally :> sig
  type t
  val zero : t
  val add : t * int -> t
  val total : t -> int
end =
struct
  type t = int * int
  val zero = (0, 0)
  fun add ((sum, count), n) = (sum + n, count + 1)
  fun total (sum, count) = sum * 100 + count
end
fun main () =
  Stack.size (Stack.Push (true, Stack.Push (false, Stack.Empty)))
  + 10 * Stack.size (Stack.Push (7, Stack.Empty))
  + 1000 * Tally.total (Tally.add (Tally.add (Tally.zero, 3), 4))|} );
    ( "equality types",
      int,
      {|datatype color = Red | Green
structure Pin :> sig eqtype pin val led : pin val button : pin
  val next : pin -> pin end =
struct
  type pin = int
  val led = 13
  val button = 2
  fun next p = p + 1
end
structure Status :> sig eqtype t val ok : t val failed : t end =
struct type t = color val ok = Red val failed = Green end
structure Code :> sig eqtype t val of_status : Status.t -> t end =
struct type t = Status.t fun of_status s = s end
fun main () =
  (if Pin.next Pin.button = Pin.led then 1 else 0)
  + (if Pin.next (Pin.next Pin.button) <> Pin.led then 10 else 0)
  + (if Status.ok = Status.failed then 100 else 200)
  + (if Code.of_status Status.ok = Code.of_status Status.ok then 1000
     else 0)|} );
    ( "nested structures and transparent ascription",
      int,
      {|signature COUNTER =
sig
  type t
  val start : t
  val step : t -> t
  val read : t -> int
end
structure Meter : sig
  structure Count : COUNTER
  structure Scale : sig val factor : int end
  val reading : Count.t -> int
end =
struct
  structure Count =
  struct
    type t = int * int
    val start = (0, 1)
    fun step (n, k) = (n + k, k + 1)
    fun read (n, _) = n
  end
  structure Scale = struct val factor = 3 val hidden = 99 end
  fun reading c = Scale.factor * Count.read c
end
structure Sealed :> COUNTER = Meter.Count
fun main () =
  let val c = Meter.Count.step (Meter.Count.step Meter.Count.start) in
    Meter.reading c + 100 * #2 c
    + 10000 * Sealed.read (Sealed.step Sealed.start)
  end|} );
    ( "datatype specifications and include",
      int,
      {|signature SHAPE =
sig
  datatype shape = Dot | Box of int * int | Group of shape list
end
structure Shapes :> sig
  include SHAPE
  type size
  val area : shape -> size
  val toInt : size -> int
end =
struct
  datatype shape = Dot | Box of int * int | Group of shape list
  type size = int
  fun area Dot = 1
    | area (Box (w, h)) = w * h
    | area (Group shapes) = List.foldl (fn (s, n) => area s + n) 0 shapes
  fun toInt n = n
end
fun count Shapes.Dot = 1
  | count (Shapes.Box _) = 10
  | count (Shapes.Group shapes) = List.foldl (fn (s, n) => count s + n) 0 shapes
fun main () =
  let val g = Shapes.Group [Shapes.Dot, Shapes.Box (2, 3), Shapes.Group [Shapes.Dot]] in
    Shapes.toInt (Shapes.area g) + 1000 * count g
  end|} );
    ( "an error datatype sealed twice, two structures down",
      int,
      {|signature ERROR = sig datatype error = Short | Bad of int | Late of int * int end
structure Link :> sig
  structure Frame : sig
    structure Error : ERROR
    type t
    val size : t -> int
  end
  val read : int -> (Frame.t, Frame.Error.error) result
end =
struct
  structure Frame =
  struct
    structure Error :> ERROR =
      struct datatype error = Late of int * int | Short | Bad of int end
    type t = int * int
    fun size (from, upto) = upto - from
  end
  fun read n =
    if n < 0 then Err (Frame.Error.Bad n)
    else if n < 10 then Err Frame.Error.Short
    else if n > 100 then Err (Frame.Error.Late (n, n - 100))
    else Ok (1, n)
end
structure Open : sig structure Error : ERROR end = Link.Frame
fun code r = case r of
    Ok frame => Link.Frame.size frame
  | Err Open.Error.Short => 1000
  | Err (Open.Error.Bad n) => 10000 * n
  | Err (Open.Error.Late (n, over)) => n * over
fun main () =
  code (Link.read 42) + code (Link.read 3) + code (Link.read ~2)
  + code (Link.read 107)|} );
    ( "a sealed datatype's parameters permuted by an abstract type",
      int,
      {|structure Either :> sig
  datatype ('a, 'b) t = L of 'a | R of 'b
end = struct datatype ('a, 'b) t = R of 'b | L of 'a end
structure Swapped :> sig
  type ('x, 'y) u
  val make : 'x -> ('x, 'y) u
  val get : (int, int) u -> int
end =
struct
  type ('x, 'y) u = ('y, 'x) Either.t
  fun make x = Either.R x
  fun get (Either.L a) = 1000 + a
    | get (Either.R b) = b
end
signature WRAPPED =
sig
  datatype 'a w = W of ('a, int) Swapped.u * ('a, 'a) Either.t
end
structure Once :> WRAPPED =
struct datatype 'a w = W of ('a, int) Swapped.u * ('a, 'a) Either.t end
structure Twice :> WRAPPED = Once
fun f (Twice.W (u, Either.L n)) = Swapped.get u + n
  | f (Twice.W (u, Either.R n)) = Swapped.get u * n
fun main () =
  f (Twice.W (Swapped.make 3, Either.R 5))
  + f (Twice.W (Swapped.make 3, Either.L 5))|} );
    ( "two sealed structures share an error datatype by replication",
      int,
      {|structure Error :> sig
  datatype 'a error = Short | Bad of 'a | Late of int * 'a
end =
struct
  datatype 'a error = Short | Bad of 'a | Late of int * 'a
end
structure Header :> sig
  datatype error = datatype Error.error
  val read : int -> (int, int error) result
end =
struct
  datatype error = datatype Error.error
  fun read n = if n < 0 then Err (Bad n) else if n = 0 then Err Short else Ok n
end
structure Body :> sig
  datatype failure = datatype Header.error
  type t
  val read : int -> (t, int failure) result
  val size : t -> int
end =
struct
  datatype failure = datatype Header.error
  type t = int * int
  fun read n =
    case Header.read n of
      Err e => Err e
    | Ok m => if m > 100 then Err (Late (m, m - 100)) else Ok (m, m + 1)
  fun size (a, b) = a * b
end
fun code Header.Short = 1
  | code (Body.Bad n) = n * 2
  | code (Error.Late (m, by)) = m + by
fun run n = case Body.read n of Ok t => Body.size t | Err e => code e
fun local_name n =
  let datatype e = datatype Body.failure
      fun f x = if x > 3 then Short else Bad x
  in code (f n) end
fun main () =
  run ~4 + run 0 + run 7 + run 130 + local_name 2 + local_name 9
  + (case Header.read ~1 of Ok n => n | Err e => code e)|} ) ]

(* Programs with chains of the combinators of Option and Result: [fn]s
   that the expanded bodies only apply, a [fun] passed by name, a [fn]
   bound to a name and passed twice, the default of [Option.withDefault]
   a function, a partial application of a combinator, effects in the
   order the source gives, and each [NONE] and [Err] path. *)
let combinator_programs : (string * Program_gen.ty * string) list =
  let tuple n ty = Program_gen.Tuple (List.init n (fun _ -> ty)) in
  [ ( "an Option chain of bind, map and withDefault",
      int,
      {|fun half (x : int) = if x mod 2 = 0 then SOME (x div 2) else NONE
fun main () =
  let val k = 3 in
    Option.withDefault 0
      (Option.map (fn x => x * k)
         (Option.bind half (Option.bind (fn x => SOME (x + k)) (SOME 5))))
  end|} );
    ( "Option.app and the NONE paths",
      tuple 2 int,
      {|fun main () =
  let val r = ref 0
      val k = 7
  in Option.app (fn x => r := !r + x + k) (SOME 1);
     Option.app (fn x => r := !r + 1000) NONE;
     (!r + valOf (SOME 2) + getOpt (NONE, 3),
      Option.withDefault (~1) (Option.map (fn x => x + k) NONE))
  end|} );
    ( "a Result chain through an Err",
      tuple 3 int,
      {|fun check (x : int) = if x < 0 then Err x else Ok (x * 2)
fun main () =
  let val k = 10
      val a = Result.bind check (Result.map (fn x => x - k) (Ok 4 : (int, int) result))
      val b = Result.mapErr (fn e => e * k) a
      val c = Result.bind (fn x => Ok (x + k)) (Ok 1 : (int, int) result)
  in (Result.withDefault 0 b + (case b of Err e => e | Ok _ => 0),
      Result.withDefault 0 c,
      if Result.isOk c then 1 else 0)
  end|} );
    ( "a default that is a function, and a fn passed twice",
      int,
      {|fun main () =
  let val k = 5
      val g = fn x => x + k
  in (Option.withDefault (fn () => k) NONE) ()
     + Option.withDefault 0 (Option.map g (SOME 1))
     + Option.withDefault 0 (Option.map g NONE)
  end|} );
    ( "Result.app over fromOption, and toOption",
      int,
      {|fun main () =
  let val r = ref 1
      val k = 4
  in Result.app (fn x => r := !r * x + k) (Result.fromOption 0 (SOME 3));
     Result.app (fn x => r := 0) (Result.fromOption 9 NONE);
     !r + Option.withDefault 100
            (Result.toOption (Result.fromOption 2 NONE : (int, int) result))
  end|} );
    ( "a combinator partially applied",
      int,
      {|fun main () =
  let val k = 2
      val inc = Option.map (fn x => x + k)
  in Option.withDefault 0 (inc (SOME 1)) + Option.withDefault 0 (inc NONE) end|} );
  ]

(* Programs that use regions: a block, [at] on a constructor, a ref and a
   [fn], region parameters (tupled, curried, passed on and in a tail call of
   a function that takes one), a known closure taking a region, nested
   blocks, a [while] whose body places in its function's region, a block
   entered once per iteration of a loop, a
   call at the end of a block's body, which is no tail call since the block
   leaves its region after it, a guard that opens a region (copied where
   the match tries it), and a polymorphic function placing a boxed
   instance.  Each region's limit holds what its block places. *)
let region_limit_text limit =
  Printf.sprintf
    "fun f (n : int) =\n\
    \  region r limit %d in\n\
    \    let val c = ref 0 in\n\
    \      while !c < n do (ref 1 at r; c := !c + 1);\n\
    \      !c\n\
    \    end\n\
    \  end\n\
     fun main () = f 100\n"
    limit

let region_programs : (string * Program_gen.ty * string) list =
  let int = Program_gen.Integer I32 in
  let list =
    "datatype l = Nil | Cons of int * l\n\
     fun sum l = case l of Cons (a, t) => a + sum t | Nil => 0\n"
  in
  [
    ( "a region block",
      int,
      "fun f (x : int) = region r limit 64 in \
       let val c = ref x at r in !c + 1 end end\n\
       fun main () = f 41" );
    (* A generated shape: a [fn] placed in a region reads the heap list it
       captures, in a recursive call's argument. *)
    ( "a placed fn reading a captured heap list",
      int,
      "fun f (n : int, xs : u16 list) : int =\n\
      \  if n <= 0 then 0\n\
      \  else\n\
      \    let val r = f (n - 1, region q limit 1024 in\n\
      \      let val g =\n\
      \        (fn b : bool => case xs of [] => b | _ :: _ => not b) at q\n\
      \      in if g true then [] else xs end\n\
      \    end)\n\
      \    in r + 1 end\n\
       fun main () = f (3, [81 : u16, 65534 : u16])" );
    (* A generated shape: a constructor whose payload holds two 64-bit
       scalars, placed in a region and read back. *)
    ( "a wide-payload constructor placed in a region",
      int,
      "datatype d = A | B of i64 * real * int\n\
       fun f (x : i64) : int = region q limit 1024 in\n\
      \  let val v = B (x, 2.5, 7) at q in\n\
      \    case v of\n\
      \      A => 0\n\
      \    | B (y, _, k) => k + (if y > (40 : i64) then 1 else 0)\n\
      \  end\n\
       end\n\
       fun main () = f 41" );
    ( "a constructor placed in a region",
      int,
      list
      ^ "fun f (x : int) = region r limit 64 in \
         sum (Cons (x, Cons (x + 1, Nil) at r) at r) end\n\
         fun main () = f 20" );
    ( "a region block giving a heap list",
      int,
      list
      ^ "fun f (x : int) =\n\
         let val l = region r limit 64 in (ref x at r; Cons (x, Nil)) end\n\
         in sum l end\n\
         fun main () = f 7" );
    ( "a region block giving a call's heap result",
      int,
      list
      ^ "fun mk n = Cons (n, Cons (n + 1, Nil))\n\
         fun f (x : int) =\n\
         let val l = region r limit 64 in (ref x at r; mk x) end\n\
         in sum l end\n\
         fun main () = f 7" );
    ( "a region block giving a heap ref",
      int,
      "fun f (x : int) =\n\
       let val c = region r limit 64 in (ref x at r; ref (x + 1)) end\n\
       in !c end\n\
       fun main () = f 7" );
    ( "a fn placed in a region",
      int,
      "fun f (x : int) = region r limit 64 in \
       let val g = (fn y => y + x) at r in g 2 end end\n\
       fun main () = f 40" );
    ( "region parameters",
      int,
      list
      ^ "fun mk (r : region, n) = Cons (n, Cons (n, Nil) at r) at r\n\
         fun copy r x = Cons (x, Cons (x + 1, Nil) at r) at r\n\
         fun twice (r : region, n) = sum (mk (r, n)) + sum (copy r n)\n\
         fun count (r : region, n, acc) = if n = 0 then acc else \
         (ref n at r; count (r, n - 1, acc + n))\n\
         fun f (x : int) = \
         region r limit 256 in twice (r, x) + count (r, 5, 0) end\n\
         fun main () = f 10" );
    ( "a known closure taking a region",
      int,
      "fun f (x : int) =\n\
      \  region r limit 64 in \
       let val g = fn (q : region) => !(ref x at q) + 1 in g r end end\n\
       fun main () = f 41" );
    ( "nested region blocks",
      int,
      "fun f (x : int) =\n\
      \  region a limit 64 in\n\
      \    let val p = ref x at a in\n\
      \      region b limit 64 in \
       let val q = ref (!p + 1) at b in !q + !p end end\n\
      \    end\n\
      \  end\n\
       fun main () = f 10" );
    ( "a while placing in its function's region",
      int,
      "fun f (x : int) =\n\
      \  region r limit 128 in\n\
      \    let val c = ref 0 in\n\
      \      while !c < x do (ref 1 at r; c := !c + 1);\n\
      \      while !c > x do c := !c - 1;\n\
      \      !c\n\
      \    end\n\
      \  end\n\
       fun main () = f 3" );
    ( "a region block in a loop",
      int,
      "fun loop (n, acc) = if n = 0 then acc else \
       loop (n - 1, acc + region r limit 16 in !(ref n at r) end)\n\
       fun main () = loop (1000, 0)" );
    ( "a call at the end of a region block",
      int,
      "fun g (x : int) = x + 1\n\
       fun f (x : int) = region r limit 64 in (ref x at r; g x) end\n\
       fun main () = f 1 + f 2" );
    ( "a guard that opens a region",
      int,
      "fun f (x : int) =\n\
      \  case x of\n\
      \    0 if (region r limit 64 in !(ref 1 at r) = 1 end) => 1\n\
      \  | 1 if (region r limit 64 in !(ref 2 at r) = 3 end) => 2\n\
      \  | _ => 3\n\
       fun main () = f 0 * 10 + f 1" );
    ( "a polymorphic function placing a boxed instance",
      int,
      "datatype 'a box = Box of 'a | Empty\n\
       fun f x = region r limit 64 in (Box x at r; 0) end\n\
       fun main () = f (1, 2, 3, 4, 5, 6, 7, 8) + 1" );
    ("a region limit its block fits", int, region_limit_text 4096);
    ( "an array in a region",
      int,
      "fun f (n : int) =\n\
      \  region r limit 256 in\n\
      \    let val a = Array.newIn (r, n, 7) in\n\
      \      Array.update (a, 0, 1);\n\
      \      Array.sub (a, 0) + Array.sub (a, n - 1) * 10 + Array.length a * 100\n\
      \    end\n\
      \  end\n\
       fun main () = f 5" );
    ( "an empty array in a region",
      int,
      "fun f (n : int) = region r limit 64 in \
       Array.length (Array.newIn (r, n, 1)) end\n\
       fun main () = f 0" );
    ( "an array of a boxed element in a region",
      int,
      list
      ^ "fun f (n : int) = region r limit 256 in \
         let val a = Array.newIn (r, n, Cons (n, Nil)) in sum (Array.sub (a, n - 1)) end end\n\
         fun main () = f 3" );
    ( "a checked array that fits its region",
      int,
      "fun f (n : int) =\n\
      \  region r limit 256 in\n\
      \    case Array.tryNewIn (r, n, 2) of\n\
      \      SOME a => Array.sub (a, n - 1) + Array.length a\n\
      \    | NONE => 0\n\
      \  end\n\
       fun main () = f 9" );
    ( "arrays in nested regions",
      int,
      "fun f (n : int) =\n\
      \  region a limit 128 in\n\
      \    let val p = Array.newIn (a, n, 3) in\n\
      \      region b limit 128 in\n\
      \        let val q = Array.newIn (b, n + 1, Array.sub (p, 0)) in\n\
      \          Array.length q * 10 + Array.sub (q, n)\n\
      \        end\n\
      \      end + Array.length p\n\
      \    end\n\
      \  end\n\
       fun main () = f 4" );
( "an array of a negative length in a region",
  int,
  "fun f (n : int) = region r limit 64 in \
   Array.length (Array.newIn (r, n, 1)) end\n\
   fun main () = f ~1" );
( "a checked array of a negative length",
  int,
  "fun f (n : int) = region r limit 64 in \
   case Array.tryNewIn (r, n, 1) of SOME a => Array.length a | NONE => 7 end\n\
   fun main () = f ~1" );
( "an array in a region opened by a guard",
  int,
  "fun f (x : int) =\n\
  \  case x of\n\
  \    0 if (region r limit 64 in Array.length (Array.newIn (r, 2, x)) = 2 end) => 1\n\
  \  | _ => 3\n\
   fun main () = f 0 * 10 + f 1" );
    ( "an array passed with its region",
      int,
      "fun fill (r : region, n) = Array.newIn (r, n, n)\n\
       fun f (n : int) = region r limit 128 in \
       let val a = fill (r, n) in Array.sub (a, 0) + Array.length a end end\n\
       fun main () = f 6" );
    ( "a vector tabulated in a region",
      int,
      "fun f (n : int) =\n\
      \  region r limit 256 in\n\
      \    let\n\
      \      val c = ref 0\n\
      \      val v = Vector.tabulateIn (r, n, fn i => (c := !c * 10 + i + 1; !c))\n\
      \    in\n\
      \      Vector.sub (v, n - 1) + Vector.length v * 100000\n\
      \    end\n\
      \  end\n\
       fun main () = f 4" );
    ( "a vector from a list in a region",
      int,
      "fun f (n : int) = region r limit 256 in \
       let val v = Vector.fromListIn (r, [n, n + 1, n + 2]) in \
       Vector.foldl (fn (x, acc) => acc * 10 + x) 0 v end end\n\
       fun main () = f 3" );
    ( "empty vectors in a region",
      int,
      "fun f (n : int) = region r limit 64 in \
       Vector.length (Vector.tabulateIn (r, n, fn i => i)) \
       + Vector.length (Vector.fromListIn (r, [] : int list)) end\n\
       fun main () = f 0" );
    ( "a vector from a list of data in its region",
      int,
      "fun f (n : int) = region r limit 256 in \
       let val l = (n :: (n + 5) :: []) at r in Vector.sub (Vector.fromListIn (r, l), 1) end end\n\
       fun main () = f 2" );
    ( "a vector of boxed elements in a region",
      int,
      list
      ^ "fun f (n : int) = region r limit 256 in \
         let val v = Vector.tabulateIn (r, n, fn i => Cons (i, Cons (n, Nil))) in \
         Vector.foldl (fn (l, acc) => acc + sum l) 0 v end end\n\
         fun main () = f 3" );
    ( "vectors in nested regions",
      int,
      "fun f (n : int) =\n\
      \  region a limit 128 in\n\
      \    let val p = Vector.tabulateIn (a, n, fn i => i * 2) in\n\
      \      region b limit 128 in\n\
      \        let val q = Vector.fromListIn (b, [Vector.sub (p, n - 1), Vector.length p]) in\n\
      \          Vector.sub (q, 0) * 10 + Vector.sub (q, 1)\n\
      \        end\n\
      \      end + Vector.sub (p, 1)\n\
      \    end\n\
      \  end\n\
       fun main () = f 4" );
    ( "a callback that builds a vector in a region of its own",
      int,
      list
      ^ "fun inner (i : int) = region q limit 256 in \
         Vector.foldl (fn (l, acc) => acc + sum l) 0 \
         (Vector.tabulateIn (q, i + 1, fn j => Cons (j, Nil))) end\n\
         fun f (n : int) = region r limit 256 in \
         let val v = Vector.tabulateIn (r, n, inner) in \
         Vector.foldl (fn (x, acc) => acc * 10 + x) 0 v end end\n\
         fun main () = f 4" );
    ( "a vector built with its region passed",
      int,
      "fun build (r : region, n) = Vector.tabulateIn (r, n, fn i => i + n)\n\
       fun f (n : int) = region r limit 128 in \
       let val v = build (r, n) in Vector.sub (v, 0) + Vector.length v end end\n\
       fun main () = f 6" );
    ( "a heap vector built in a region block leaves it",
      int,
      "fun f (n : int) =\n\
      \  let val v = region r limit 64 in (ref n at r; Vector.fromList [n, n + 1]) end\n\
      \  in Vector.sub (v, 1) end\n\
       fun main () = f 8" );
    ( "a vector of a negative length in a region",
      int,
      "fun f (n : int) = region r limit 64 in \
       Vector.length (Vector.tabulateIn (r, n, fn i => i)) end\n\
       fun main () = f ~1" );
    (* Its low 16 bits are the 16 bytes [region_room]'s ref faults at. *)
    ("a region limit above 65535 bytes", int, region_limit_text 65552);
    ( "a region limit from a local value",
      int,
      "fun f (n : int) =\n\
      \  let val room = n * 64 in\n\
      \    region r limit room in Array.length (Array.newIn (r, n, 1)) end\n\
      \  end\n\
       fun main () = f 8\n" );
    ( "a region limit from an argument",
      int,
      "fun f (n : int) = region r limit n in Array.length (Array.newIn (r, 4, 1)) end\n\
       fun main () = f 4096\n" );
    (* Each entry evaluates the limit once, before the body: two entries
       give 1212, where a limit evaluated once for the function gives 122. *)
    ( "a region limit with an effect, once per entry",
      int,
      "fun f (n : int) =\n\
      \  let val trace = ref 0 val i = ref 0 in\n\
      \    while !i < n do\n\
      \      (region r limit (trace := !trace * 10 + 1; 64) in\n\
      \         (ref 1 at r; trace := !trace * 10 + 2)\n\
      \       end;\n\
      \       i := !i + 1);\n\
      \    !trace\n\
      \  end\n\
       fun main () = f 2\n" );
    (* 2^32 + 16 opens what is left; its low 32 bits, 16, would fault at
       the array. *)
    ( "a 64-bit region limit beyond 32 bits",
      int,
      "fun f (n : i64) = region r limit n in Array.length (Array.newIn (r, 4, 1)) end\n\
       fun main () = f 4294967312\n" );
    ( "a u64 region limit beyond 32 bits",
      int,
      "fun f (n : u64) = region r limit n in Array.length (Array.newIn (r, 4, 1)) end\n\
       fun main () = f 0wx100000010\n" );
    ( "a u8 region limit",
      int,
      "fun f (n : u8) = region r limit n in Array.length (Array.newIn (r, 4, 1)) end\n\
       fun main () = f 0w64\n" );
    ( "the largest region limit",
      int,
      "fun f (n : u32) = region r limit n in Array.length (Array.newIn (r, 4, 1)) end\n\
       fun main () = f 0wxFFFFFFFF\n" );
  ]

(* Programs whose result on the VM depends on a region's room, which the
   evaluator, having no limits, always finds: each with what the VM
   gives.  An array or a ref past its region's limit stops it with
   RegionLimit, the earlier stop the contract allows; a checked array
   past it gives NONE, where the evaluator gives the SOME answer, until
   the evaluator takes the outcome of the VM's run as an input.  The
   same programs at a limit their allocations fit agree
   ([region_programs]). *)
let region_room_programs : (string * string * (vm -> bool)) list =
  let region_limit : vm -> bool = function
    | Faulted Region_limit -> true
    | Faulted
        ( Overflow | Divide_by_zero | Bounds | Loan_expired | Quota
        | Unreachable | Bad_message | Heap_limit | Stack_limit | Object_too_large )
    | Returned _ | Vm_no_verdict _ ->
        false
  in
  [
    ("a ref past its region's limit", region_limit_text 16, region_limit);
    (* -1 opens an empty region: read as unsigned it would open what is
       left, and the ref would fit. *)
    ( "a ref in a region of a negative limit",
      "fun f (n : int) = region r limit n in (ref 1 at r; 0) end\n\
       fun main () = f ~1\n",
      region_limit );
    ( "a ref in a region of a negative 64-bit limit",
      "fun f (n : i64) = region r limit n in (ref 1 at r; 0) end\n\
       fun main () = f ~1\n",
      region_limit );
    ( "an array past its region's limit",
      "fun f (n : int) = region r limit 64 in \
       Array.length (Array.newIn (r, n, 1)) end\n\
       fun main () = f 100",
      region_limit );
    ( "a checked array past its region's limit",
      "fun f (n : int) = region r limit 64 in \
       case Array.tryNewIn (r, n, 1) of SOME a => Array.length a | NONE => 7 end\n\
       fun main () = f 100",
      function Returned [ 7 ] -> true | Returned _ | Faulted _ | Vm_no_verdict _ -> false );
    ( "a vector past its region's limit",
      "fun f (n : int) = region r limit 64 in \
       Vector.length (Vector.tabulateIn (r, n, fn i => i)) end\n\
       fun main () = f 100",
      region_limit );
    ( "a vector from a list past its region's limit",
      "fun upto (n : int) = if n = 0 then [] else n :: upto (n - 1)\n\
       fun f (n : int) = region r limit 64 in \
       Vector.length (Vector.fromListIn (r, upto n)) end\n\
       fun main () = f 100",
      region_limit );
  ]

let region_room runner =
  let failures =
    List.concat_map
      (fun (name, text, vm_gives) ->
        let evaluator =
          match oracle ~basis:(Basis.declarations ()) (Integer I32) text with
          | Answer (Value _) -> []
          | Answer (Fault _)
          | Build_fault _ | Region_stop _ | Oracle_no_verdict _
          | (exception Failure _) ->
              [ "the evaluator gives no value" ]
        in
        let vm =
          match Driver.program Driver.chosen ~path:"region.sml" text with
          | Ok compiled -> (
              match run_vm runner compiled with
              | outcome when vm_gives outcome -> []
              | Returned words ->
                  [
                    "the VM returns "
                    ^ String.concat " " (List.map string_of_int words)
                    ^ ", not what its room decides";
                  ]
              | Faulted fault ->
                  [ "the VM faults with " ^ (Isa.fault_info fault).name ^ ", not as its room decides" ]
              | Vm_no_verdict why -> [ "the VM gives no verdict: " ^ why ]
              | exception Failed why -> [ "the VM fails: " ^ why ])
          | Error _ -> [ "the build refuses the program" ]
        in
        List.map (fun failure -> name ^ ": " ^ failure) (evaluator @ vm))
      region_room_programs
  in
  List.iter (fun failure -> prerr_endline ("differential: " ^ failure)) failures;
  if failures <> [] then exit 1

(* Each written program gives a value, equal on both sides, and a region
   past its limit stops the VM. *)
(* Views and patterns that only cut them, over frames the build computes
   as top-level values: each result an [int] made from lengths, which is
   all such a pattern reads. *)
let view_programs : (string * Program_gen.ty * string) list =
  let count_bytes =
    {|fun count (b : bytes, n : int) =
  case b of <<_:u8, rest:bytes>> => count (rest, n + 1) | <<>> => n
|}
  in
  [ (* The loop over a bytes value: five bytes, then a frame of none.
       After the first clause's comparison of the length fails, the
       second clause's is decided, since a bytes value shorter than one
       byte is empty. *)
    ( "the loop counting bytes",
      int,
      {|val frame = Bytes.buildHeap <<1:u8, 2:u8, 3:u8, 4:u8, 5:u8>>
val empty = Bytes.buildHeap <<>>
|}
      ^ count_bytes
      ^ {|fun main () = count (frame, 0) * 10 + count (empty, 0)
|} );
    (* A rule's guard cuts the fields it and its body read, and gives the
       body the positions it computed: the body reads one field the
       guard read and one it did not.  The result reads each field's
       contents, so a field cut at another's offset changes it. *)
    ( "a guard gives its body the fields it cut",
      int,
      {|val frame = Bytes.buildHeap <<1:u8, 2:u8, 3:u8>>
|}
      ^ count_bytes
      ^ {|fun first (b : bytes) =
  case b of <<v:u8, _:bytes>> => U8.toInt v | _ => 0
fun f (b : bytes) =
  case b of
    <<_:u8, x:bytes(1), r:bytes>> if count (r, 0) = 1 =>
      count (r, 0) * 1000 + first r * 100 + first x * 10 + count (x, 0)
  | _ => 99
fun main () = f frame
|} );
    (* A bits remainder cut from a bytes subject after a skipped integer
       field, matched one bit at a time by a function over bits; a
       subject too short for the first clause takes the second. *)
    ( "bits remainders of a bytes subject",
      int,
      {|val frame = Bytes.buildHeap <<0xA5:u8, 0x3C:u8>>
val empty = Bytes.buildHeap <<>>
fun bits_in (b : bits, n : int) =
  case b of <<_:u1, rest:bits>> => bits_in (rest, n + 1) | _ => n
fun after_three (b : bytes) =
  case b of <<_:u3, r:bits>> => bits_in (r, 0) | _ => 99
fun main () = after_three frame * 1000 + after_three empty
|} );
    (* Fields of static size: pad, bits and bytes, the leftover input
       compared exactly; the first clause misses by one byte, the second
       matches; a binder the body does not use makes no view. *)
    ( "fields of static size and leftover input",
      int,
      {|val frame = Bytes.buildHeap <<1:u8, 2:u8, 3:u8, 4:u8, 5:u8>>
|}
      ^ count_bytes
      ^ {|fun bits_in (b : bits, n : int) =
  case b of <<_:u1, rest:bits>> => bits_in (rest, n + 1) | _ => n
fun fields (b : bytes) =
  case b of
    <<_:pad(4), x:bits(4), _:u16, y:bytes(1)>> => 1
  | <<_:pad(4), x:bits(12), unused:bytes(1), y:bytes(2)>> =>
      bits_in (x, 0) * 100 + count (y, 0) * 10
  | _ => 7
fun main () = fields frame
|} );
    (* Views passed through calls, tuples, records, a closure and a
       boxed datatype's payload, and two top-level views of one owner. *)
    ( "views through calls and datatypes",
      int,
      {|datatype packet = Empty | Data of bytes * int
val frame = Bytes.buildHeap <<1:u8, 2:u8, 3:u8, 4:u8, 5:u8, 6:u8>>
val tail = case frame of <<_:u8, t:bytes>> => t | _ => frame
|}
      ^ count_bytes
      ^ {|fun split (b : bytes) = case b of <<h:bytes(2), t:bytes>> => (h, t) | _ => (b, b)
fun wrap b = Data (b, 7)
fun use p = case p of Data (b, k) => count (b, 0) + k | Empty => 0
fun main () =
  let
    val (h, t) = split frame
    val r = {head = h, tail = t}
    val f = fn () => count (#tail r, 0)
  in
    count (#head r, 0) * 1000 + f () * 100 + use (wrap t) + count (tail, 0) * 10000
  end
|} ) ]

(* The matches of Bit_programs: the hand-written ones, the bit-syntax
   specification's parse inputs read as whole values, and the telemetry
   frames with every prefix of each, each giving the evaluator's value,
   never a fault, and compiled, never refused. *)
let bit_programs_agree runner ~vectors ~telemetry =
  let ty = Program_gen.Integer I32 in
  let frames, subjects, telemetry_text =
    Bit_programs.telemetry_program (In_channel.with_open_bin telemetry In_channel.input_all)
  in
  let vectors = In_channel.with_open_bin vectors In_channel.input_all in
  let spec = Bit_programs.spec_programs vectors in
  let parses =
    Bit_programs.telemetry_parses (In_channel.with_open_bin telemetry In_channel.input_all)
    @ Bit_programs.parse_form_programs @ Bit_programs.written_parses
    @ Bit_programs.spec_parses vectors @ Bit_programs.random_parses
  in
  List.iter
    (fun (name, text) ->
      match check ~refusal:Refusal_fails runner ~basis:(Basis.declarations ()) ty text with
      | Agreed "value" -> ()
      | Agreed kind ->
          prerr_endline (Printf.sprintf "differential: %s gives %s, not a value" name kind);
          exit 1
      | No_verdict why ->
          prerr_endline (Printf.sprintf "differential: %s gives no verdict: %s" name why);
          exit 1
      | exception Failed why ->
          prerr_endline (Printf.sprintf "differential: %s: %s" name why);
          exit 1)
    (Bit_programs.written_programs @ spec
    @ [ ("the telemetry frames and their prefixes", telemetry_text) ]
    @ parses);
  Printf.printf
    "differential: bit matches agree: %d written, %d layouts of the bit-syntax inputs, %d \
     telemetry frames as %d subjects with their prefixes\n%!"
    (List.length Bit_programs.written_programs)
    (List.length spec) frames subjects

(* Stops the run, by [failed], unless the program [text] called [name]
   compiles and the VM ends it with the fault [expected]. *)
let vm_faults runner ~failed (expected : Isa.fault) (name, text) =
  match Driver.program Driver.chosen ~path:"faulting.sml" text with
  | Error _ -> failed name "does not compile"
  | Ok compiled -> (
      match run_vm runner compiled with
      | Faulted fault when fault = expected -> ()
      | Faulted fault -> failed name ("the VM faults with " ^ Core_print.fault_name fault)
      | Returned _ -> failed name "the VM returns"
      | Vm_no_verdict why -> failed name ("the VM gives no verdict: " ^ why))

(* The seed of a concatenation, the program [text], whose reserve is given no
   root map: the list of its parts, which the reserve's collection moves, is
   then read where it was.  [reserves] tells that reserve, given an
   instruction and, where one follows, the next.  The program returns 5. *)
let concat_root_seed_caught runner ~reserves text =
  let compiled =
    match Driver.program Driver.chosen ~path:"seeded.sml" text with
    | Ok compiled -> compiled
    | Error _ -> failwith "the seeded concatenation does not compile"
  in
  let sections = Driver.sections compiled in
  let rec reserve pc =
    match Instruction.decode sections.code_section ~pc with
    | Error _ -> failwith "the seeded concatenation has no reserve of its own"
    | Ok instruction ->
        let next = pc + Instruction.length instruction in
        let following =
          match Instruction.decode sections.code_section ~pc:next with
          | Ok following -> Some following.opcode
          | Error _ -> None
        in
        if reserves instruction.opcode ~following then pc else reserve next
  in
  let at = reserve 0 in
  let maps = sections.root_map_table in
  let pc_field = Image.word_field_info Image_types.Map_pc in
  let entries = List.init (String.length maps / 8) (fun i -> String.sub maps (8 * i) 8) in
  let here entry =
    let key = Int32.to_int (String.get_int32_le entry 0) in
    (key lsr pc_field.shift) land ((1 lsl pc_field.width) - 1) = at
  in
  let kept = List.filter (fun entry -> not (here entry)) entries in
  let answers root_maps =
    run_sections runner ~function_table:sections.function_table ~code:sections.code_section
      ~shapes:(Driver.shapes compiled :> string) ~constants:(Driver.constants compiled) ~root_maps
  in
  List.length kept = List.length entries - 1
  && answers maps = Returned [ 5 ]
  && (match answers (String.concat "" kept) with
     | Returned [ 5 ] -> false
     | Returned _ | Faulted _ | Vm_no_verdict _ -> true
     | exception Failed _ -> true)

(* The seeds of the concatenations of byte strings and of vectors.  A byte
   string's reserve is the one the next instruction does not write to, and a
   vector's is the program's one creation of an array. *)
let concat_root_seeds_caught runner =
  concat_root_seed_caught runner
    ~reserves:(fun (opcode : Isa.opcode) ~following ->
      opcode = Opcode_build
      && not (List.mem following [ Some Isa_types.Opcode_put; Some Opcode_put64 ]))
    "fun part (n : int) = Bytes.buildHeap <<n:i32>>\n\
     fun parts (0, l) = l | parts (n, l) = parts (n - 1, part n :: l)\n\
     fun last (b : bytes) = case b of <<_:bytes(16), n:i32>> => n | _ => 0\n\
     fun main () = last (Bytes.concatHeap (parts (5, [])))\n"
  && concat_root_seed_caught runner
       ~reserves:(fun (opcode : Isa.opcode) ~following:_ -> opcode = Opcode_allocn)
       Vector_programs.moved_parts

(* The builds of Build_programs: each gives what its writer states, a
   value or a fault, as the evaluator gives it, compiled every way; and
   one whose field is out of its range where its region has no room
   faults with Overflow, its check standing before its reserve. *)
let build_programs_hold runner ~vectors =
  let failed name why =
    prerr_endline (Printf.sprintf "differential: %s: %s" name why);
    exit 1
  in
  let agree ({ name; text; outcome } : Build_programs.program) =
    let stated = match outcome with Value -> "value" | Fault -> "fault" in
    match
      check ~refusal:Refusal_fails runner ~basis:(Basis.declarations ()) (Integer I32) text
    with
    | Agreed kind when kind = stated -> ()
    | Agreed kind -> failed name (Printf.sprintf "gives a %s, not a %s" kind stated)
    | No_verdict why -> failed name ("gives no verdict: " ^ why)
    | exception (Failed why | Failure why) -> failed name (why ^ "\n" ^ text)
  in
  let faults = vm_faults runner ~failed in
  let spec = Build_programs.spec_programs (In_channel.with_open_bin vectors In_channel.input_all) in
  if spec = [] then failed "the builds of the bit-syntax specification" "none is read";
  let written =
    Build_programs.written_programs @ Build_programs.run_programs @ Range_programs.programs
    @ Constant_programs.programs
    @ Repeat_programs.programs
    @ Forwarding_programs.programs
    @ Sinking_programs.programs
    @ Held_constant_programs.programs
    @ Ref_programs.programs
    @ Ref_programs.linked
    @ Ref_programs.held
    @ Loop_programs.programs
  in
  let generated = Build_programs.generated_programs @ Build_programs.generated_run_programs in
  List.iter agree (written @ Build_programs.concatenations @ spec @ generated);
  List.iter (fun (fault, program) -> faults fault program) Build_programs.refused_concatenations;
  faults Region_limit ("a build past its region's limit", Build_programs.past_its_region);
  faults Region_limit Ref_programs.fills_its_region;
  List.iter
    (fun (fault, name, text) -> faults fault (name, text))
    (Build_programs.checked_before_room @ Build_programs.past_their_room);
  Printf.printf
    "differential: builds agree: %d written, %d concatenations, %d of the bit-syntax \
     specification, %d generated; %d checked before their room\n%!"
    (List.length written)
    (List.length Build_programs.concatenations + List.length Build_programs.refused_concatenations)
    (List.length spec) (List.length generated)
    (List.length Build_programs.checked_before_room)

(* The Basis with one seeded fault: [seeded] in place of [sound], a text of its
   file [file]. *)
let seeded_basis ~file ~sound ~seeded =
  let length = String.length sound in
  let seed text =
    let at =
      Seq.find
        (fun i -> String.sub text i length = sound)
        (Seq.init (String.length text - length + 1) Fun.id)
    in
    match at with
    | None -> failwith ("differential: the seeded Basis finds no " ^ sound)
    | Some i ->
        String.sub text 0 i ^ seeded
        ^ String.sub text (i + length) (String.length text - i - length)
  in
  List.concat_map
    (fun (path, text) ->
      let text = if Filename.basename path = file then seed text else text in
      match Parse.program ~path text with
      | Ok declarations -> declarations
      | Error error -> failwith (Parse.describe error))
    Basis_text.files

(* The seeded faults of [Color.dim], on the evaluator: it scales the white part
   alone, or loses the correction of its division by 255.  Each program that dims
   must tell the faulty one from the sound one of the build. *)
let color_seeds =
  [
    ( "a dim that scales the white part alone",
      "    fun dim (color, level) =\n",
      "    fun dim (color, level) =\n\
      \      U32.orb (U32.andb (color, 0wxFFFFFF),\n\
      \        U32.shiftLeft (U32.shiftRight (color, 0w24) * part level div 0w255, 0w24))\n\
      \    fun sound (color, level) =\n" );
    ("a dim that rounds wrong", "products + 0wx10001 + high", "products + 0wx10001");
  ]

let color_seeds_caught runner ~failed =
  List.iter
    (fun (fault, sound, seeded) ->
      let basis = seeded_basis ~file:"color.sml" ~sound ~seeded in
      List.iter
        (fun ({ name; text; _ } : String_programs.program) ->
          match check ~refusal:Refusal_fails runner ~basis (Integer I32) text with
          | Agreed _ | No_verdict _ -> failed name ("does not catch " ^ fault)
          | exception Failed _ -> ())
        Color_programs.dimming)
    color_seeds

(* The programs of String_programs, Bytes_programs, Text_programs, Color_programs
   and Float_texts, whose texts test_float_text holds to their digits: each gives what its writer states, a
   value or the fault [Bounds], as the evaluator gives it, compiled every
   way. *)
let string_programs_hold runner ~shortest_file =
  let failed name why =
    prerr_endline (Printf.sprintf "differential: %s: %s" name why);
    exit 1
  in
  let float_texts =
    let shortest =
      Float_texts.vectors (In_channel.with_open_bin shortest_file In_channel.input_all)
      |> Float_texts.chunks 75
      |> List.mapi (fun i vectors ->
             (Printf.sprintf "shortest digits, part %d" i, Float_texts.exact_program vectors))
    in
    let program outcome (name, text) : String_programs.program = { name; text; outcome } in
    List.map (program Value) (Float_texts.layout_programs @ shortest)
    @ List.map (program Bounds) Float_texts.refused_counts
  in
  let programs =
    String_programs.written_programs @ String_programs.generated_programs
    @ Bytes_programs.written_programs @ Text_programs.written_programs
    @ Color_programs.written_programs @ float_texts
  in
  let agree ({ name; text; outcome } : String_programs.program) =
    match
      check ~refusal:Refusal_fails runner ~basis:(Basis.declarations ()) (Integer I32) text
    with
    | Agreed kind -> (
        match outcome with
        | Value when kind = "value" -> ()
        | Bounds when kind = "fault" -> vm_faults runner ~failed Bounds (name, text)
        | Value | Bounds -> failed name ("gives another outcome than stated: a " ^ kind))
    | No_verdict why -> failed name ("gives no verdict: " ^ why)
    | exception (Failed why | Failure why) -> failed name (why ^ "\n" ^ text)
  in
  List.iter agree programs;
  List.iter
    (vm_faults runner ~failed Object_too_large)
    (String_programs.past_the_limit @ Bytes_programs.past_the_limit
   @ Vector_programs.past_the_limit @ Float_texts.past_the_limit);
  List.iter (vm_faults runner ~failed Overflow) Text_programs.past_their_type;
  color_seeds_caught runner ~failed;
  Printf.printf
    "differential: programs over texts agree: %d written, %d generated; %d over bytes and bits, %d \
     over texts built and numbers read, %d over colors, %d over the texts of floats\n"
    (List.length String_programs.written_programs)
    (List.length String_programs.generated_programs)
    (List.length Bytes_programs.written_programs)
    (List.length Text_programs.written_programs + List.length Text_programs.past_their_type)
    (List.length Color_programs.written_programs)
    (List.length float_texts)

let written_programs_agree runner =
  List.iter
    (fun (name, ty, text) ->
      match check runner ~basis:(Basis.declarations ()) ty text with
      | Agreed _ -> ()
      | No_verdict why ->
          prerr_endline (Printf.sprintf "differential: %s gives no verdict: %s" name why);
          exit 1
      | exception Failed why ->
          prerr_endline (Printf.sprintf "differential: %s: %s" name why);
          exit 1)
    (written_programs @ function_value_programs @ combinator_programs
   @ stress_programs @ signature_programs @ region_programs @ view_programs
   @ List.map
       (fun ({ name; answer; text } : Vector_programs.program) -> (name, answer, text))
       Vector_programs.programs);
  region_room runner;
  List.iter
    (fun (name, text) ->
      match check runner ~basis:(Basis.declarations ()) (Integer I32) text with
      | Agreed "fault" -> ()
      | Agreed kind ->
          prerr_endline (Printf.sprintf "differential: %s gives %s, not a fault" name kind);
          exit 1
      | No_verdict why ->
          prerr_endline (Printf.sprintf "differential: %s gives no verdict: %s" name why);
          exit 1
      | exception Failed why ->
          prerr_endline (Printf.sprintf "differential: %s: %s" name why);
          exit 1)
    faulting_programs

(* The float programs (Float_programs): each vector run by the evaluator, by the
   build's evaluation of top-level values and by the VM, and each result
   compared bit for bit with the pattern the vector writes down, not with
   another side's.  A component at an even place of a program's result is its
   vector's top-level value, at an odd place the call in [main]. *)

let observed_of : Float_programs.result -> observed = function
  | Pattern pattern -> Flt pattern
  | Truth holds -> Con ((if holds then 1 else 0), None)
  | Integer n -> Int n

(* A float as its pattern in hex, as the vectors write it. *)
let component_text = function
  | Flt pattern -> (
      match Float_pattern.format pattern with
      | F32 -> Printf.sprintf "%08Lx" (Float_pattern.bits pattern)
      | F64 -> Printf.sprintf "%016Lx" (Float_pattern.bits pattern))
  | (Int _ | Con _ | Tup _) as other -> observed_text other

(* [mismatches ~top_level ~run_time program got]: each component of [got]
   that is not the expected one, named by its vector and by what computed
   it. *)
let mismatches ~top_level ~run_time (program : Float_programs.program) got =
  let expected = List.map observed_of program.expected in
  match got with
  | Tup parts when List.compare_lengths parts expected = 0 ->
      List.concat
        (List.mapi
           (fun index (got, want) ->
             if observed_equal got want then []
             else
               [ Printf.sprintf "%s of %s gives %s, expected %s"
                   (if index mod 2 = 0 then top_level else run_time)
                   (List.nth program.names (index / 2))
                   (component_text got) (component_text want) ])
           (List.combine parts expected))
  | (Int _ | Flt _ | Con _ | Tup _) as other ->
      [ Printf.sprintf "%s gives %s, not its tuple" run_time (observed_text other) ]

(* [float_program_failures runner ~basis program]: what differs from the
   expected results on the evaluator, over the declarations [basis], and
   on the build and the VM, each line naming the program. *)
let float_program_failures runner ~basis (program : Float_programs.program) =
  let evaluator =
    match oracle ~basis program.ty program.text with
    | Answer (Value got) ->
        mismatches ~top_level:"the evaluator's top-level value"
          ~run_time:"the evaluator's call in main" program got
    | Answer (Fault fault) -> [ "the evaluator faults " ^ fault_text fault ]
    | Build_fault why -> [ "the evaluator stops a top-level value: " ^ why ]
    | Region_stop why ->
        [ "the evaluator stops at a region's end: " ^ why ]
    | Oracle_no_verdict why -> [ "the evaluator gives no verdict: " ^ why ]
    | exception Failure why -> [ "the evaluator refuses the program: " ^ why ]
  in
  let vm =
    match Driver.program Driver.chosen ~path:"float.sml" program.text with
    | Error (Internal why) -> [ "internal error of the compiler: " ^ why ]
    | Error (Refused why) -> [ "the build refuses: " ^ String.concat "; " why ]
    | Ok compiled -> (
        match run_vm runner compiled with
        | Returned words -> (
            match decode_result (layouts_of program.ty) program.ty words with
            | Ok got ->
                mismatches ~top_level:"the build's top-level value"
                  ~run_time:"the VM's call in main" program got
            | Error _ -> [ "the VM returned words that do not decode: " ^ words_text words ])
        | Faulted fault -> [ "the VM faults " ^ fault_text fault ]
        | Vm_no_verdict line -> [ "the VM gives no verdict: " ^ line ]
        | exception Failed why -> [ why ])
  in
  List.map (fun failure -> program.program_name ^ ": " ^ failure) (evaluator @ vm)

let overflow : Isa.fault -> bool = function
  | Overflow -> true
  | Divide_by_zero | Bounds | Loan_expired | Quota | Unreachable | Region_limit
  | Heap_limit | Stack_limit | Object_too_large | Bad_message ->
      false

(* [faulting_failures runner vector]: a vector that overflows must fault
   with [Overflow] in [main], on the evaluator and the VM, and a top-level
   value that applies it must stop the evaluator and the build. *)
let faulting_failures runner (vector : Float_programs.vector) =
  let basis = Basis.declarations () in
  let in_main, at_top = Float_programs.faulting vector in
  let evaluator =
    match oracle ~basis (Integer I32) in_main with
    | Answer (Fault fault) when overflow fault -> []
    | Answer (Value _ | Fault _)
    | Build_fault _ | Region_stop _ | Oracle_no_verdict _
    | (exception Failure _) ->
        [ "the evaluator does not fault with Overflow in main" ]
  in
  let vm =
    match Driver.program Driver.chosen ~path:"float.sml" in_main with
    | Ok compiled -> (
        match run_vm runner compiled with
        | Faulted fault when overflow fault -> []
        | Returned _ | Faulted _ | Vm_no_verdict _ | (exception Failed _) -> [ "the VM does not fault with Overflow" ])
    | Error _ -> [ "the build refuses the program that faults in main" ]
  in
  let top_level =
    match
      ( oracle ~basis (Integer I32) at_top,
        Driver.program Driver.chosen ~path:"float.sml" at_top )
    with
    | Build_fault _, Error (Refused _) -> []
    | ( (Answer _ | Build_fault _ | Region_stop _ | Oracle_no_verdict _),
        (Ok _ | Error (Internal _ | Refused _)) )
    | (exception Failure _) ->
        [ "the build does not refuse the top-level value" ]
  in
  List.map (fun failure -> vector.name ^ ": " ^ failure) (evaluator @ vm @ top_level)

(* [F32.~] computed as an arithmetic step, [0.0 - x], which makes a NaN
   canonical. *)
let negation_seeded () =
  seeded_basis ~file:"real.sml" ~sound:"  val ~ : f32 -> f32 = ~\n"
    ~seeded:"  val ~ : f32 -> f32 = fn x => (0.0 : f32) - x\n"

(* The seeded faults the float programs must catch, each by the one
   failure it causes:

   - the runtime's NaN test removed (the runner built with
     SMLM_STEPS_SEED_NAN_TEST): the 64-bit host's addition passes a quiet
     NaN operand's payload on, which this control case confirms on
     operands the C compiler cannot fold, so the call in main gives
     7fc00042 where the build's constant is 7fc00000;
   - the evaluator's negation computed as an arithmetic step (the seeded
     Basis): the evaluator gives 7fc00000 for both computations of the
     negated NaN of [Float_programs.computed_twice], and the build and the
     VM, over the sound Basis, still agree with the vector. *)
let float_seeds_caught runner ~seeded_nan ~vectors =
  let control = "FADD 7fc00042 3f800000 7fc00000" in
  let nan_test =
    match List.find_opt (fun (v : Float_programs.vector) -> v.name = control) vectors with
    | None -> [ "the vectors have no " ^ control ]
    | Some vector ->
        let got =
          List.concat_map
            (float_program_failures seeded_nan ~basis:(Basis.declarations ()))
            (Float_programs.programs [ vector ])
        in
        let want =
          [ control ^ ": the VM's call in main of " ^ control
            ^ " gives 7fc00042, expected 7fc00000" ]
        in
        if got = want then []
        else [ "the runner without the NaN test gives: " ^ String.concat "; " got ]
  in
  let negation =
    let got =
      List.concat_map
        (float_program_failures runner ~basis:(negation_seeded ()))
        (Float_programs.programs Float_programs.computed_twice)
    in
    let named = "a negated NaN with a payload" in
    let want =
      List.map
        (fun side ->
          Printf.sprintf "%s and 2 more: %s of %s gives 7fc00000, expected ffc00042" named
            side named)
        [ "the evaluator's top-level value"; "the evaluator's call in main" ]
    in
    if got = want then []
    else [ "the evaluator with the seeded negation gives: " ^ String.concat "; " got ]
  in
  nan_test @ negation

(* Every float program gives its vectors' results, every overflowing
   vector faults, and each seeded fault is caught; then a line of counts. *)
let float_programs_hold runner ~seeded_nan ~vectors_file =
  let vectors, left_out =
    Float_programs.isa_vectors (In_channel.with_open_bin vectors_file In_channel.input_all)
  in
  let all =
    vectors @ Float_programs.bit_operations @ Float_programs.computed_twice
    @ Float_programs.basis_members
  in
  let programs = Float_programs.programs all in
  let overflowing =
    List.filter (fun (v : Float_programs.vector) -> v.outcome = Overflows) all
  in
  let failures =
    List.concat_map (float_program_failures runner ~basis:(Basis.declarations ())) programs
    @ List.concat_map (faulting_failures runner) overflowing
    @ float_seeds_caught runner ~seeded_nan ~vectors
  in
  List.iter (fun failure -> prerr_endline ("differential: " ^ failure)) failures;
  if failures <> [] then exit 1;
  Printf.printf
    "differential: %d float vectors as %d programs and %d that fault; left to spec/isa and \
     the runtime: %s\n"
    (List.length all) (List.length programs) (List.length overflowing)
    (String.concat " " left_out)

(* The Math vectors (Math_vectors): every vector of float_reference/math.txt
   as a float program whose expected result is the evaluator's, which must
   lie within the vector's bound, so the build's top-level value (which the
   build computes with the evaluator: this checks the constant it writes) and the
   VM's call in main must give the evaluator's bits.  The parameter keeps
   main's call from being a constant the build could evaluate. *)
let math_float_vectors (format : Math_vectors.format) text =
  let vectors = Math_vectors.vectors format text in
  let results = Math_vectors.evaluate format vectors in
  let pairs = List.combine vectors results in
  let outside =
    List.filter_map
      (fun ((vector : Math_vectors.vector), got) ->
        if Math_vectors.accepted format vector got then None
        else Some (Printf.sprintf "the evaluator's %s gives %Lx, outside the bound" vector.line got))
      pairs
  in
  let float_vector ((vector : Math_vectors.vector), bits) : Float_programs.vector =
    let ty = format.type_name in
    let parameters, body =
      match vector.arguments with
      | [ _ ] -> (Printf.sprintf "(x : %s)" ty, Printf.sprintf "%s.%s x" format.math vector.name)
      | _ ->
          ( Printf.sprintf "(a : %s, b : %s)" ty ty,
            Printf.sprintf "%s.%s (a, b)" format.math vector.name )
    in
    { name = vector.line;
      parameters;
      body;
      argument =
        "(" ^ String.concat ", " (List.map (Math_vectors.operand format) vector.arguments) ^ ")";
      result_ty = Float format.pattern_format;
      outcome = Gives (Pattern (Float_pattern.of_bits format.pattern_format bits)) }
  in
  (List.map float_vector pairs, outside)

(* The fuel of one Math call through the runner: [fun step (a :
   PARAMETER_TY) = CALL] applied to [argument] in main, less the same
   program whose step is [identity], which returns a scalar of the call's
   type as the call does, so only the call's own cost is left.  [bound] is
   the most it may spend, for the calls the counting test holds. *)
type math_call = {
  call : string;
  identity : string;
  parameter_ty : string;
  argument : string;
  bound : int option;
}

let math_calls =
  let one ?bound math ty name argument =
    { call = math ^ "." ^ name ^ " a"; identity = "a"; parameter_ty = ty; argument; bound }
  in
  let two math ty name argument =
    { call = math ^ "." ^ name ^ " a";
      identity = "#1 a";
      parameter_ty = ty ^ " * " ^ ty;
      argument;
      bound = None }
  in
  [ one ~bound:103 "Math" "real" "sin" "0.5";
    one "Math" "real" "sin" "1.0E~9";
    one "Math" "real" "sin" "100.0";
    one "Math" "real" "sin" "1.0E6";
    one "Math" "real" "sin" "1.0E300";
    one "Math" "real" "sin" "Real.maxFinite";
    one ~bound:122 "Math" "real" "cos" "0.5";
    one "Math" "real" "cos" "100.0";
    one "Math" "real" "cos" "1.0E300";
    one ~bound:173 "Math" "real" "exp" "1.0";
    one "Math" "real" "exp" "~745.0";
    one ~bound:141 "Math" "real" "ln" "2.0";
    one "Math" "real" "ln" "1.0E~310";
    two "Math" "real" "atan2" "(1.0, 2.0)";
    two "Math" "real" "atan2" "(1.0, ~3.0)";
    two "Math" "real" "pow" "(1.5, 2.5)";
    two "Math" "real" "pow" "(~2.0, 3.0)";
    two "Math" "real" "pow" "(1.0E~310, 0.5)";
    one "F32.Math" "f32" "sin" "0.5";
    one "F32.Math" "f32" "sin" "F32.maxFinite";
    two "F32.Math" "f32" "pow" "(1.5, 2.5)" ]

let math_call_fuel runner { call; identity; parameter_ty; argument; bound = _ } =
  let spent body =
    let text =
      Printf.sprintf "fun step (a : %s) = %s\nfun main () = step %s" parameter_ty body argument
    in
    match Driver.program Driver.chosen ~path:"math_fuel.sml" text with
    | Error (Internal why) -> fail "%s: internal error of the compiler: %s" call why
    | Error (Refused why) -> fail "%s: the build refuses: %s" call (String.concat "; " why)
    | Ok compiled -> (
        match run_vm_working runner compiled with
        | Returned _, Some work -> work.fuel
        | (Returned _ | Faulted _ | Vm_no_verdict _), _ -> fail "%s at %s does not return" call argument)
  in
  spent call - spent identity

(* Every Math vector's result on the build and the VM is the evaluator's;
   then the fuel of each of math_calls, and those with a bound within it. *)
let math_programs_hold runner ~math_file =
  let text = In_channel.with_open_bin math_file In_channel.input_all in
  let real_vectors, real_outside = math_float_vectors Math_vectors.real text in
  let f32_vectors, f32_outside = math_float_vectors Math_vectors.f32 text in
  let programs = Float_programs.programs (real_vectors @ f32_vectors) in
  let basis = Basis.declarations () in
  let measured =
    List.map
      (fun call ->
        (call, match math_call_fuel runner call with fuel -> Ok fuel | exception Failed why -> Error why))
      math_calls
  in
  let over =
    List.filter_map
      (fun (call, fuel) ->
        match (call.bound, fuel) with
        | _, Error why -> Some why
        | Some bound, Ok fuel when fuel > bound ->
            Some (Printf.sprintf "%s at %s spends %d fuel, above %d" call.call call.argument fuel bound)
        | (Some _ | None), Ok _ -> None)
      measured
  in
  let failures =
    real_outside @ f32_outside
    @ List.concat_map (float_program_failures runner ~basis) programs
    @ over
  in
  List.iter (fun failure -> prerr_endline ("differential: Math: " ^ failure)) failures;
  if failures <> [] then exit 1;
  Printf.printf
    "differential: %d real and %d f32 Math vectors as %d programs give the evaluator's bits\n"
    (List.length real_vectors) (List.length f32_vectors) (List.length programs);
  List.iter
    (fun (call, fuel) ->
      Result.iter
        (Printf.printf "differential: Math fuel: %s at %s: %d\n" call.call call.argument)
        fuel)
    measured

(* A field load or store seeded with a wrong word index must show as a
   value that differs, both words scalars, so admission takes the seeded
   code and only the comparison can catch it.  The load: [P (a, b, _)]
   read as [P (b, b, _)].  The store: [(7, 3)] assigned as [3] over the
   second word alone, leaving [(1, 3)]; the ref is an object, its values
   are read again, not used again, and every object is built at run time, or
   no load would meet the wrong word. *)
let seeded_field_text =
  {|datatype p = Z | P of int * int * p
fun mk (a : int, b : int) = P (a, b, Z)
fun diff (x : p) = case x of Z => 0 | P (a, b, _) => a - b
fun main () = diff (mk (7, 2)) + diff (mk (1, 9))|}

let seeded_store_text =
  {|fun main () =
  let val r = ref (1, 2) in r := (7, 3); let val (a, b) = !r in a * 10 + b end end|}

(* A cell of one word that is added to in one step: with another constant the
   answer differs. *)
let seeded_sum_text =
  {|fun main () = let val r = ref 7 in r := !r + 5; !r end|}

(* A closure of four scalar captures, whose code loads the first three in one
   step: one word further the step reads three captures still, and the value
   differs. *)
let seeded_run_text =
  {|fun app (f : int -> int, x : int) = f x + 1
fun main () =
  let val a = 7 val b = 2 val c = 5 val d = 11 val f = fn x => x + a * 1000 - b * 100 + c * 10 - d
  in app (f, 1) + app (f, 3) end|}

(* A closure of two scalar captures, [a] and [b], each read once, and no
   other field: its code's first LDF of word 0 loads [a], so the field
   seed above reads [b] in its place. *)
let seeded_closure_text =
  {|fun app (f : int -> int, x : int) = f x + 1
fun main () =
  let val a = 7 val b = 2 val f = fn x => x + a * 10 - b
  in app (f, 1) + app (f, 3) end|}

let field_seed_caught ?(fields = Emit.Fields_apart) runner ~(opcode : Isa.opcode)
    seeded_field_text =
  let basis = Basis.declarations () in
  let compiled =
    match
      Driver.program
        { Driver.chosen with
          repeats = Compute_again; forwarding = Read_after_joins; refs = Keep_refs;
          flat_refs = Keep_objects; constructions = Build_each; fields }
        ~path:"seeded.sml"
        seeded_field_text
    with
    | Ok compiled -> compiled
    | Error _ -> failwith "the seeded field program does not compile"
  in
  let answer =
    match oracle ~basis int seeded_field_text with
    | Answer answer -> answer
    | Build_fault _ | Region_stop _ | Oracle_no_verdict _ ->
        failwith "the seeded field program has no answer"
  in
  let sections = Driver.sections compiled in
  let code = sections.code_section in
  (* The last byte of the first [opcode] whose word index is 0: that index, or
     the constant of a step that adds one. *)
  let rec index_byte pc =
    if pc >= String.length code then failwith "the seeded field program loads no word 0"
    else
      match Instruction.decode code ~pc with
      | Error _ -> failwith "the seeded field program's code does not decode"
      | Ok instruction ->
          let next = pc + Instruction.length instruction in
          if instruction.opcode = opcode && Instruction.value instruction Word_index = 0 then next - 1
          else index_byte next
  in
  let at = index_byte 0 in
  let seeded = String.mapi (fun i byte -> if i = at then '\x01' else byte) code in
  match
    compare_answers (layouts_of int) int answer
      (run_sections runner ~function_table:sections.function_table ~code:seeded
         ~shapes:(Driver.shapes compiled :> string) ~constants:(Driver.constants compiled)
         ~root_maps:sections.root_map_table)
  with
  | Agreed _ | No_verdict _ -> false
  | exception Failed why -> String.starts_with ~prefix:"the VM returned" why

(* A closure shape with a field dropped must be refused by admission: the
   program's shape section is the closure shape of [seeded_closure_text]'s
   fn, two scalar words, and is written again with one, so the field of
   word 1, filled where the closure is made and loaded by its code, lies
   past the payload, which admission refuses as field_outside_shape.  The
   section is found by writing that shape under each function ID the
   program could give its fn and comparing, so the seed asserts the shape
   the compiler writes too. *)
let closure_shape ~slots function_id =
  match
    Shape_section.write [ Closure { function_id; payload = { slots; bitmap = [ 0 ] } } ]
  with
  | Ok section -> (section :> string)
  | Error _ -> failwith "a closure shape of the seed is not written"

(* The seeded closure program, compiled, and the function its one closure
   shape links. *)
let seeded_closure () =
  let compiled =
    match Driver.program Driver.chosen ~path:"seeded.sml" seeded_closure_text with
    | Ok compiled -> compiled
    | Error _ -> failwith "the seeded closure program does not compile"
  in
  let shapes = (Driver.shapes compiled :> string) in
  (* The seeded program has a few functions, so its fn's ID is far
     below 64; a search past the IDs it has fails. *)
  let function_ids = List.init 64 Fun.id in
  match List.find_opt (fun id -> closure_shape ~slots:2 id = shapes) function_ids with
  | None ->
      failwith
        "the seeded closure program's shapes are not one closure of two words"
  | Some id -> (compiled, id)

let closure_shape_seed_caught runner =
  let compiled, id = seeded_closure () in
  let sections = Driver.sections compiled in
  match
    run_sections runner ~function_table:sections.function_table
      ~code:sections.code_section ~shapes:(closure_shape ~slots:1 id)
      ~constants:(Driver.constants compiled)
      ~root_maps:sections.root_map_table
  with
  | _ -> false
  | exception Failed why ->
      String.starts_with
        ~prefix:
          "the runtime refuses the compiled code: refused at admission: \
           field_outside_shape,"
        why

(* Two builds alike in their code sections but differing in the function
   a closure shape links, or in one byte of a constant object, hand the
   runner different programs: the rerun decision must tell each apart. *)
let rerun_decision_bites () =
  let closure, id = seeded_closure () in
  let input = runner_input closure in
  let relinked = { input with shapes = closure_shape ~slots:2 (id + 1) } in
  let vector =
    match
      Driver.program Driver.chosen ~path:"seeded.sml"
        "val table = Vector.fromList [1, 2, 3]\nfun main () = Vector.sub (table, 1)"
    with
    | Ok compiled -> runner_input compiled
    | Error _ -> failwith "the seeded constant's program does not compile"
  in
  let last = String.length vector.constants - 1 in
  if last < 0 then failwith "the seeded constant's program has no constant object";
  let flipped =
    String.mapi
      (fun at byte -> if at = last then Char.chr (Char.code byte lxor 1) else byte)
      vector.constants
  in
  same_runner_input input input
  && (not (same_runner_input input relinked))
  && not (same_runner_input vector { vector with constants = flipped })

(* Cutting the last word of the constant section leaves the program's one
   constant, the vector [1, 2, 3] at byte 0, running past the section's
   end; the runner must report admission's refusal by its constant rule,
   constant_incomplete at byte 0. *)
let truncated_constant_refused runner =
  let text =
    {|val table = Vector.fromList [1, 2, 3]
fun main () = Vector.sub (table, 1)|}
  in
  let compiled =
    let options = { Driver.chosen with search = Search_tree } in
    match Driver.program options ~path:"seeded.sml" text with
    | Ok compiled -> compiled
    | Error _ -> failwith "the truncated constant's program does not compile"
  in
  let constants = Driver.constants compiled in
  if String.length constants < 8 then
    failwith "the truncated constant's program has no constant object";
  let sections = Driver.sections compiled in
  match
    run_sections runner ~function_table:sections.function_table
      ~code:sections.code_section
      ~shapes:(Driver.shapes compiled :> string)
      ~constants:(String.sub constants 0 (String.length constants - 4))
      ~root_maps:sections.root_map_table
  with
  | _ -> false
  | exception Failed why ->
      String.starts_with
        ~prefix:
          "the runtime refuses the compiled code: refused at admission: \
           constant_incomplete, constant at byte 0"
        why

(* A [fn] that captures nothing is a constant closure, a header alone, and
   the program's only constant: it runs as compiled, and seeded with a
   payload word its closure shape does not state, admission refuses it by
   its constant rule, constant_size_mismatch at byte 0.  Given as code it
   would be no closure. *)
let constant_closure_seed_refused runner =
  let text =
    {|fun app (f : int -> int) = f 2
fun main () = app (fn (x : int) => x + 1)|}
  in
  let compiled =
    match Driver.program as_written ~path:"seeded.sml" text with
    | Ok compiled -> compiled
    | Error _ -> failwith "the constant closure's program does not compile"
  in
  let constants = Driver.constants compiled in
  if String.length constants <> Image.word_bytes then
    failwith "the constant closure's program has other constants than one header";
  let sections = Driver.sections compiled in
  let run constants =
    run_sections runner ~function_table:sections.function_table
      ~code:sections.code_section
      ~shapes:(Driver.shapes compiled :> string)
      ~constants ~root_maps:sections.root_map_table
  in
  ignore (run constants);
  let header = Bytes.of_string constants in
  Bytes.set header 0 (Char.chr (Char.code (Bytes.get header 0) + 1));
  match run (Bytes.to_string header ^ String.make Image.word_bytes '\000') with
  | _ -> false
  | exception Failed why ->
      String.starts_with
        ~prefix:
          "the runtime refuses the compiled code: refused at admission: \
           constant_size_mismatch, constant at byte 0"
        why

(* The runner's seeded build makes one strategy spend one more fuel: on a
   program that ends, it must report strategies that disagree. *)
let seeded_runner_bites seeded =
  let compiled =
    match Driver.program Driver.chosen ~path:"seeded.sml" "fun main () = 1 + 2\n" with
    | Ok compiled -> compiled
    | Error _ -> failwith "the seeded runner's program does not compile"
  in
  match run_vm seeded compiled with
  | _ -> false
  | exception Failed why ->
      String.starts_with ~prefix:strategies_disagree why

(* The closure counters of one run of [text]: closures built, the closures
   built by the count of leaves each captures (in ascending order of that
   count, counts of no closure left out), closure calls and wrapper
   bounces, each the instructions the run started at the closure sites of
   its kind (Driver's placement report joined with the runner's counts by
   PC). *)
type closure_counts = {
  built : int;
  captures : (int * int) list;
  calls : int;
  bounces : int;
}

(* [text] compiled under [options] and run once, with the instructions
   the run started at each PC and the run's work, as the runner counts
   them, and the words it returned. *)
(* The compiler's choices with every constant loaded where it is read, for the
   counts of a loop's own work. *)
let constants_at_uses = { Driver.chosen with loop_constants = Load_at_uses }

let counted_run runner options ~what text =
  let compiled =
    match Driver.program options ~path:"counted.sml" text with
    | Ok compiled -> compiled
    | Error _ -> fail "a counted %s program does not compile" what
  in
  let counts = Filename.concat runner.work_dir "program.counts" in
  let returned, work =
    match run_vm_working ~counts runner compiled with
    | Returned words, Some work -> (words, work)
    | Returned _, None -> fail "a counted %s program reported no work" what
    | Faulted fault, _ ->
        fail "a counted %s program faulted: %s" what (Core_print.fault_name fault)
    | Vm_no_verdict line, _ -> fail "a counted %s program gave no verdict: %s" what line
  in
  let started =
    In_channel.with_open_text counts In_channel.input_lines
    |> List.map (fun line ->
           match List.map int_of_string_opt (String.split_on_char ' ' line) with
           | [ Some pc; Some count ] -> (pc, count)
           | _ -> fail "the runner's count line is unreadable: %S" line)
  in
  (compiled, started, work, returned)

let closure_counts runner closures text =
  let compiled, started, _, _ =
    counted_run runner { as_written with closures } ~what:"closure" text
  in
  let add_built captures n histogram =
    let had = Option.value ~default:0 (List.assoc_opt captures histogram) in
    (captures, had + n) :: List.remove_assoc captures histogram
  in
  let total =
    List.fold_left
      (fun total (pc, (site : Emit.closure_site)) ->
        let n = Option.value ~default:0 (List.assoc_opt pc started) in
        match site with
        | Closure_built { captures } ->
            {
              total with
              built = total.built + n;
              captures = (if n = 0 then total.captures else add_built captures n total.captures);
            }
        | Closure_call -> { total with calls = total.calls + n }
        | Wrapper_bounce -> { total with bounces = total.bounces + n })
      { built = 0; captures = []; calls = 0; bounces = 0 }
      (Driver.closure_sites compiled)
  in
  { total with captures = List.sort compare total.captures }

let show_closure_counts counts =
  Printf.sprintf "built %d, captures [%s], calls %d, bounces %d" counts.built
    (String.concat "; "
       (List.map (fun (leaves, n) -> Printf.sprintf "%d leaves: %d" leaves n) counts.captures))
    counts.calls counts.bounces

(* The counting test of the block order.  sum's branch falls into its
   zero case, the recursive arm, so with the blocks chained an iteration
   is 5 instructions and one JEQI decides it; in
   SSA order the then arm follows the JEQI and the recursive arm pays a JMP
   besides.  The two runs, of 100 and 50 iterations, start exactly 150
   instructions fewer with the blocks chained, and the whole run is 762: 5
   for each of the 150 recursive iterations, JEQI and RET for each of the
   two final calls, 8 in main.  The calls are kept, since the figures count
   them. *)
let block_order_counts_hold runner =
  let text =
    "fun sum (n : int, acc : int) = if n = 0 then acc else sum (n - 1, acc + n)\n\
     fun main () = sum (100, 0) + sum (50, 0)\n"
  in
  let executed options =
    let _, started, _, _ = counted_run runner options ~what:"block order" text in
    List.fold_left (fun total (_, n) -> total + n) 0 started
  in
  let kept = { Driver.chosen with calls = Keep_calls } in
  let chained = executed kept in
  let in_ssa_order = executed { kept with order = Ssa_order } in
  if chained <> 762 || in_ssa_order - chained <> 150 then (
    Printf.eprintf
      "differential: the block order's loop ran %d instructions chained, %d in SSA order; \
       expected 762 and 150 more\n"
      chained in_ssa_order;
    exit 1)

(* The counting test of a loop's test written last: how many instructions
   fewer than with each test above its loop, which are the jumps.
   - One loop, of 100 passes, 1 and 0: 101 jumps back against 2 jumps in, since
     the loop of 0 is known to make no pass.
   - A loop in a loop, 4 passes with 0, 1, 2 and 3 inside: 6 jumps back in
     the inner and 4 in the outer, against 4 jumps in and 1.
   - Two jumps back to one test, 5 passes by each: 10 against 5 by the one
     that still jumps and 1 in. *)
let loop_test_counts_hold runner =
  let holds (what, text, fewer) =
    let executed order =
      let _, started, _, _ = counted_run runner { Driver.chosen with order } ~what text in
      List.fold_left (fun total (_, n) -> total + n) 0 started
    in
    let last = executed Tests_last and above = executed Chained in
    if above - last <> fewer then (
      Printf.eprintf
        "differential: %s ran %d instructions with each loop's test last and %d with it above; \
         expected %d fewer\n"
        what last above fewer;
      exit 1)
  in
  List.iter holds
    [
      ( "one loop",
        "fun f (n : int, a : int) = let fun go (i : int, a : int) = if i < n then \
         go (i + 1, a + i) else a in go (0, a) end\n\
         fun main () = f (100, 1) + f (1, 2) + f (0, 3)\n",
        99 );
      ( "one loop that ends where its counter equals its bound",
        "fun f (n : int, a : int) = let fun go (i : int, a : int) = if i = n then a \
         else go (i + 1, a + i) in go (0, a) end\n\
         fun main () = f (100, 1)\n",
        99 );
      ( "a loop in a loop",
        "fun f (n : int) = let fun outer (i : int, a : int) = if i < n then \
         let fun inner (j : int, a : int) = if j < i then inner (j + 1, a + j) \
         else outer (i + 1, a) in inner (0, a) end else a in outer (0, 1) end\n\
         fun main () = f 4\n",
        5 );
      ( "two jumps back to one test",
        "fun f (n : int, k : int) = let fun go (i : int, a : int) = if i < n then \
         (if i < k then go (i + 1, a + 3) else go (i + 1, a + i)) else a in go (0, 1) end\n\
         fun main () = f (10, 5)\n",
        4 );
    ]

(* The counting test of the constants that steps add to an index.  Each of 8
   passes reads two neighbors in an array of two-byte elements, an addition
   each, and a byte of a byte string, whose bit position is the shift of a sum
   and a move of the owner beside it. *)
let index_constants_hold runner =
  let text =
    "val table = Bytes.fromList [0w3, 0w1, 0w4, 0w1, 0w5, 0w9, 0w2, 0w6, 0w5, 0w3]\n\
     fun go (a : i16 array, i : int, s : int) = if i = 9 then s else go (a, i + 1, s \
     + I16.toInt (Array.sub (a, i - 1)) - I16.toInt (Array.sub (a, i + 1)) \
     + U8.toInt (Bytes.sub (table, i + 1)))\n\
     fun main () = go (Array.tabulate (10, I16.fromInt), 1, 0)\n"
  in
  let executed addresses =
    let _, started, _, _ =
      counted_run runner { Driver.chosen with addresses } ~what:"index constants" text
    in
    List.fold_left (fun total (_, n) -> total + n) 0 started
  in
  let inside = executed Constants_in_steps and apart = executed Constants_apart in
  let fewer = 8 * 5 in
  if apart - inside <> fewer then (
    Printf.eprintf
      "differential: %d instructions with the constants of indexes in steps and %d without; \
       expected %d fewer\n"
      inside apart fewer;
    exit 1)

(* The counting test of loops turned to hold their constant.  The words of a
   byte string, whose pass is the window load, the steps of the offset and
   the length, the sum, and the test.  Unturned a pass runs the JMP back
   too.  Of 100 passes and of none, the turned loop runs 100 fewer, and at
   each of its two entries a load of the constant and a jump to the test.
   Each other way to write a test above a constant turns too: 100 passes and
   one entry. *)
let held_bound_counts_hold runner =
  let bytes =
    "fun sum (b : bytes, a : int) = case b of <<x:u16, r:bytes>> => sum (r, a + U16.toInt x) \
     | _ => a\n\
     fun main () = sum (Bytes.buildHeap <<_:pad(1600)>>, 1) + sum (Bytes.buildHeap <<_:pad(8)>>, 1)\n"
  in
  let above test =
    Printf.sprintf
      "fun f (n : int, a : int) = if %s then f (n - 1, a + n) else a\nfun main () = f (103, 1)\n"
      test
  in
  let holds (what, text, fewer) =
    let executed loop_tests =
      let _, started, _, _ =
        counted_run runner
          { Driver.chosen with loop_tests; loop_constants = Load_at_uses }
          ~what text
      in
      List.fold_left (fun total (_, n) -> total + n) 0 started
    in
    let turned = executed Hold_bounds and kept = executed Keep_tests in
    if kept - turned <> fewer then (
      Printf.eprintf
        "differential: the loop of %s ran %d instructions with its constant held and %d without; \
         expected %d fewer\n"
        what turned kept fewer;
      exit 1)
  in
  List.iter holds
    (("the words of bytes", bytes, 96)
    :: List.map
         (fun test -> (test, above test, 98))
         [ "n > 3"; "n >= 4"; "3 < n"; "4 <= n"; "not (n < 4)"; "not (n <= 3)" ])

(* What a loop runs less for a constant it holds: the loads of each pass but
   the first, less those of the call that makes no pass.  A constant that a
   step names in an operand is left there, and so is one that only some passes
   read, one past the four load steps a loop may hold, and each in a loop whose
   call comes back to its function. *)
let held_constant_counts_hold runner =
  let holds (what, text, fewer) =
    let executed loop_constants =
      let _, started, _, _ =
        counted_run runner
          { Driver.chosen with loop_constants; calls = Keep_calls; first_tests = Test_in_callee }
          ~what text
      in
      List.fold_left (fun total (_, n) -> total + n) 0 started
    in
    let held = executed Load_before_loops and loaded = executed Load_at_uses in
    if loaded - held <> fewer then (
      Printf.eprintf
        "differential: the loop with %s ran %d instructions with its constants held and %d \
         without; expected %d fewer\n"
        what held loaded fewer;
      exit 1)
  in
  let ints =
    "fun go (n : int, a : int) = if n = 0 then a else go (n - 1, a + 3)\n\
     fun main () = if go (100, go (0, 1)) = 5 then 1 else 0\n"
  in
  let words step =
    Printf.sprintf
      "fun go (n : int, a : u32) = if n = 0 then a else go (n - 1, %s)\n\
       fun main () = if go (100, go (0, 0w1)) = 0w5 then 1 else 0\n"
      step
  in
  List.iter holds
    [
      ("constants of two loads and of one", words "U32.xorb (a * 0w3, 0wxedb88320)", 294);
      ("a constant an operand holds", ints, 0);
      ( "a constant that some passes read",
        words "if n = 50 then U32.xorb (a, 0wxedb88320) else a",
        0 );
      ("three constants of two loads, of which two fit",
        words "U32.xorb (U32.xorb (U32.xorb (a, 0wx10001), 0wx20003) * 0w5, 0wx70007)", 392);
      ( "a constant as a field of an object",
        "fun go (n : int, l) = if n = 0 then l else go (n - 1, 70001 :: l)\n\
         fun main () = List.length (go (100, nil))\n",
        98 );
      ( "a constant of a loop inside",
        "fun f (n : int, a : u32) =\n\
        \  let fun inner (i : int, a : u32) = if i = 0 then a else inner (i - 1, U32.xorb (a, 0wx10001))\n\
        \      fun outer (n : int, a) = if n = 0 then a else outer (n - 1, inner (5, a) + a)\n\
        \  in outer (n, a) end\n\
         fun main () = if f (10, 0w1) = 0w5 then 1 else 0\n",
        98 );
      ( "a constant beside a call",
        "fun g (n : int, a : u32) = if n = 0 then a else g (n - 1, a + a) + 0w1\n\
         fun go (n : int, a : u32) = if n = 0 then a else go (n - 1, U32.xorb (g (3, a), 0wx10001))\n\
         fun main () = if go (100, 0w1) = 0w5 then 1 else 0\n",
        98 );
      ( "a constant beside a call that comes back at once",
        "fun g (d : int, a : u32) : u32 =\n\
        \  if d = 0 then a\n\
        \  else\n\
        \    let fun go (i : int, t : u32) = if i = 0 then t else go (i - 1, U32.xorb (g (d - 1, t), 0wx10001))\n\
        \    in go (3, a) end\n\
         fun main () = if g (4, 0w1) = 0w5 then 1 else 0\n",
        0 );
      ( "a constant beside a call that comes back through another function",
        "fun g (d : int, a : u32) : u32 =\n\
        \  if d = 0 then a else let fun go (i : int, t : u32) = if i = 0 then t else go (i - 1, U32.xorb (h (d - 1, t), 0wx10001)) in go (3, a) end\n\
         and h (d, a) = g (d, a * 0w3) + 0w1\n\
         fun main () = if g (4, 0w1) + h (3, 0w2) = 0w5 then 1 else 0\n",
        0 );
      ( "a constant beside a call that comes back through a tail call",
        "fun g (d : int, a : u32) : u32 =\n\
        \  if d = 0 then a else let fun go (i : int, t : u32) = if i = 0 then t else go (i - 1, U32.xorb (h (d - 1, t), 0wx10001)) in go (3, a) end\n\
         and h (d, a) = if a = 0w9 then a else g (d, a)\n\
         fun main () = if g (4, 0w1) + h (3, 0w2) = 0w5 then 1 else 0\n",
        0 );
      ( "a constant beside a call that comes back through a function value",
        "datatype f = F of f * int * u32 -> u32\n\
         fun g (F h, d : int, a : u32) : u32 =\n\
        \  if d = 0 then a else let fun go (i : int, t : u32) = if i = 0 then t else go (i - 1, U32.xorb (h (F h, d - 1, t), 0wx10001)) in go (3, a) end\n\
         fun main () = if g (F g, 4, 0w1) = 0w5 then 1 else 0\n",
        0 );
    ]

(* The programs of the two families, each under neither and under each
   alone, and with functions copied: every one compiles and agrees.  With
   every call kept too, under both families and under each alone, since a
   copy's operands can be constants where the function's are its
   parameters. *)
let row_programs_hold runner =
  let builds =
    [
      kept;
      copies_alone;
      sequences;
      copies_of_sequences;
      branch_rows;
      addition_rows;
      ( "with only a test and its branch one step, every call kept",
        { as_written with additions = Load_constant } );
      ( "with only an added constant one step, every call kept",
        { as_written with branches = Compare_then_branch } );
      ("with a field added to apart", { Driver.chosen with field_sums = Add_apart });
    ]
  in
  let failures =
    List.filter_map
      (fun ({ name; answer; text } : Row_programs.program) ->
        match
          check ~refusal:Refusal_fails ~others:builds runner
            ~basis:(Basis.declarations ()) answer text
        with
        | Agreed _ -> None
        | No_verdict why -> Some (Printf.sprintf "%s: no verdict: %s" name why)
        | exception (Failed why | Failure why) -> Some (Printf.sprintf "%s: %s" name why))
      Row_programs.programs
  in
  if failures <> [] then (
    List.iter (fun why -> prerr_endline ("differential: " ^ why)) failures;
    exit 1);
  Printf.printf "differential: %d programs of tests and added constants agree under each build\n"
    (List.length Row_programs.programs)

(* [f] compares x with y, holds [count] values at once and only then
   branches: a test that is one step with its branch keeps x and y up to
   it, where its result is one slot.  Whatever [count] the off switch
   compiles, both families compile. *)
let full_frames_compile () =
  let text count =
    let value n = Printf.sprintf "      val v%d = k * %d + %d\n" n n n in
    let every = List.init count (fun n -> n + 1) in
    let sum operator =
      String.concat operator (List.map (fun n -> Printf.sprintf "v%d" n) every)
    in
    Printf.sprintf
      "fun f (x : int, y : int, k : int) =\n\
      \  let val below = x < y\n\
       %s  in if below then %s else %s end\n\
       fun main () = f (1, 2, 3) + f (4, 3, 2)\n"
      (String.concat "" (List.map value every))
      (sum " + ") (sum " - ")
  in
  let compiles options count =
    match Driver.program options ~path:"full.sml" (text count) with
    | Ok _ -> true
    | Error (Refused _) -> false
    | Error (Internal why) -> fail "a full frame, internal error: %s" why
  in
  let counts = List.init 16 (fun n -> 242 + n) in
  let off = List.filter (compiles without_rows) counts in
  let on = List.filter (compiles Driver.chosen) counts in
  if off = [] || List.compare_lengths off counts = 0 || on <> off then (
    Printf.eprintf
      "differential: of 242 to 257 values held up to a branch, %d counts compile off and %d on\n"
      (List.length off) (List.length on);
    exit 1)

(* A straight line of int and i64 values, near a frame's bound in words,
   each addition using up its operands, so words of one and of two free
   and fill in an order [seed] fixes. *)
let crowded_frame seed =
  let random = Random.State.make [| seed |] in
  let draw bound = Random.State.int random bound in
  let lines = Buffer.create 4096 in
  let made = ref 0 in
  let define body =
    incr made;
    let name = Printf.sprintf "v%d" !made in
    Printf.bprintf lines " val %s = %s\n" name body;
    name
  in
  let fresh source = define (Printf.sprintf "%s * %d" source (2 + draw 200)) in
  let take values =
    let at = draw (List.length values) in
    (List.nth values at, List.filteri (fun index _ -> index <> at) values)
  in
  let ints = ref (List.init (172 + draw 10) (fun _ -> fresh "k")) in
  let longs = ref (List.init 36 (fun _ -> fresh "j")) in
  let int_sum () =
    let a, rest = take !ints in
    let b, rest = take rest in
    let sum = define (a ^ " + " ^ b) in
    ints := sum :: rest
  in
  for _ = 1 to 120 do
    match draw 6 with
    | 0 when List.compare_length_with !longs 4 > 0 ->
        let a, rest = take !longs in
        let b, rest = take rest in
        let sum = define (a ^ " + " ^ b) in
        longs := sum :: rest;
        ints := fresh "k" :: !ints;
        ints := fresh "k" :: !ints
    | 1 ->
        int_sum ();
        int_sum ();
        longs := fresh "j" :: !longs
    | 2 ->
        int_sum ();
        ints := fresh "k" :: !ints
    | _ ->
        let a, rest = take !ints in
        let sum = define (Printf.sprintf "%s + %d" a (1 + draw 300)) in
        ints := sum :: rest
  done;
  Printf.sprintf
    "fun f (k : int, j : i64) : int * i64 =\n let\n%s in (%s, %s) end\n\
     fun main () = let val (a, _) = f (3, 4) val (c, _) = f (4, 5) in a + c end\n"
    (Buffer.contents lines)
    (String.concat " + " !ints)
    (String.concat " + " !longs)

(* Crowded frames in which a constant added in one step would leave a later
   value no room, where the off switch leaves it some: under both families
   and under that one each is built again without either, so to what the
   off switches build.  No value is used again in any of them: the builds that
   give up the families give that up too. *)
let crowded_seeds = [ 34; 143 ]

(* A function that keeps four refs of 70 leaves over a loop, more values than a
   frame has slots, and computes one product twice in the loop. *)
let wide_refs =
  let each f = String.concat ", " (List.init 70 f) in
  let ref_ r = Printf.sprintf "val r%d = ref (%s)" r (each (fun i -> Printf.sprintf "n + %d" ((70 * r) + i))) in
  let read r =
    Printf.sprintf "let val (%s) = !r%d in %s end" (each (Printf.sprintf "a%d")) r
      (String.concat " + " (List.init 70 (Printf.sprintf "a%d")))
  in
  Printf.sprintf
    "fun f (n : int) =\n\
    \  let %s val i = ref 0 val sum = ref 0 in\n\
    \    while !i < n do\n\
    \      (sum := !sum + n * n; sum := !sum - n * n + !i;\n\
    \       if !i = 5 then r0 := (%s) else (); i := !i + 1);\n\
    \    !sum + %s\n\
    \  end\n\
     fun main () = f 9 + f 10\n"
    (String.concat " " (List.init 4 ref_))
    (each (Printf.sprintf "n * %d"))
    (String.concat " + " (List.init 4 read))

(* Refs whose values fill a frame are objects again, and what they hold is
   loaded again after each join and each write of its type.  Nothing else is
   given up. *)
let wide_refs_compile () =
  let built options =
    match Driver.program options ~path:"wide.sml" wide_refs with
    | Ok compiled -> runner_input compiled
    | Error (Refused texts) -> fail "wide refs are refused: %s" (String.concat "; " texts)
    | Error (Internal why) -> fail "wide refs, internal error: %s" why
  in
  let objects =
    { Driver.chosen with
      refs = Keep_refs; flat_refs = Keep_objects; objects = By_type_alone;
      forwarding = Read_after_joins }
  in
  if not (same_runner_input (built Driver.chosen) (built objects)) then
    fail "wide refs give up more than being values, or fit a frame";
  if same_runner_input (built objects) (built { objects with repeats = Compute_again }) then
    fail "wide refs use no value again, so they test no order of the builds"

(* Sums whose operands fill a frame where a sum does not are made where the
   program makes them, and nothing else is given up. *)
let crowded_sums_compile () =
  let every sep piece = String.concat sep (List.init 140 piece) in
  let text =
    Printf.sprintf
      "fun h (r : u32 array, n : int) =\n\
      \  let\n%s\n\
      \  in if n = 5 then 0w1 else %s end\n\
       fun main () = U32.toInt (U32.andb (h (Array.array (300, 0w7), 1), 0wxffff))\n"
      (every "\n" (fun n ->
           Printf.sprintf "    val w%d = Array.sub (r, n + %d) + Array.sub (r, n + %d)" n (2 * n)
             ((2 * n) + 1)))
      (every " + " (Printf.sprintf "w%d"))
  in
  let built options =
    match Driver.program options ~path:"sums.sml" text with
    | Ok compiled -> runner_input compiled
    | Error (Refused texts) -> fail "crowded sums are refused: %s" (String.concat "; " texts)
    | Error (Internal why) -> fail "crowded sums, internal error: %s" why
  in
  let in_place = { Driver.chosen with sinking = Sink_loads; jumps = Jump_as_written } in
  if not (same_runner_input (built Driver.chosen) (built in_place)) then
    fail "crowded sums give up more than their place, or fit a frame"

(* Ten objects of 28 fields, each matched on its own way, where each of 26
   arms reads one field and all are read where the arms meet: a load in every
   arm for every field puts a branch out of reach, so each field is loaded
   once, above the arms. *)
let joined_matches =
  let each count sep piece = String.concat sep (List.init count piece) in
  let field q i = Printf.sprintf "a%d_%d" q i in
  let way q =
    Printf.sprintf "(let val z = case k of %s | _ => 0w9 in U32.xorb (z, %s) end)"
      (each 26 " | " (fun i -> Printf.sprintf "%d => %s * 0w%d" i (field q i) (i + q + 2)))
      (each 28 " + " (field q))
  in
  Printf.sprintf
    "datatype t = E | T of %s\n\
     fun f (%s, j : int, k : int) = (case j of %s | _ => %s)\n\
    \  | f (%s) = 0w0 : u32\n\
     fun make (s : u32) = T (%s)\n%s\n\
     fun loop (i, a, %s) =\n\
    \  if i = 40 then a else loop (i + 1, a * 0w3 + f (%s, i mod 11, i), %s, x0)\n\
     fun main () = U32.toInt (U32.andb (loop (0, 0w0, %s), 0wxffff))\n"
    (each 28 " * " (fun _ -> "u32"))
    (each 10 ", " (fun q -> Printf.sprintf "T (%s)" (each 28 ", " (field q))))
    (each 9 " | " (fun q -> Printf.sprintf "%d => %s" q (way q)))
    (way 9)
    (each 12 ", " (fun _ -> "_"))
    (each 28 ", " (Printf.sprintf "s + 0w%d"))
    (each 10 "\n" (fun q -> Printf.sprintf "val y%d = make 0w%d" q (q * 7)))
    (each 10 ", " (Printf.sprintf "x%d"))
    (each 10 ", " (Printf.sprintf "x%d"))
    (each 9 ", " (fun q -> Printf.sprintf "x%d" (q + 1)))
    (each 10 ", " (Printf.sprintf "y%d"))

(* Two objects of 130 fields, every one read in each of five arms and none in
   a sixth: held above the arms the fields fill a frame, so each arm loads
   its own. *)
let wide_match =
  let fields = List.init 130 Fun.id in
  let each sep piece = String.concat sep (List.map piece fields) in
  let sum = each " + " (Printf.sprintf "a%d") ^ " + " ^ each " + " (Printf.sprintf "b%d") in
  let object_ first = each ", " (fun i -> Printf.sprintf "0w%d" (first + i)) in
  Printf.sprintf
      "datatype t = E | T of %s\n\
       fun f (T (%s), T (%s), k : int) = (case k of %s | _ => 0w9)\n\
      \  | f (_, _, _) = 0w0 : u32\n\
       val x = T (%s)\nval y = T (%s)\n\
       fun loop (i, a, x, y) = if i = 10 then a else loop (i + 1, a + f (x, y, i), y, x)\n\
       fun main () = U32.toInt (U32.andb (loop (0, 0w0, x, y), 0wxffff))\n"
      (each " * " (fun _ -> "u32"))
      (each ", " (Printf.sprintf "a%d")) (each ", " (Printf.sprintf "b%d"))
      (String.concat " | " (List.init 5 (fun n -> Printf.sprintf "%d => 0w%d * (%s)" n (n + 2) sum)))
      (object_ 0) (object_ 3)

(* Two objects of 140 fields, each read in its own arms past a build or a
   vector made: loaded above that they fill a frame. *)
let matches_past_a_build made =
  let each sep piece = String.concat sep (List.init 140 piece) in
  let sum x = each " + " (Printf.sprintf "%s%d" x) in
  Printf.sprintf
    "datatype t = E | T of %s\n\
     fun f (p as T (%s), q as T (%s), k : int) =\n\
    \  let val made = %s in\n\
    \    case k of 0 => (%s, p, q, made) | 1 => (%s, q, p, made) | _ => (0w9, p, q, made)\n\
    \  end\n\
    \  | f (p, q, k) = (0w0 : u32, p, q, %s)\n\
     fun make (s : u32) = T (%s)\n\
     val x = make 0w1\nval y = make 0w5\n\
     fun loop (i, a, x, y) =\n\
    \  if i = 6 then a else let val (b, x, y, m) = f (x, y, i mod 3) in loop (i + 1, a * 0w3 + b, y, x) end\n\
     fun main () = U32.toInt (U32.andb (loop (0, 0w0, x, y), 0wxffff))\n"
    (each " * " (fun _ -> "u32"))
    (each ", " (Printf.sprintf "a%d")) (each ", " (Printf.sprintf "b%d"))
    made (sum "a") (sum "b") made
    (each ", " (Printf.sprintf "s + 0w%d"))

let wide_matches_compile () =
  List.iter
    (fun (what, text) ->
      match Driver.program Driver.chosen ~path:"wide.sml" text with
      | Ok _ -> ()
      | Error (Refused texts) -> fail "%s is refused: %s" what (String.concat "; " texts)
      | Error (Internal why) -> fail "%s, internal error: %s" what why)
    [ ("a wide match read in five arms", wide_match);
      ("wide matches read past their arms", joined_matches);
      ("a wide match read past a build", matches_past_a_build "Bytes.buildHeap <<(U32.fromInt k):u32>>");
      ( "a wide match read past a vector",
        matches_past_a_build "Vector.tabulate (3, fn i => i + k)" ) ]

let crowded_frames_compile () =
  List.iter
    (fun seed ->
      let built what options =
        match Driver.program { options with repeats = Compute_again } ~path:"crowded.sml" (crowded_frame seed) with
        | Ok compiled -> runner_input compiled
        | Error (Refused _) -> fail "the crowded frame %d is refused %s" seed what
        | Error (Internal why) -> fail "a crowded frame, internal error: %s" why
      in
      let off = built "with both families off" without_rows in
      List.iter
        (fun (what, options) ->
          if not (same_runner_input off (built what options)) then
            fail "the crowded frame %d has room %s, so it tests no second build" seed what)
        [
          ("with both families on", Driver.chosen);
          ( "with an added constant one step",
            { without_rows with additions = Add_constant } );
        ])
    crowded_seeds

(* The counting tests of the two families.  An iteration of the loop is the
   test, the addition and the jump back.  Off, the test is a copy, a load,
   LT and JNZ and the addition a load and ADDO.  Each family alone takes
   its own steps away in each of the 8 iterations and the test besides in
   the last, which leaves the loop. *)
let row_counts_hold runner =
  let text =
    "fun loop (i : int) : int = if i < 8 then loop (i + 1) else i\n\
     fun main () = loop 0\n"
  in
  let executed branches additions =
    let _, started, _, _ =
      counted_run runner { Driver.chosen with branches; additions; loop_constants = Load_at_uses }
        ~what:"loop of rows" text
    in
    List.fold_left (fun total (_, n) -> total + n) 0 started
  in
  let off = executed Compare_then_branch Load_constant in
  let saved =
    [
      off - executed Compare_and_branch Load_constant;
      off - executed Compare_then_branch Add_constant;
      off - executed Compare_and_branch Add_constant;
    ]
  in
  let expected = [ 9 * 3; 8; (9 * 3) + 8 ] in
  if saved <> expected then (
    Printf.eprintf "differential: the loop of rows saves [%s] steps of %d; expected [%s]\n"
      (String.concat "; " (List.map string_of_int saved))
      off
      (String.concat "; " (List.map string_of_int expected));
      exit 1)

(* [started_of opcodes compiled started]: how many of the instructions
   [compiled]'s run started, of [started], are of [opcodes]. *)
let started_of (opcodes : Isa.opcode list) compiled started =
  let code = (Driver.sections compiled).code_section in
  List.fold_left
    (fun total (pc, n) ->
      match Instruction.decode code ~pc with
      | Ok instruction when List.mem instruction.opcode opcodes -> total + n
      | Ok _ -> total
      | Error _ -> fail "a counted program's code does not decode at %d" pc)
    0 started

(* Every instruction that takes room for an object but BUILDR, a build in
   a region. *)
let allocating : Isa.opcode list =
  [ Opcode_build; Opcode_reserve; Opcode_alloc; Opcode_allocn; Opcode_allocr; Opcode_allocrn;
    Opcode_tryallocrn ]

(* The counting test of a build: a frame of four fields built [turns]
   times in a region.  The least a build of instructions of fixed length
   takes is a reserve, a write a field and a seal, 6 steps here, with the
   load of the length the reserve reads, a check for each of the two
   fields narrower than their type and the reversal of the little-endian
   one, whose operand lives on and so is copied first.  A turn is those 11
   steps, the 4 of its region, whose limit is loaded and which gives 0,
   and the 3 of its loop.  Nothing else is allocated. *)
let build_counts_hold runner =
  let run turns =
    let text =
      Printf.sprintf
        "fun go (n : int, a : u8, c : u16, d : u32) = if n = 0 then 0 else\n\
        \  (region r limit 64 in\n\
        \     let val b = Bytes.buildIn (r, <<a:u4, a:u4, c:u16le, d:u32>>) in 0 end end;\n\
        \   go (n - 1, a, c, d))\n\
         fun main () = let val x : u8 array = Array.array (1, 0w5)\n\
        \  val y : u16 array = Array.array (1, 0w6) val z : u32 array = Array.array (1, 0w7)\n\
        \  in go (%d, Array.sub (x, 0), Array.sub (y, 0), Array.sub (z, 0)) end\n"
        turns
    in
    let compiled, started, _, _ = counted_run runner Driver.chosen ~what:"build" text in
    let total = List.fold_left (fun total (_, n) -> total + n) 0 started in
    let of_opcodes opcodes = started_of opcodes compiled started in
    [
      of_opcodes [ Opcode_buildr ]; of_opcodes [ Opcode_put ]; of_opcodes [ Opcode_seal ];
      of_opcodes [ Opcode_fitu ]; of_opcodes [ Opcode_rev ];
      of_opcodes allocating;
      total;
    ]
  in
  let turns = List.map2 (fun more fewer -> more - fewer) (run 20) (run 10) in
  let expected = List.map (fun count -> 10 * count) [ 1; 4; 1; 2; 1; 0; 17 ] in
  if turns <> expected then (
    let shown counts = String.concat "; " (List.map string_of_int counts) in
    Printf.eprintf "differential: ten turns of a build's loop count [%s]; expected [%s]\n"
      (shown turns) (shown expected);
    exit 1)

(* The counting tests of texts.  Using a literal builds nothing, wherever
   it stands.  A comparison reads the two texts four bytes at a time up to
   the first that differ and none after them, whatever their lengths: two
   loads for each four bytes equal before them and two for them.  A
   validation loads each four bytes of ASCII once, and no byte more than
   twice.  A text or a value of bytes of a size known before its bytes is one
   allocation, that of a float too, and one character's text none.  The equality of texts of two sizes loads nothing, and that with a
   literal is the match on it.  Joining two
   texts allocates once, whatever their sizes.  A match on literals reads each window of the text once. *)
let string_counts_hold runner =
  let expect ?(allocations = 0) name ~loads ~steps text =
    let compiled, started, work, _ = counted_run runner Driver.chosen ~what:name text in
    let built = started_of (Opcode_buildr :: allocating) compiled started in
    let total = List.fold_left (fun total (_, n) -> total + n) 0 started in
    Printf.printf "differential: counts of %s: %d loads, %d steps\n" name work.window_loads total;
    if built <> allocations || work.window_loads <> loads || total > steps then (
      Printf.eprintf
        "differential: the counts of %s: %d allocations, %d window loads, %d steps; expected %d \
         allocations, %d loads and at most %d steps\n"
        name built work.window_loads total allocations loads steps;
      exit 1)
  in
  let long c = String.make 400 c in
  let compare a b =
    Printf.sprintf
      "fun main () = case String.compare (%S, %S) of LESS => 1 | EQUAL => 2 | GREATER => 3\n" a b
  in
  expect "literals used" ~loads:0 ~steps:1157
    "fun go (n : int, s : string, h : int) = if n = 0 then h + size s\n\
    \  else go (n - 1, if n mod 2 = 0 then \"even\" else \"odd\", h + size s)\n\
     fun main () = go (100, \"start\", 0)\n";
  expect "a comparison that differs at its first byte" ~loads:2 ~steps:40
    (compare ("a" ^ long 'x') ("b" ^ long 'x'));
  expect "a comparison that differs at its tenth byte" ~loads:6 ~steps:96
    (compare ("123456789a" ^ long 'x') ("123456789b" ^ long 'x'));
  expect "a comparison of 32 equal bytes" ~loads:16 ~steps:247
    (compare (String.make 32 'q') (String.make 32 'q'));
  let equal a b =
    Printf.sprintf
      "val a = %S\nval b = %S\nfun main () = if a = b then 1 else if a <> b then 2 else 3\n" a b
  in
  expect "the equality of texts of two sizes" ~loads:0 ~steps:36 (equal (long 'x') (long 'x' ^ "x"));
  expect "the equality of one text of 32 bytes" ~loads:0 ~steps:19
    (equal (String.make 32 'q') (String.make 32 'q'));
  (* The cut loads the bytes at its two ends. *)
  expect "the equality of 32 equal bytes at two places" ~loads:(2 + 16) ~steps:159
    (Printf.sprintf
       "val a = %S\nval b = %S\n\
        fun main () = let val b = substring (b, 0, 32) in if a = b then 1 else 2 end\n"
       (String.make 32 'q')
       (String.make 32 'q' ^ "-"));
  let against_literal name condition =
    expect name ~loads:1 ~steps:11
      (Printf.sprintf
         "val texts = [\"PULL\"]\n\
          fun main () = case texts of s :: _ => if %s then 1 else 2 | [] => 9\n"
         condition)
  in
  against_literal "a text matched with a literal" "(case s of \"PULL\" => true | _ => false)";
  against_literal "a text equal to a literal" "s = \"PULL\"";
  let joined name pieces =
    expect name ~allocations:1 ~loads:0 ~steps:22
      (Printf.sprintf
         "val pieces = [%s]\n\
          fun main () = case pieces of a :: b :: _ => size (a ^ b) | _ => ~1\n"
         (String.concat ", " (List.map (Printf.sprintf "%S") pieces)))
  in
  joined "two texts joined" [ "abc"; "defgh" ];
  joined "a text joined to the empty one" [ "abc"; "" ];
  expect "three texts of a list joined" ~allocations:1 ~loads:0 ~steps:60
    "val pieces = [\"abc\", \"\", \"defgh\"]\nfun main () = size (String.concat pieces)\n";
  expect "bytes from a list of 20" ~allocations:1 ~loads:0 ~steps:195
    "val ten : u8 list = [0w1, 0w2, 0w3, 0w4, 0w5, 0w6, 0w7, 0w8, 0w9, 0w10]\n\
     val twenty = ten @ ten\nfun main () = Bytes.length (Bytes.fromList twenty)\n";
  expect "20 characters to a text" ~allocations:1 ~loads:5 ~steps:334
    "val held = explode \"01234567890123456789\"\nfun main () = size (implode held)\n";
  expect "a character to a text" ~loads:2 ~steps:54
    "fun f (c : char) = size (str c)\nfun main () = f #\"x\"\n";
  expect "three texts joined with a separator" ~allocations:1 ~loads:0 ~steps:76
    "val pieces = [\"abc\", \"\", \"defgh\"]\nfun main () = size (String.concatWith \", \" pieces)\n";
  let number name structure x ~steps =
    expect ("the text of " ^ name) ~allocations:1 ~loads:0 ~steps
      (Printf.sprintf "val held = [%s]\nfun main () = size (%s.toString (hd held))\n" x structure)
  in
  number "an int of one digit" "Int" "7" ~steps:83;
  number "the least int" "Int" "~2147483648" ~steps:299;
  number "the least i64" "I64" "(~9223372036854775808 : i64)" ~steps:525;
  number "the greatest u64" "U64" "(0wxFFFFFFFFFFFFFFFF : u64)" ~steps:382;
  number "a real" "Real" "3.14159" ~steps:1424;
  number "a real of the longest text" "Real" "~1.2345678901234567E~300" ~steps:1691;
  number "an f32" "F32" "(3.14159 : f32)" ~steps:1146;
  expect "bytes copied" ~allocations:1 ~loads:0 ~steps:12
    "val b = Bytes.fromList [0w1, 0w2, 0w3]\nfun main () = Bytes.length (Bytes.copyHeap b)\n";
  let validated name bytes ~loads ~steps =
    expect name ~loads ~steps
      (Printf.sprintf
         "val b = Bytes.buildHeap <<%s>>\n\
          fun main () = case String.fromBytes b of SOME s => size s | NONE => ~1\n"
         (String.concat ", "
            (List.map
               (fun byte -> Printf.sprintf "%d:u8" (Char.code byte))
               (List.of_seq (String.to_seq bytes)))))
  in
  validated "the validation of 33 bytes of ASCII" ~loads:9 ~steps:234 (String.make 33 'a');
  validated "the validation of 16 characters of two bytes" ~loads:40 ~steps:926
    (String.concat "" (List.init 16 (fun _ -> "\xC3\xA9")));
  expect "a match on six literals of one length" ~loads:1 ~steps:15
    "fun f (s : string) = case s of \"GET \" => 1 | \"PUT \" => 2 | \"POST\" => 3 | \"HEAD\" => 4\n\
    \  | \"PUSH\" => 5 | \"PULL\" => 6 | _ => 0\n\
     val texts = [\"PULL\"]\n\
     fun main () = case texts of s :: _ => f s | [] => 9\n"

(* The work of a build of a frame: a header, a payload of a computed size,
   zeros of a computed size and a little-endian checksum, counted as that
   of ten more turns of a loop.  A turn makes one reserve, one seal and no
   other allocation; four writes of integers, one copy of the payload, a
   chunk for its 5 bytes, and one step for the zeros.  Its 31 steps are
   those 8; 3 tests of the sizes and the load of a max; the size times 8,
   which its max keeps in [int], a copy and a shift in place; the constant widths before the payload, one
   addition, and the test of the payload's length; the sum of the two
   computed widths; the constant width before the checksum, one addition,
   and the 3 steps of the test that it starts on a byte; one more addition
   for the length; the reversal, with a copy; the 4 of its region and the 3
   of its loop.  None copies the three words of the payload's view, which
   the build reads where they lie. *)
let run_build_counts_hold runner =
  let run turns =
    let text =
      Printf.sprintf
        "fun put (r : region, a : u8, c : u16, d : bytes, n : int, z : int) =\n\
        \  Bytes.buildIn (r, <<a:u8, c:u16, d:bytes(n max 512), _:pad(z), a:u8, c:u16le>>)\n\
         fun go (k : int, a : u8, c : u16, d : bytes, n : int, z : int) = if k = 0 then 0 else\n\
        \  (region r limit 64 in let val b = put (r, a, c, d, n, z) in 0 end end;\n\
        \   go (k - 1, a, c, d, n, z))\n\
         fun main () = let val x : u8 array = Array.array (1, 0w5)\n\
        \  val y : u16 array = Array.array (1, 0w6)\n\
        \  val n : int array = Array.array (1, 5) val z : int array = Array.array (1, 16)\n\
        \  val c = Array.sub (y, 0)\n\
        \  in\n\
        \    go (%d, Array.sub (x, 0), c, Bytes.buildHeap <<c:u16, 7:u24>>, Array.sub (n, 0),\n\
        \        Array.sub (z, 0))\n\
        \  end\n"
        turns
    in
    let compiled, started, _, _ = counted_run runner constants_at_uses ~what:"build of runs" text in
    let of_opcodes opcodes = started_of opcodes compiled started in
    [
      of_opcodes [ Opcode_buildr ]; of_opcodes [ Opcode_put ]; of_opcodes [ Opcode_putv ];
      of_opcodes [ Opcode_putz ]; of_opcodes [ Opcode_seal ]; of_opcodes [ Opcode_mulo ];
      of_opcodes [ Opcode_addo ];
      of_opcodes
        [ Opcode_build; Opcode_reserve; Opcode_alloc; Opcode_allocn; Opcode_allocr;
          Opcode_allocrn; Opcode_tryallocrn ];
      List.fold_left (fun total (_, n) -> total + n) 0 started;
    ]
  in
  let turns = List.map2 (fun more fewer -> more - fewer) (run 20) (run 10) in
  let expected = List.map (fun count -> 10 * count) [ 1; 4; 1; 1; 1; 0; 1; 0; 30 ] in
  if turns <> expected then (
    let shown counts = String.concat "; " (List.map string_of_int counts) in
    Printf.eprintf "differential: ten turns of a loop that builds runs count [%s]; expected [%s]\n"
      (shown turns) (shown expected);
    exit 1)

(* The counting test of a concatenation: what ten more parts of [bytes] bytes
   add to one.  The least a part takes with no instruction that walks a list
   is, in the loop that copies, the test of the list, the load of the
   view's three words in one step, that of the tail, and one copy, whose
   chunks after the first show in the fuel alone;
   and in the loop that adds the lengths the test of the list, the loads of
   the length and of the tail, the shift to bytes, the addition, and the test of
   the limit, whose constant takes two steps to load.  Each loop's test is
   written last, so neither jumps back.  A part adds no reservation and no byte is copied twice. *)
let concat_counts_hold runner =
  let holds_in (destination : Build_programs.destination) =
    let reserve, other_reserve =
      match destination with
      | In_heap -> (Isa_types.Opcode_build, Isa_types.Opcode_buildr)
      | In_region -> (Opcode_buildr, Opcode_build)
    in
    let steps = 12 in
    let run ~times ~parts ~bytes =
      let compiled, started, work, _ =
        counted_run runner constants_at_uses ~what:"concatenation"
          (Build_programs.concatenation destination ~times ~parts ~bytes)
      in
      let of_opcodes opcodes = started_of opcodes compiled started in
      let creations : Isa.opcode list =
        [ other_reserve; Opcode_reserve; Opcode_alloc; Opcode_allocn; Opcode_allocr;
          Opcode_allocrn; Opcode_tryallocrn ]
      in
      [
        of_opcodes [ reserve ]; of_opcodes [ Opcode_seal ]; of_opcodes creations;
        of_opcodes [ Opcode_putv ]; List.fold_left (fun total (_, n) -> total + n) 0 started;
        work.fuel;
      ]
    in
    let less = List.map2 (fun more fewer -> more - fewer) in
    let once ~parts ~bytes = less (run ~times:2 ~parts ~bytes) (run ~times:1 ~parts ~bytes) in
    let ten_more ~bytes = less (once ~parts:30 ~bytes) (once ~parts:20 ~bytes) in
    (* A copy starts once however long it is: each chunk after its first shows
       in the fuel alone, at the price of the first. *)
    let short = ten_more ~bytes:0 in
    let copy = (Isa.opcode_info Opcode_putv).cost in
    let holds ~bytes ~chunks =
      let expected =
        List.map (fun n -> 10 * n) [ 0; 0; 0; 1; steps ]
        @ [ List.nth short 5 + (10 * (chunks - 1) * copy) ]
      in
      let one = List.filteri (fun i _ -> i < 3) (once ~parts:20 ~bytes) in
      let added = ten_more ~bytes in
      if added <> expected || one <> [ 1; 1; 0 ] then (
        let shown counts = String.concat "; " (List.map string_of_int counts) in
        Printf.eprintf
          "differential: a concatenation of 20 parts of %d bytes makes [%s], and ten more parts \
           count [%s]; expected [%s]\n"
          bytes (shown one) (shown added) (shown expected);
        exit 1)
    in
    let chunk = Isa.bulk_chunk * Image.word_bytes in
    holds ~bytes:0 ~chunks:1;
    holds ~bytes:5 ~chunks:1;
    holds ~bytes:chunk ~chunks:1;
    holds ~bytes:(chunk + 1) ~chunks:2;
    holds ~bytes:(3 * chunk) ~chunks:3
  in
  List.iter holds_in [ In_heap; In_region ]

(* The counting test of [Vector.concat]: what one concatenation of [parts]
   vectors of [elements] integers starts.  It makes one array and no other
   object, reads and writes each element once, and takes five steps for an
   element: the two accesses, two additions and the loop's test. *)
let vector_concat_counts_hold runner =
  let run ~times ~parts ~elements =
    let compiled, started, _, _ =
      counted_run runner Driver.chosen ~what:"concatenation of vectors"
        (Vector_programs.concatenation ~times ~parts ~elements)
    in
    let of_opcodes opcodes = started_of opcodes compiled started in
    [
      of_opcodes [ Opcode_allocn ];
      of_opcodes
        [ Opcode_reserve; Opcode_alloc; Opcode_allocr; Opcode_allocrn; Opcode_tryallocrn ];
      of_opcodes [ Opcode_freeze ]; of_opcodes [ Opcode_lde; Opcode_ldew ];
      of_opcodes [ Opcode_ste; Opcode_stew ];
      List.fold_left (fun total (_, n) -> total + n) 0 started;
    ]
  in
  let less = List.map2 (fun more fewer -> more - fewer) in
  let once ~parts ~elements =
    less (run ~times:2 ~parts ~elements) (run ~times:1 ~parts ~elements)
  in
  let holds what counts expected =
    if counts <> expected then (
      let shown counts = String.concat "; " (List.map string_of_int counts) in
      Printf.eprintf "differential: %s starts [%s]; expected [%s]\n" what (shown counts)
        (shown expected);
      exit 1)
  in
  let without_steps = List.filteri (fun i _ -> i < 5) in
  holds "a concatenation of 6 vectors of 10 elements"
    (without_steps (once ~parts:6 ~elements:10))
    [ 1; 0; 1; 60; 60 ];
  holds "a concatenation of 6 empty vectors"
    (without_steps (once ~parts:6 ~elements:0))
    [ 1; 0; 1; 0; 0 ];
  holds "ten more elements in each of 6 vectors"
    (less (once ~parts:6 ~elements:20) (once ~parts:6 ~elements:10))
    [ 0; 0; 0; 60; 60; 60 * 5 ]

(* Programs that divide by zero in a function, with what the stop shows, each
   place its line and its function: with every call kept, and with copies. *)
let stopping_programs =
  let part = "fun part (x : int, y : int) = x div y\n" in
  let same places = (places, places) in
  [
    ( "at a call that returns",
      part ^ "fun main () =\n  part (6, 2) +\n  part (3, 0)\n",
      same [ (1, "part"); (4, "main") ] );
    ( "at a call in tail position",
      part ^ "fun main () =\n  if part (6, 2) > 2\n  then part (3, 0)\n  else 0\n",
      same [ (1, "part") ] );
    ( "through two copies",
      part
      ^ "fun both (x : int, y : int) =\n  part (x, y) +\n  part (x, 1)\n\
         fun main () =\n  both (6, 2) +\n  both (3, 0)\n",
      same [ (1, "part"); (3, "both"); (7, "main") ] );
    ( "through a tail call of a copy in a copy",
      part
      ^ "fun half (x : int, y : int) =\n  part (x, y)\n\
         fun main () =\n  half (6, 2) +\n  half (3, 0) +\n  part (1, 1)\n",
      same [ (1, "part"); (6, "main") ] );
    ( "at the end of a function built in place at a call that returns",
      part
      ^ "fun main () =\n  let fun once (x : int, y : int) =\n    part (x, y)\n\
        \  in once (3, 0) + part (6, 2) end\n",
      same [ (1, "part"); (4, "once") ] );
    ( "in a loop copied at the end of a copy",
      "fun down (n : int, y : int) = if n = 0 then 1 div y else down (n - 1, y)\n\
       fun go (y : int) =\n  down (3, y)\n\
       fun main () =\n  go 1 +\n  go 0 +\n  down (1, 1)\n",
      same [ (1, "down"); (6, "main") ] );
    (* The loop is too large to be copied at two calls in any build. *)
    ( "in a call kept at the end of a copy",
      "fun down (n : int, y : int) = if n = 0 then 1 div y"
      ^ String.concat "" (List.init 100 (fun _ -> " + n"))
      ^ " else down (n - 1, y)\n\
       fun go (y : int) =\n  down (3, y)\n\
       fun main () =\n  go 1 +\n  go 0 +\n  down (1, 1)\n",
      ([ (1, "down"); (6, "main") ], [ (1, "down"); (3, "go"); (6, "main") ]) );
  ]

(* Programs that divide by zero in a [fn] given to a loop: with the [fn] as
   written, which is called through a value, and given as code, copied or not.
   The first place is one, the division in the [fn], whose code has one name
   in every build.  Where the loop applies the [fn] at two places it is a
   function in each build and the places are the same; where it applies it at
   one, the code is built there and the application makes no call. *)
let stopping_codes =
  let main = "fun main () =\n  let val y = !(ref 0) in\n  loop (fn x =>\n    x div y,\n    4) end\n" in
  let same places = (places, places) in
  [
    ( "in code applied by calls that return",
      "fun loop (f : int -> int, n) = 1 +\n  f n +\n  f (n - 1)\n" ^ main,
      same [ (7, "fn"); (2, "loop") ] );
    ( "in code applied in a guard",
      "fun loop (f : int -> int, n) = case n\n  of m if f m > 0 =>\n  1\n  | _ => 2\n" ^ main,
      same [ (8, "fn"); (2, "loop") ] );
    ( "in code applied by tail calls",
      "fun loop (f : int -> int, n) =\n  if n > 3 then f n\n  else f (f (n - 1))\n" ^ main,
      same [ (7, "fn") ] );
    ( "in a function given with an argument missing",
      "fun loop (f : int -> int, n) = 1 +\n  f n +\n  f (n - 1)\nfun part y x =\n  x div y\n\
       fun main () =\n  loop (part (!(ref 0)), 4)\n",
      same [ (5, "part"); (2, "loop") ] );
    ( "in code at the second round of a loop its function passes it on in",
      "fun loop (f : int -> int, n) =\n  if f n > 9 then 1\n  else loop (f, n - 1)\n\
       fun main () =\n  let val y = !(ref 3) in\n  loop (fn x =>\n    6 div (x - y),\n    4) end\n",
      ([ (7, "fn"); (2, "loop") ], [ (7, "fn") ]) );
    ( "in code at the second round of calls that return and pass it on",
      "fun loop (f : int -> int, n) =\n  f n +\n  loop (f, n - 1)\n\
       fun main () =\n  let val y = !(ref 3) in\n  loop (fn x =>\n    6 div (x - y),\n    4) end\n",
      ([ (7, "fn"); (2, "loop"); (3, "loop") ], [ (7, "fn"); (3, "loop") ]) );
    ( "in code built where it is applied",
      "fun loop (f : int -> int, n) =\n  1 +\n  f n\n" ^ main,
      ([ (7, "fn"); (3, "loop") ], [ (7, "fn") ]) );
  ]

let lines places =
  List.map
    (fun (place : Place.t) ->
      (place.span.start.line, Core_name.func_name place.written_in))
    places

(* Fails unless [program], built with [options], stops at the places
   [expected]. *)
let expect_stop runner name program options expected =
  let text places =
    String.concat ", " (List.map (fun (line, name) -> Printf.sprintf "%d in %s" line name) places)
  in
  match Driver.program options ~path:"stop.sml" program with
  | Error (Refused why) -> fail "a stop %s is refused: %s" name (String.concat "; " why)
  | Error (Internal why) -> fail "a stop %s, internal error: %s" name why
  | Ok compiled when options.closures <> Keep_closures && not (Driver.gives_code compiled) ->
      fail "a stop %s: no function is given as code" name
  | Ok compiled -> (
      match stop_shown compiled (snd (run_vm_working runner compiled)) with
      | Some (places, false) when lines places = expected -> ()
      | Some (places, _) ->
          fail "a stop %s shows lines %s; expected %s" name (text (lines places)) (text expected)
      | None -> fail "a stop %s does not fault" name)

let stops_hold runner =
  let built_with builds (name, program, (kept, chosen)) =
    expect_stop runner name program as_written kept;
    List.iter (fun options -> expect_stop runner name program options chosen) builds
  in
  let copied : Driver.options = { as_written with calls = Copy_calls generous } in
  List.iter (built_with [ copied ]) stopping_programs;
  List.iter
    (built_with [ snd code_alone; { copied with closures = Give_code Mono.chosen_figures } ])
    stopping_codes

(* The counting test of copies for calls: a callee of one operation called
   three times runs three calls with every call kept, and none with its
   copies.  Each call then costs nothing but its operation: the CALL, the
   RET and the moves beside them are gone.  So for a call in a guard, which
   the tree of its match tries on several paths. *)
let copied_calls_hold runner =
  let text =
    "fun step (x : int, y : int) = x * y\n\
     fun main () = let val r = ref 3 in step (step (!r, 5), step (!r, 7)) + 1 end\n"
  in
  let calls calls =
    let compiled, started, _, returned =
      counted_run runner { Driver.chosen with calls } ~what:"copied calls" text
    in
    (started_of [ Opcode_call ] compiled started, returned)
  in
  let kept, answer = calls Keep_calls in
  let copied, same = calls (Copy_calls Inlining.chosen_figures) in
  if kept <> 3 || copied <> 0 || answer <> same then (
    Printf.eprintf
      "differential: a small callee's calls ran %d CALLs kept and %d copied; expected 3 and none\n"
      kept copied;
    exit 1);
  let guarded =
    "fun small (x : int) = x < 9\n\
     fun pick (m : int, n : int) = case (m, n) of (1, 1) => 1 | (m, _) if small m => 2 | (_, 2) => 3 | _ => 4\n\
     fun main () = let val r = ref 1 in pick (!r, 1) + 10 * pick (!r, 2) + 100 * pick (!r + 10, 2)\n\
    \  + 1000 * pick (!r + 10, 5) end\n"
  in
  let calls calls =
    let compiled, started, _, returned =
      counted_run runner { Driver.chosen with calls } ~what:"calls in a guard" guarded
    in
    (started_of [ Opcode_call ] compiled started, returned)
  in
  let kept, answer = calls Keep_calls in
  let copied, same = calls (Copy_calls Inlining.chosen_figures) in
  if kept <> 7 || copied <> 0 || answer <> same || answer <> [ 4321 ] then (
    Printf.eprintf
      "differential: a guard's calls ran %d CALLs kept and %d copied, for %s; expected 7, none and 4321\n"
      kept copied (words_text answer);
    exit 1)

(* The counting test of first tests made at the calls: of the 15 calls of a
   Fibonacci function that the program makes, 8 return at the test, which
   the function makes in 15 frames and its callers make for 7. *)
let first_tests_hold runner =
  let text =
    "fun fib (n : int) : int = if n < 2 then n else fib (n - 1) + fib (n - 2)\n\
     fun main () = fib 5 + 1\n"
  in
  let calls first_tests =
    let compiled, started, _, returned =
      counted_run runner { Driver.chosen with first_tests } ~what:"first tests" text
    in
    (started_of [ Opcode_call ] compiled started, returned)
  in
  let whole, answer = calls Test_in_callee in
  let split, same = calls (Test_at_call Inlining.chosen_figures) in
  if whole <> 15 || split <> 7 || answer <> same then (
    Printf.eprintf
      "differential: a tree of calls ran %d CALLs with its test in the callee and %d with it at \
       the call; expected 15 and 7\n"
      whole split;
    exit 1)

(* Two loops of one function, which two calls enter with its loops kept and
   none with each copied. *)
let copied_loops_hold runner =
  let text =
    "fun sum (n : int, a : int) = if n = 0 then a else sum (n - 1, a + n)\n\
     fun main () = sum (10, 0) + sum (20, 5)\n"
  in
  let calls loops =
    let figures = { Inlining.chosen_figures with small = 0; loops } in
    let compiled, started, _, returned =
      counted_run runner { Driver.chosen with calls = Copy_calls figures } ~what:"copied loops" text
    in
    (started_of [ Opcode_call ] compiled started, returned)
  in
  let kept, answer = calls 0 in
  let copied, same = calls Inlining.chosen_figures.loops in
  if kept <> 2 || copied <> 0 || answer <> same then (
    Printf.eprintf
      "differential: two loops of one function ran %d CALLs kept and %d copied; expected 2 and none\n"
      kept copied;
    exit 1)

(* A loop of 40 passes reads the length of its array before the first, be the
   array given to the function or captured by the closure that loops. *)
let known_lengths_hold runner =
  let given =
    "fun main () =\n\
    \  let val a = Array.tabulate (40, fn i => i)\n\
    \      fun go (a, i, s) = if i >= Array.length a then s else go (a, i + 1, s + Array.sub (a, i))\n\
    \  in go (if Array.sub (a, 1) = 1 then a else Array.array (2, 1), 0, 0) end\n"
  in
  let captured =
    "fun total (a : int array) = fn (k : int) =>\n\
    \  let fun go (i, s) = if i >= Array.length a then s else go (i + 1, s + Array.sub (a, i))\n\
    \  in go (0, k) end\n\
     fun run (fs, s) = case fs of [] => s | f :: rest => run (rest, f s)\n\
     fun main () = run ([total (Array.tabulate (40, fn i => i)), fn s => s], 0)\n"
  in
  let reads text lengths =
    let compiled, started, _, returned =
      counted_run runner { Driver.chosen with lengths } ~what:"known lengths" text
    in
    (started_of [ Opcode_len ] compiled started, returned)
  in
  let check what text =
    let each, answer = reads text Read_each_time in
    let once, same = reads text Reuse_lengths in
    if each <> once + 40 || answer <> same || answer <> [ 780 ] then (
      Printf.eprintf
        "differential: a loop of 40 passes over an array %s ran %d LENs as written and %d with \
         lengths known, for %s; expected 40 fewer and 780\n"
        what each once (words_text answer);
      exit 1)
  in
  check "given" given;
  check "captured" captured

(* Functions as code and copies in one program: code is given where the core
   program is made, and calls get their copies in what that made, never the
   other way round.  Each program with its calls run, closures built and calls
   through a value, under functions as code alone, copies alone and both. *)
let code_and_copies runner =
  let each =
    "fun each (f : int -> unit, n) =\n\
    \  let fun go i = if i < n then (f i; go (i + 1)) else () in go 0 end\n"
  in
  let programs =
    [
      (* [add] holds the loop and the code given to it, and is copied with
         both: each copy applies its own. *)
      ( "a code applied in a loop of a copied function",
        each
        ^ "fun add (r : int ref, k : int) = each (fn i => r := !r + i * k, 3)\n\
           fun main () = let val r = ref 0 val s = ref 1 in\n\
          \  add (r, 2); add (s, 5); add (r, 7); !r * 100 + !s end\n",
        ([ 3; 0; 0 ], [ 0; 3; 9 ], [ 0; 0; 0 ]) );
      (* [on] hands its parameter on, so it takes a value; its copy names the
         [fn] at the call of [each], which has been decided by then. *)
      ( "a call that would give code in a copy alone",
        each
        ^ "fun on (f : int -> unit, n) = each (f, n + 1)\n\
           fun main () = let val r = ref 0 val k = !(ref 2) in\n\
          \  on (fn i => r := !r + i * k, 2); on (fn i => r := !r * i + k, 3); !r end\n",
        ([ 2; 2; 7 ], [ 0; 2; 7 ], [ 0; 2; 7 ]) );
      (* The code is called at two places and gets a copy at each. *)
      ( "a code copied where it is applied",
        "fun twice (f : int -> int, n : int) = f n * f (n + 1)\n\
         fun main () = let val k = !(ref 3) in twice (fn x => x - k, 9) end\n",
        ([ 2; 0; 0 ], [ 0; 1; 2 ], [ 0; 0; 0 ]) );
      (* [app] passes its parameter on in tail position and [sum] in a call that
         returns, one for each round but the last, which the first call makes. *)
      ( "a code its function passes on to itself",
        "fun app (f : int -> unit, n) = if n = 0 then () else (f n; app (f, n - 1))\n\
         fun sum (f : int -> int, n) = if n = 0 then 0 else f n + sum (f, n - 1)\n\
         fun main () = let val r = ref 0 val k = !(ref 3) in\n\
        \  app (fn i => r := !r + i * k, 3); sum (fn i => i * !r, 4) end\n",
        ([ 4; 0; 0 ], [ 4; 2; 7 ], [ 4; 0; 0 ]) );
    ]
  in
  let counts options text =
    let compiled, started, _, returned = counted_run runner options ~what:"code and copies" text in
    let sites kind =
      List.fold_left
        (fun total (pc, site) ->
          if kind site then total + Option.value ~default:0 (List.assoc_opt pc started) else total)
        0 (Driver.closure_sites compiled)
    in
    ( [
        started_of [ Opcode_call ] compiled started;
        sites (function Emit.Closure_built _ -> true | Closure_call | Wrapper_bounce -> false);
        sites (function Emit.Closure_call -> true | Closure_built _ | Wrapper_bounce -> false);
      ],
      returned )
  in
  let copied : Driver.options = { as_written with calls = Copy_calls generous } in
  List.iter
    (fun (name, text, (code, copies, both)) ->
      let _, answer = counts as_written text in
      List.iter
        (fun (what, options, expected) ->
          let got, returned = counts options text in
          if returned <> answer then fail "%s, %s, gives another answer" name what;
          if got <> expected then
            let text counts = String.concat ", " (List.map string_of_int counts) in
            fail "%s, %s: calls, closures and calls of them %s; expected %s" name what (text got)
              (text expected))
        [
          ("functions as code", snd code_alone, code);
          ("copies", copied, copies);
          ("both", { copied with closures = Give_code Mono.chosen_figures }, both);
        ])
    programs

(* What the later passes make of a copy, counted as instructions run.  A
   comparison a function gives is one step with the caller's branch on it,
   where the call kept gives a bool that the caller tests again.  A field a
   copy's match binds is loaded where the caller uses it, not where the
   caller has no use for it.  A number that a constant argument settles is
   computed by the build: a rotation by a constant is two shifts by
   constants and their union.  A word widened only to be cut again loads no
   high word. *)
let copies_meet_later_passes runner =
  (* a ref that is an object hides what it holds from the ranges *)
  let objects = { Driver.chosen with refs = Keep_refs } in
  let ran options what text opcodes =
    let compiled, started, _, returned = counted_run runner options ~what text in
    (List.map (fun opcode -> started_of opcode compiled started) opcodes, returned)
  in
  let copies = Inlining.Copy_calls Inlining.chosen_figures in
  let expect what counts expected =
    if counts <> expected then (
      let text counts = String.concat ", " (List.map string_of_int counts) in
      Printf.eprintf "differential: %s ran %s; expected %s\n" what (text counts) (text expected);
      exit 1)
  in
  let compared =
    "fun less (x : int, y : int) = x < y\n\
     fun main () =\n\
     \  let val r = ref 3 in\n\
     \    (if less (!r, 5) then 1 else 2) + (if less (!r, 2) then 10 else 20)\n\
     \  end\n"
  in
  let tests : Isa.opcode list list =
    [ [ Opcode_call ]; [ Opcode_jlt; Opcode_jlti ]; [ Opcode_lt; Opcode_jnz ] ]
  in
  let kept, answer =
    ran { objects with calls = Keep_calls } "a comparison called" compared tests
  in
  let copied, same = ran { objects with calls = copies } "a comparison copied" compared tests in
  expect "two calls of a comparison, kept" kept [ 2; 0; 4 ];
  expect "two calls of a comparison, copied" copied [ 0; 2; 0 ];
  let matched =
    "datatype node = Node of int * int * next\n\
     and next = End | Next of node\n\
     fun parts (n : node) = case n of Node (a, b, _) => (a, b)\n\
     fun pick (n : node) = let val (a, b) = parts n in if a > 0 then b else 0 end\n\
     fun swap (n : node) = let val (a, b) = parts n in if a > 0 then 0 else b end\n\
     fun main () =\n\
     \  let val r = ref 0 in pick (Node (!r, 5, End)) + swap (Node (!r + 1, 9, End)) end\n"
  in
  let loads : Isa.opcode list list = [ [ Opcode_call ]; [ Opcode_ldf ] ] in
  let options : Driver.options =
    { objects with calls = copies; repeats = Compute_again; forwarding = Read_after_joins;
      fields = Fields_apart }
  in
  let early, also =
    ran { options with sinking = Keep_places } "a match copied" matched loads
  in
  let sunk, again = ran options "a match copied, its loads sunk" matched loads in
  expect "two matches copied, every field loaded" early [ 0; 6 ];
  expect "two matches copied, each field at its use" sunk [ 0; 4 ];
  let rotated =
    "fun rotate (x : u32, n : u32) = U32.orb (U32.shiftLeft (x, n), U32.shiftRight (x, 0w32 - n))\n\
     fun main () = let val r = ref 0wx80000001 in U32.toInt (rotate (!r, 0w5)) end\n"
  in
  let steps : Isa.opcode list list =
    [ [ Opcode_sub ]; [ Opcode_shlv; Opcode_shrv ]; [ Opcode_shl; Opcode_shr ] ]
  in
  let computed, rotation =
    ran { options with ranges = Ignore_ranges } "a rotation copied" rotated steps
  in
  let settled, same_rotation = ran options "a rotation copied, its count known" rotated steps in
  expect "a rotation copied" computed [ 1; 1; 1 ];
  expect "a rotation copied, its count known" settled [ 0; 0; 2 ];
  let folded =
    "fun low (x : u32) = U8.truncate (U32.toLarge x)\n\
     fun same (x : u32) = U32.truncate (U32.toLarge x)\n\
     fun main () = let val r = ref 0wx8001fe in\n\
     \  U8.toInt (low (!r)) + U32.toInt (same (!r)) end\n"
  in
  let steps : Isa.opcode list list = [ [ Opcode_li ]; [ Opcode_zext ] ] in
  let widened, number =
    ran { options with ranges = Ignore_ranges } "a word widened and cut" folded steps
  in
  let direct, same_number = ran options "a word cut" folded steps in
  expect "a word widened and cut" widened [ 3; 1 ];
  expect "a word cut" direct [ 1; 1 ];
  (* The steps of [text]'s run with no range of an integer used, and with
     them. *)
  let counted what text (steps : Isa.opcode list list) ~computed ~settled =
    let plain, answer = ran { options with ranges = Ignore_ranges } what text steps in
    let short, same = ran options what text steps in
    expect (what ^ ", computed") plain computed;
    expect what short settled;
    if answer <> same then (
      prerr_endline ("differential: ranges changed the answer of " ^ what);
      exit 1)
  in
  counted "a quotient and a remainder by a power of two"
    "fun f (x : int) = x div 65536 + x mod 65536\n\
     fun main () = let val r = ref 1234567 in f (!r) end\n"
    [ [Opcode_div; Opcode_mod]; [Opcode_li; Opcode_lih]; [Opcode_sar; Opcode_zext] ]
    ~computed:[ 2; 4; 0 ] ~settled:[ 0; 2; 2 ];
  counted "a fixed-point number halved"
    "fun f (x : int) = Int.fromLarge (Int.toLarge x * 32768 div 65536)\n\
     fun main () = let val r = ref 1234567 in f (!r) end\n"
    [ [Opcode_mulo64; Opcode_div64; Opcode_fits64]; [Opcode_sar] ]
    ~computed:[ 3; 1 ] ~settled:[ 0; 1 ];
  counted "a product that cannot overflow"
    "fun f (x : int) = Int.fromLarge (Int.toLarge x * 3276 div 65536)\n\
     fun main () = let val r = ref 1234567 in f (!r) end\n"
    [ [Opcode_mulo64; Opcode_fits64]; [Opcode_mul64] ]
    ~computed:[ 2; 0 ] ~settled:[ 0; 1 ];
  counted "a high word"
    "fun f (x : int) = U32.toInt (U32.truncate (U64.shiftRight (U64.fromInt x * 0wx9E3779B97F4A7C15, 0w32)) mod 0w97)\n\
     fun main () = let val r = ref 1234567 in f (!r) end\n"
    [ [Opcode_shr64] ]
    ~computed:[ 1 ] ~settled:[ 0 ];
  if
    answer <> same || also <> again || rotation <> same_rotation || number <> same_number
  then (
    prerr_endline "differential: a pass after the copies changed an answer";
    exit 1)

(* The counting test of where a chain of blocks starts.  check's inner
   switch, on the left subtree, reaches two blocks that come before its
   own in SSA order (its listing in test_emit): the Empty case's, and the
   recursive case's, through a block that only goes on to it.  Chains
   started at the first unplaced block would put both before it, and each
   of the four calls would take one jump back: to the Empty case in the
   three calls on Node (Empty, Empty), to the recursive case in the one on
   the outer tree, 55 instructions in all.  Started at the inner switch's
   block, which no block goes on to, both cases follow their predecessors
   and the run is 51, with every field loaded at its match.  With each
   loaded at its first use it is 43: the three calls whose left subtree is
   Empty do not load the right one, and the branch to the Node case goes
   to that case's block itself, where the edge's loads ended in a jump to
   it in each of the four calls; and since check cannot collect, the outer
   tree's right subtree is loaded after the call on the left one, straight
   into the slot that the next call reads it from, with no move. *)
let chain_start_counts_hold runner =
  let text =
    "datatype tree = Empty | Node of tree * int * tree\n\
     fun check (Node (Empty, _, _)) = 1\n\
    \  | check (Node (left, _, right)) = 1 + check left + check right\n\
    \  | check Empty = 0\n\
     fun main () = check (Node (Node (Empty, 1, Empty), 2, Node (Empty, 3, Empty))) + \
     check (Node (Empty, 4, Empty))\n"
  in
  let executed sinking =
    let _, started, _, _ =
      counted_run runner
        { Driver.chosen with
          sinking; constructions = Build_each; first_tests = Test_in_callee;
          fields = Fields_apart }
        ~what:"chain start" text
    in
    List.fold_left (fun total (_, n) -> total + n) 0 started
  in
  let at_the_match = executed Keep_places and at_first_use = executed Sink in
  if at_the_match <> 55 || at_first_use <> 47 then (
    Printf.eprintf
      "differential: the nested match ran %d instructions with its fields loaded at the match \
       and %d at their first use; expected 55 and 47\n"
      at_the_match at_first_use;
    exit 1)

(* The comparisons [compiled]'s run made: the instructions it started, of
   [started], that compare two integers. *)
let comparisons =
  started_of
    [ Opcode_eq; Opcode_eq64; Opcode_lt; Opcode_ltu; Opcode_lt64; Opcode_ltu64; Opcode_jeq;
      Opcode_jeqi; Opcode_jlt; Opcode_jlti ]

(* The counting test of sizes: what ten more turns of a match start.  The
   two sizes of a header read one nibble, so each lies in [int] whatever it
   holds.  Neither they nor the places after them take a 64-bit step, the
   product they share is one shift, and a turn compares the loop's count,
   the length of the static fields, the size that can be negative and the
   length left for the fields; a comparison that one above it settles is not
   made again. *)
let size_counts_hold runner =
  let run turns =
    let text =
      Printf.sprintf
        "fun f (b : bytes) = case b of\n\
        \  <<_:u4, w:u4, _:bytes(w * 4 - 20), _:bytes(w * 4), x:u8, _:bytes>> => U8.toInt x\n\
        \  | _ => 0\n\
         fun go (n : int, h : int, b : bytes) = if n = 0 then h else go (n - 1, h + f b, b)\n\
         fun main () = go (%d, 0, Bytes.buildHeap <<0x46:u8, _:pad(224), 9:u8, 7:u16>>)\n"
        turns
    in
    let compiled, started, _, returned =
      counted_run runner Driver.chosen ~what:"size" text
    in
    if returned <> [ 9 * turns ] then fail "a counted size program gives another value";
    let wide =
      started_of
        [ Opcode_addo64; Opcode_subo64; Opcode_mulo64; Opcode_shl64; Opcode_lt64;
          Opcode_ltu64; Opcode_eq64 ]
        compiled started
    in
    [
      wide;
      started_of [ Opcode_mulo; Opcode_mul ] compiled started;
      started_of [ Opcode_shl ] compiled started;
      comparisons compiled started;
    ]
  in
  let turns = List.map2 (fun more fewer -> more - fewer) (run 20) (run 10) in
  let expected = List.map (fun count -> 10 * count) [ 0; 0; 3; 4 ] in
  if turns <> expected then (
    let shown counts = String.concat "; " (List.map string_of_int counts) in
    Printf.eprintf "differential: ten turns of a size's match count [%s]; expected [%s]\n"
      (shown turns) (shown expected);
    exit 1)

(* The counting test of `=` on two texts of 16 characters.  One text
   compared with itself loads none of its bytes; an equal copy loads every
   word of both; texts that differ in the first word load that word of
   each, and two sizes load nothing. *)
let text_equality_counts_hold runner =
  let expect what other loads answer =
    let text =
      Printf.sprintf
        "fun main () =\n\
        \  let val a = Array.fromList [\"abcdefghijklmnop\", %s]\n\
        \  in if Array.sub (a, 0) = Array.sub (a, 1) then 1 else 0 end\n"
        other
    in
    let _, _, work, returned = counted_run runner Driver.chosen ~what text in
    if work.window_loads <> loads || returned <> [ answer ] then (
      Printf.eprintf "differential: %s loaded %d windows and gave %s; expected %d\n" what
        work.window_loads (words_text returned) loads;
      exit 1)
  in
  expect "a text and itself" "\"abcdefghijklmnop\"" 0 1;
  (* Two loads are the cut's own, of the bytes at its two ends. *)
  expect "a text and an equal one elsewhere" "substring (\"abcdefghijklmnop-\", 0, 16)" (8 + 2) 1;
  expect "texts that differ at once" "\"xbcdefghijklmnop\"" 2 0;
  expect "texts of two sizes" "\"abcdefghijklmnopq\"" 0 0

(* The counting tests of window loads.  Each program matches one subject
   once, and its run's window loads, owner resolutions and range tests,
   which the interpreter counts, and its comparisons are at most the
   figures, which state the least each match needs, and never one for each
   field: the telemetry header's five fields with a value in one window of
   48 bits, its body a view; a u64 at bit 1, which nine bytes hold, in one;
   a byte on each side of a payload that is only borrowed in one, the
   same for two subjects that differ only in the payload; a pad field
   spanned by the window of the fields around it; and a run of two
   matching literals cut as one value and compared once, the length
   compared once besides.  The figures are upper bounds; a run that counts
   no load, or no comparison where one is stated, fails as uncounted.
   Every bit each match loads reaches its value, the payload as a view
   whose length is compared, so a lowering that loads less than it must
   fails too.  The comparisons are of the whole run, main's included. *)
let window_counts_hold runner =
  let expect name ?comparisons:most text ~loads ~value =
    let compiled, started, work, returned = counted_run runner Driver.chosen ~what:name text in
    let made = comparisons compiled started in
    let counts =
      Printf.sprintf "%d loads, %d resolutions, %d range tests, %d comparisons"
        work.window_loads work.owner_resolutions work.range_tests made
    in
    let above =
      work.window_loads > loads || work.owner_resolutions > loads || work.range_tests > loads
      || Option.fold ~none:false ~some:(fun most -> made > most) most
    in
    let counted = work.window_loads > 0 && Option.fold ~none:true ~some:(fun _ -> made > 0) most in
    if above || (not counted) || returned <> [ value ] then (
      Printf.eprintf
        "differential: the window counts of %s: %s, returned %s; expected at least one load \
         and at most %d loads, resolutions and range tests%s, returned %08x (none counted: \
         a runner that does not count)\n"
        name counts (words_text returned) loads
        (Option.fold ~none:"" ~some:(Printf.sprintf ", %d comparisons") most)
        value;
      exit 1);
    Printf.printf "differential: window counts of %s: %s\n" name counts
  in
  expect "the telemetry header"
    {|val frame = Bytes.buildHeap <<0xA7:u8, 0x25:u8, 0:u8, 2:u8, 0x34:u8, 0x12:u8, 0xAA:u8, 0xBB:u8>>
fun f (b : bytes) =
  case b of
    <<0xA7:u8, 1:u3, flags:u5, n:u16, t:i16le, body:bytes(n max 512)>> =>
      U8.toInt flags + U16.toInt n + I16.toInt t
  | _ => 0
fun main () = f frame
|}
    ~loads:1 ~value:4667;
  expect "a u64 at bit 1"
    {|val frame = Bytes.buildHeap <<1:u8, 2:u8, 3:u8, 4:u8, 5:u8, 6:u8, 7:u8, 8:u8, 9:u8>>
fun f (b : bytes) =
  case b of <<_:u1, x:u64, _:bits>> => if x = 0wx020406080A0C0E10 then 1 else 2 | _ => 0
fun main () = f frame
|}
    ~loads:1 ~value:1;
  List.iter
    (fun (subject, payload) ->
      expect
        ("a payload only borrowed, " ^ subject)
        ("val frame = Bytes.buildHeap <<1:u8, " ^ payload ^ ", 6:u8>>\n"
        ^ {|fun f (x : bytes) =
  case x of <<a:u8, body:bytes(4), b:u8>> => (U8.toInt a, body, U8.toInt b)
  | _ => (0, x, 0)
fun main () =
  let val (a, body, b) = f frame
  in a * 256 + b + (case body of <<_:bytes(4)>> => 1000 | _ => 0) end
|}
        )
        ~loads:1 ~value:1262)
    [ ("the first subject", "2:u8, 3:u8, 4:u8, 5:u8"); ("the second", "9:u8, 9:u8, 9:u8, 9:u8") ];
  expect "a pad field"
    {|val frame = Bytes.buildHeap <<1:u8, 0xFF:u8, 0xFF:u8, 6:u8>>
fun f (b : bytes) =
  case b of <<a:u8, _:pad(16), c:u8>> => U8.toInt a * 256 + U8.toInt c | _ => 0
fun main () = f frame
|}
    ~loads:1 ~value:262;
  expect "a run of matching literals"
    {|val frame = Bytes.buildHeap <<0xA7:u8, 0x25:u8, 7:u8>>
fun f (b : bytes) = case b of <<0xA7:u8, 0x25:u8, x:u8>> => U8.toInt x | _ => 0
fun main () = f frame
|}
    ~comparisons:2 ~loads:1 ~value:7

(* The counting tests of parses, each of one input: exactly the loads, and
   the comparisons of the whole run.  A ref, kept an object, hides the input's
   length, which the ranges would know of a constant.

   A complete telemetry frame makes one load and four comparisons: the
   length with the end of the header, the run of literals, the size with
   its [max], and the length with the end of the body; the arm's own match
   makes the fifth.  The size is read from an unsigned field, so none
   compares it with zero.  A frame cut inside the body makes the same
   four.  One cut inside the length field makes two loads and six
   comparisons: the length with the end of the header, with the end of each
   literal and with that of the length field, and the value of each
   literal.  Three lengths before what they size share one comparison of
   the input's length, beside the one with the end of the lengths; the
   arm's own match makes the third. *)
let parse_counts_hold runner =
  let expect name text ~value ~loads ~compared =
    let options = { Driver.chosen with refs = Keep_refs } in
    let compiled, started, work, returned = counted_run runner options ~what:name text in
    let made = comparisons compiled started in
    if work.window_loads <> loads || made <> compared || returned <> [ value ] then (
      Printf.eprintf
        "differential: %s: %d loads and %d comparisons, returned %s; expected %d, %d and %08x\n" name
        work.window_loads made (words_text returned) loads compared value;
      exit 1);
    Printf.printf "differential: the loads and comparisons of %s hold\n" name
  in
  let telemetry frame =
    Printf.sprintf
      {|val frame = Bytes.buildHeap <<%s>>
fun f (b : bytes) =
  parse b with <<0xA7:u8, 1:u3, flags:u5, n:u16, t:i16le, body:bytes(n max 512)>> of
    Done used => used + U8.toInt flags + U16.toInt n + I16.toInt t
      + (case body of <<_:bytes(2)>> => 1 | _ => 0)
  | Need k => 1000 + k
  | Bad (_, offset) => 2000 + offset
fun main () = let val r = ref frame in f (!r) end
|}
      (String.concat ", " (List.map (Printf.sprintf "%d:u8") frame))
  in
  expect "a parse of a telemetry frame" (telemetry [ 0xA7; 0x25; 0; 2; 0x34; 0x12; 0xAA; 0xBB ])
    ~value:(64 + 5 + 2 + 0x1234 + 1) ~loads:1 ~compared:5;
  expect "a parse of a frame cut in its body" (telemetry [ 0xA7; 0x25; 0; 2; 0x34; 0x12; 0xAA ])
    ~value:1008 ~loads:1 ~compared:4;
  expect "a parse of a frame cut in its length field" (telemetry [ 0xA7; 0x25; 0 ]) ~value:1024
    ~loads:2 ~compared:6;
  expect "a parse of three lengths and what they size"
    {|val frame = Bytes.buildHeap <<1:u8, 0:u8, 2:u8, 7:u8, 8:u8, 9:u8>>
fun f (b : bytes) =
  parse b with <<x:u8, y:u8, z:u8, p:bytes(x), q:bytes(y), r:bytes(z)>> of
    Done used => used + (case r of <<_:bytes(2)>> => 1 | _ => 0)
  | Need k => 1000 + k
  | Bad (_, offset) => 2000 + offset
fun main () = let val r = ref frame in f (!r) end
|}
    ~value:49 ~loads:1 ~compared:3

(* The counting tests of matches over one view, with the loads and content
   checks of its rows shared and with each rule making its own: exactly the
   figures, which are what each match needs, the comparisons those of the
   whole run, whose subject a ref, kept an object, hides the length of.  The
   loop over [n] bytes compares the length [n + 1] times and loads [n] bytes
   either way.  Two clauses that differ in one literal load
   their prefix once and compare its length once where they share, and load
   it twice where they do not.  A clause that needs more input than the
   first compares the length before it reads past the byte the first
   established, over an owner that ends there.  A header's literals, its
   rule's guard and its block read one load.  A pin before a run of literals
   leaves the byte it read to be tested alone, loaded once.  Fields of one
   number that differ in byte order or in place share nothing.  Clauses that
   each test two bytes of their own make a tree past the work limit where
   they share, so the match is compiled as each clause makes its own: a
   load and a comparison for each clause whose first test fails, two of
   each for the one that matches, and the length's comparison. *)
let shared_counts_hold runner =
  let expect name text ~value counts =
    List.iter
      (fun (bit_tests, setting, loads, compared) ->
        let options = { Driver.chosen with bit_tests; refs = Keep_refs } in
        let compiled, started, work, returned = counted_run runner options ~what:name text in
        let made = comparisons compiled started in
        if work.window_loads <> loads || made <> compared || returned <> [ value ] then (
          Printf.eprintf
            "differential: %s, %s: %d loads and %d comparisons, returned %s; expected %d, %d \
             and %08x\n"
            name setting work.window_loads made (words_text returned) loads compared value;
          exit 1))
      counts;
    Printf.printf "differential: the loads and comparisons of %s hold\n" name
  in
  let both (shared_loads, shared_compared) (own_loads, own_compared) :
      (Match_compile.bit_tests * string * int * int) list =
    [
      (Shared, "bit tests shared", shared_loads, shared_compared);
      (Each_rule, "each rule making its own", own_loads, own_compared);
    ]
  in
  expect "the loop over bytes"
    {|val frame = Bytes.buildHeap <<1:u8, 2:u8, 3:u8, 4:u8, 5:u8>>
fun sum (b : bytes, n : int) =
  case b of <<x:u8, rest:bytes>> => sum (rest, n + U8.toInt x) | <<>> => n
fun main () = sum (frame, 0)
|}
    ~value:15
    (both (5, 6) (5, 6));
  expect "two clauses of one prefix"
    {|val frame = Bytes.buildHeap <<7:u8, 1:u8, 9:u8>>
fun f (b : bytes) =
  case b of
    <<t:u8, 0:u8, _:bytes>> => U8.toInt t
  | <<t:u8, 1:u8, _:bytes>> => 100 + U8.toInt t
  | _ => 0
fun main () = let val r = ref frame in f (!r) end
|}
    ~value:107
    (both (1, 3) (2, 3));
  expect "a clause that needs more input"
    {|val frame = Bytes.buildHeap <<5:u8>>
fun f (b : bytes) =
  case b of <<0:u8, _:bytes>> => 1 | <<a:u8, b:u8>> => U8.toInt a + U8.toInt b | _ => 3
fun main () = let val r = ref frame in f (!r) end
|}
    ~value:3
    (both (1, 3) (1, 3));
  expect "a header read by its guard and its block"
    {|val frame = Bytes.buildHeap <<0xA7:u8, 0x25:u8, 0:u8, 2:u8, 0x34:u8, 0x12:u8, 0xAA:u8>>
fun f (b : bytes) =
  case b of
    <<0xA7:u8, 1:u3, flags:u5, n:u16, t:i16le, _:bytes>> if U16.toInt n = 2 =>
      U8.toInt flags + U16.toInt n + I16.toInt t
  | _ => 0
fun main () = let val r = ref frame in f (!r) end
|}
    ~value:4667
    (both (1, 3) (1, 3));
  expect "fields of one place and two byte orders"
    {|val frame = Bytes.buildHeap <<1:u8, 2:u8, 2:u8>>
fun f (b : bytes) =
  case b of
    <<x:u16, 2:u8, _:bytes>> if U16.toInt x > 600 => U16.toInt x
  | <<x:u16le, 2:u8, _:bytes>> => U16.toInt x
  | _ => 0
fun main () = let val r = ref frame in f (!r) end
|}
    ~value:513
    (both (2, 4) (2, 4));
  expect "fields of one number and two places"
    {|val frame = Bytes.buildHeap <<5:u8, 3:u8, 9:u8>>
fun f (b : bytes) =
  case b of
    <<_:u16, 3:u8, _:bytes>> => 1
  | <<x:u8, 3:u8, _:bytes>> => U8.toInt x
  | _ => 0
fun main () = let val r = ref frame in f (!r) end
|}
    ~value:5
    (both (2, 3) (2, 3));
  expect "a pin before a run of literals"
    {|val frame = Bytes.buildHeap <<1:u8, 2:u8>>
fun f (b : bytes, p : u8) =
  case b of <<^p:u8, _:bytes>> => 1 | <<1:u8, 2:u8, _:bytes>> => 2 | _ => 3
fun main () = let val r = ref frame val p : u8 ref = ref 0 in f (!r, !p) end
|}
    ~value:2
    (both (2, 5) (2, 4));
  let rules = 12 in
  let clause i =
    let byte j = if j mod rules = i then "1:u8" else "_:u8" in
    Printf.sprintf "<<%s>> => %d" (String.concat ", " (List.init (2 * rules) byte)) i
  in
  let subject = List.init (2 * rules) (fun j -> if (j + 1) mod rules = 0 then "1:u8" else "0:u8") in
  expect "a match past the work limit with its tests shared"
    (Printf.sprintf
       "val frame = Bytes.buildHeap <<%s>>\n\
        fun f (b : bytes) = case b of %s | _ => 99\n\
        fun main () = let val r = ref frame in f (!r) end\n"
       (String.concat ", " subject)
       (String.concat " | " (List.init rules clause)))
    ~value:(rules - 1)
    (both (13, 14) (13, 14))

(* Views the compiler never makes, against compiled matchers.  Each
   program's subject is a top-level view whose length main loads with an
   LI, the one LI of the program that loads that number alone.  The forged
   run writes that LI's constant again, so the compiled matcher runs over a
   view that claims [claim] bits of its owner, as no compiled program can
   make (no range is used, since the ranges would settle the length's tests), and must end as [ends] states: the window load tests the bits it
   reads against the owner, never the view.  The runner runs each in every
   mode and schedule and once more one step at a time, collecting at every
   reservation, all ending alike.  The program as compiled, its view well
   formed, first agrees with the evaluator. *)

(* How a forged run must end: faulting with Bounds, or returning one
   word. *)
type forged_end = Bounds_fault | Value of int

let forged_vm = function Bounds_fault -> Faulted Bounds | Value n -> Returned [ n ]

(* [length] is the well-formed view's length in bits, the constant of the
   LI the forged run writes again.  [starts_inside] holds where the forged
   run's last window starts inside the owner and ends past it: a load that
   tests only where it starts reads the byte behind the owner, and the run
   ends otherwise than with Bounds. *)
type forged_view = {
  program : string;
  text : string;
  length : int;
  claim : int;
  ends : forged_end;
  starts_inside : bool;
}

(* The well-formed view of the 8 bits is no clause's length; the forged
   one is, and the window of the two literals covers the byte the owner
   lacks.  A load that read that byte, zero, would fail the literal and
   take the last clause. *)
let literal_view =
  {
    program = "a view that claims 16 bits of an 8-bit owner";
    text =
      {|val frame = Bytes.buildHeap <<0xFF:u8>>
fun f (b : bytes) = case b of <<0:u8, 1:u8>> => 1 | _ => 0
fun main () = f frame
|};
    length = 8;
    claim = 16;
    ends = Bounds_fault;
    starts_inside = true;
  }

(* Both fields have a value, so their window covers the byte the owner
   lacks: a load that read it would give a value. *)
let overrun_view =
  {
    program = "a window that overruns its owner";
    text =
      {|val frame = Bytes.buildHeap <<0x5A:u8>>
fun f (b : bytes) = case b of <<a:u8, c:u8>> => U8.toInt a * 256 + U8.toInt c + 1 | _ => 0
fun main () = f frame
|};
    length = 8;
    claim = 16;
    ends = Bounds_fault;
    starts_inside = true;
  }

(* The two-clause loop over a bytes view of an owner of 16 bits: one that
   takes each byte without reading it, and one that reads each.  A view of
   20 bits, a length the type does not admit, takes a byte at two steps,
   and at the third, of 4 bits, the last clause, which the match check
   judged to cover every length below a byte, reading nothing: it ends as
   the well-formed view does.  A view of 24 bits claims a byte the owner
   lacks: the loop that does not read it takes it, and the loop that reads
   it faults at a window that starts where the owner ends. *)
let loop_views =
  let loop ~name ~fn ~main claim ends =
    {
      program = Printf.sprintf "a bytes view of %d bits through %s" claim name;
      text = "val frame = Bytes.buildHeap <<1:u8, 2:u8>>\n" ^ fn ^ main;
      length = 16;
      claim;
      ends;
      starts_inside = false;
    }
  in
  let counting =
    loop ~name:"the counting loop"
      ~fn:
        {|fun count (b : bytes, n : int) =
  case b of <<_:u8, rest:bytes>> => count (rest, n + 1) | <<>> => n
|}
      ~main:"fun main () = count (frame, 0)\n"
  in
  let reading =
    loop ~name:"a loop that reads each byte"
      ~fn:
        {|fun sum (b : bytes, n : int) =
  case b of <<x:u8, rest:bytes>> => sum (rest, n + U8.toInt x) | <<>> => n
|}
      ~main:"fun main () = sum (frame, 0)\n"
  in
  [
    counting 20 (Value 2);
    reading 20 (Value 3);
    counting 24 (Value 3);
    reading 24 Bounds_fault;
  ]

let forged_views = literal_view :: overrun_view :: loop_views

(* Whether the instruction after the head of [listed] is an LIH, which
   makes the head's LI the low half of a wider constant. *)
let followed_by_lih = function
  | _ :: (_, next) :: _ -> next.Instruction.opcode = Opcode_lih
  | [ _ ] | [] -> false

(* What the runner receives of [compiled], with the one LI that loads
   [view_length] alone, not the low half of a constant that an LIH
   completes, loading [claim] instead; a program with no such LI, or more
   than one, fails.  Nothing here shows the LI is the view's length: the
   runs stand for that, as forged_views_hold requires some forged run of
   each program to end otherwise than its well-formed run, as stated. *)
let forged_input compiled ~program ~view_length ~claim =
  let input = runner_input compiled in
  let rec loads_length listed =
    match listed with
    | [] -> []
    | (pc, instruction) :: rest ->
        if
          instruction.Instruction.opcode = Opcode_li
          && Instruction.value instruction Constant = view_length
          && not (followed_by_lih listed)
        then (pc, instruction) :: loads_length rest
        else loads_length rest
  in
  match Dis.instructions input.code with
  | Error refusal -> fail "%s: the code does not decode: %s" program (Dis.describe refusal)
  | Ok listed -> (
      match loads_length listed with
      | [ (pc, load) ] ->
          let claimed =
            Instruction.make Opcode_li (fun operand ->
                if operand = Constant then claim else Instruction.value load operand)
          in
          let forged =
            match claimed with
            | Ok forged -> Instruction.encode forged
            | Error _ -> fail "%s: no LI loads %d" program claim
          in
          let after = pc + String.length forged in
          {
            input with
            code =
              String.sub input.code 0 pc ^ forged
              ^ String.sub input.code after (String.length input.code - after);
          }
      | found -> fail "%s: %d LIs load %d, not one" program (List.length found) view_length)

let compiled_forged_view { program; text; _ } =
  match
     Driver.program { Driver.chosen with ranges = Ignore_ranges } ~path:"forged.sml" text
   with
  | Ok compiled -> compiled
  | Error _ -> fail "%s does not compile" program

let forged_outcome runner ({ program; length; claim; _ } as view) =
  fst
    (run_input runner
       (forged_input (compiled_forged_view view) ~program ~view_length:length ~claim))

let vm_text = function
  | Returned words -> "returned " ^ words_text words
  | Faulted fault -> "faulted " ^ fault_text fault
  | Vm_no_verdict line -> "no verdict: " ^ line

(* [view]'s well-formed program agrees with the evaluator, and its forged
   run ends as stated; whether that end differs from the well-formed
   run's. *)
let forged_run_differs runner ({ program; text; ends; _ } as view) =
  (match check ~refusal:Refusal_fails runner ~basis:(Basis.declarations ()) int text with
  | Agreed "value" -> ()
  | Agreed kind -> fail "%s, its view well formed, gives %s, not a value" program kind
  | No_verdict why -> fail "%s, its view well formed, gives no verdict: %s" program why);
  let vm = forged_outcome runner view in
  if vm <> forged_vm ends then
    fail "%s %s; expected %s" program (vm_text vm) (vm_text (forged_vm ends));
  Printf.printf "differential: %s %s\n" program (vm_text vm);
  vm <> run_vm runner (compiled_forged_view view)

(* Each forged view ends as stated; each program has a forged run that ends
   otherwise than its well-formed run; and on the runner whose window load
   tests only where a window starts, each view whose window starts inside
   its owner gives a value. *)
let forged_views_hold runner ~start_only =
  let differing_texts =
    List.fold_left
      (fun texts view -> if forged_run_differs runner view then view.text :: texts else texts)
      [] forged_views
  in
  List.iter
    (fun { text; _ } ->
      if not (List.mem text differing_texts) then
        fail "no forged run of this program ends otherwise than its well-formed run:\n%s" text)
    forged_views;
  List.iter
    (fun ({ program; starts_inside; _ } as view) ->
      if starts_inside then
        match forged_outcome start_only view with
        | Returned _ as vm ->
            Printf.printf
              "differential: %s on the runner that tests only where a window starts %s\n"
              program (vm_text vm)
        | (Faulted _ | Vm_no_verdict _) as vm ->
            fail "%s on the runner that tests only where a window starts %s; expected a value"
              program (vm_text vm))
    forged_views

(* The counting test of the closure rule.  A loop calling a known closure
   builds it once, before the loop, and calls through no closure.  A
   partial application of a closed function whose first argument has one
   leaf builds one closure of one capture each time it is evaluated, which
   is called once, not in tail position, and bounces nowhere where the
   function is reached through its wrapper alone, since it is merged into
   that wrapper, and once per call where the function has another caller.
   Closures of one and of three captures count apart.  A [fn] the program
   writes as one tail call is no wrapper and bounces nowhere.  A closure
   capturing only a unit captures nothing and is never built.  Each loop
   runs twice, 10 and 5 times, so that a count growing with the iterations
   shows.  The programs are counted as written, and some also with
   functions as code.  A function that calls itself with a [fn] written in it
   takes a value there, and code at the call from outside.  In the last ones
   nothing is built or called: a loop of the
   program's own; one of the Basis; and one of the Basis whose function is
   applied by a further [fn] that the Basis writes, two closures at each
   entry and two calls for each element. *)
let closure_counts_hold runner =
  let expect ?(closures = Mono.Keep_closures) name text expected =
    let got = closure_counts runner closures text in
    if got <> expected then (
      Printf.eprintf "differential: closure counts of %s: %s; expected %s\n" name
        (show_closure_counts got) (show_closure_counts expected);
      exit 1)
  in
  expect "a known closure in a loop"
    "fun main () =\n\
    \  let val k = !(ref 3)\n\
    \      val f = fn (x : int) => x + k\n\
    \      fun loop (i : int, acc : int) =\n\
    \        if i = 0 then acc else loop (i - 1, f acc)\n\
    \  in loop (10, 0) + loop (5, 1) end\n"
    { built = 1; captures = [ (1, 1) ]; calls = 0; bounces = 0 };
  expect "a partial application in a loop"
    "fun add (a : int) (b : int) = a + b\n\
     fun app (f : int -> int) = f 2 + 1\n\
     fun loop (i : int, acc : int) =\n\
    \  if i = 0 then acc else loop (i - 1, acc + app (add i))\n\
     fun main () = loop (10, 0) + loop (5, 1)\n"
    { built = 15; captures = [ (1, 15) ]; calls = 15; bounces = 0 };
  expect "a partial application of a function called directly too"
    "fun add (a : int) (b : int) = a + b\n\
     fun app (f : int -> int) = f 2 + 1\n\
     fun loop (i : int, acc : int) =\n\
    \  if i = 0 then acc else loop (i - 1, acc + app (add i) + add i i)\n\
     fun main () = loop (10, 0) + loop (5, 1)\n"
    { built = 15; captures = [ (1, 15) ]; calls = 15; bounces = 15 };
  expect "a fn written as one tail call"
    "fun g (a : int, b : int) = a * b\n\
     fun app (f : int -> int) = f 2 + 1\n\
     fun loop (i : int, acc : int) =\n\
    \  if i = 0 then acc\n\
    \  else loop (i - 1, acc + app (fn (y : int) => g (i, y)) + g (i, i))\n\
     fun main () = loop (10, 0) + loop (5, 1)\n"
    { built = 15; captures = [ (1, 15) ]; calls = 15; bounces = 0 };
  expect "closures of one and of three captures"
    "fun app (f : int -> int) = f 1 + 1\n\
     fun main () =\n\
    \  let val a = !(ref 1)\n\
    \      val b = !(ref 2)\n\
    \      val c = !(ref 3)\n\
    \  in app (fn (x : int) => x + a) + app (fn (x : int) => x + a + b + c) end\n"
    { built = 2; captures = [ (1, 1); (3, 1) ]; calls = 2; bounces = 0 };
  expect "a closed fn bound at top level, passed in a loop"
    "val inc = fn (x : int) => x + 1\n\
     fun app (f : int -> int) = f 2 + 1\n\
     fun loop (i : int, acc : int) =\n\
    \  if i = 0 then acc else loop (i - 1, acc + app inc)\n\
     fun main () = loop (10, 0) + loop (5, 1)\n"
    { built = 0; captures = []; calls = 15; bounces = 0 };
  expect "functions of a list constant passed in a loop"
    "val fs = [fn (x : int) => x + 1, fn (x : int) => x * 2]\n\
     fun app (f : int -> int) = f 2 + 1\n\
     fun pick (f :: _) = f\n\
    \  | pick [] = (fn (x : int) => x)\n\
     fun loop (i : int, acc : int) =\n\
    \  if i = 0 then acc else loop (i - 1, acc + app (pick fs))\n\
     fun main () = loop (10, 0) + loop (5, 1)\n"
    { built = 0; captures = []; calls = 15; bounces = 0 };
  expect "a closure capturing only a unit"
    "fun main () = let val u = () val f = fn () => (u; 7) in f () end\n"
    { built = 0; captures = []; calls = 0; bounces = 0 };
  let gives_itself =
    "fun f (g : int -> int, n) = if n = 0 then g 0 else f (fn x => g x + n, n - 1)\n\
     fun main () = let val r = ref 4 in f (fn x => x + !r, 3) end\n"
  in
  expect "a function that gives itself a fn" gives_itself
    { built = 4; captures = [ (1, 1); (2, 3) ]; calls = 4; bounces = 0 };
  expect ~closures:(Give_code Mono.chosen_figures)
    "a function that gives itself a fn, with functions as code" gives_itself
    { built = 3; captures = [ (2, 3) ]; calls = 3; bounces = 0 };
  List.iter
    (fun (name, text, as_written) ->
      expect name text as_written;
      expect ~closures:(Give_code Mono.chosen_figures) (name ^ ", with functions as code") text
        { built = 0; captures = []; calls = 0; bounces = 0 })
    [
      ( "a fn given to a loop",
        "fun each (f : int -> unit, n) =\n\
        \  let fun go i = if i < n then (f i; go (i + 1)) else () in go 0 end\n\
         fun main () = let val r = ref 0 in\n\
        \  each (fn i => r := !r + i, 10); each (fn i => r := !r * i, 5); !r end\n",
        { built = 2; captures = [ (1, 2) ]; calls = 15; bounces = 0 } );
      ( "a fn given to Array.tabulate",
        "fun main () = let val k = !(ref 3)\n\
        \  fun go i = if i = 0 then 0\n\
        \    else Array.sub (Array.tabulate (4, fn j => j * k), 2) + go (i - 1)\n\
        \  in go 3 end\n",
        { built = 3; captures = [ (1, 3) ]; calls = 12; bounces = 0 } );
      ( "a function with an argument missing, given to one that returns its loop",
        "fun equal (a : int) (b : int) = a = b\n\
         fun exists p = let fun go [] = false | go (x :: xs) = p x orelse go xs in go end\n\
         fun member (x, xs) = exists (equal x) xs\n\
         fun main () = let val r = ref 3 in member (!r, [1, 2, 3, 4]) andalso member (!r + 9, [1, 2]) \
         end\n",
        { built = 2; captures = [ (1, 2) ]; calls = 5; bounces = 0 } );
      ( "a fn given to Array.app",
        "fun main () = let val r = ref 0 val a = Array.tabulate (4, fn j => j)\n\
        \  fun go i = if i = 0 then !r\n\
        \    else (Array.app (fn x => r := !r + x * i) a; go (i - 1))\n\
        \  in go 3 end\n",
        { built = 6; captures = [ (1, 3); (2, 3) ]; calls = 28; bounces = 0 } );
    ]

(* The files a run takes, in the order of its arguments, and how many
   programs it generates. *)
type inputs = {
  runner : string;
  seeded : string;
  seeded_nan : string;
  start_only : string;
  vectors_file : string;
  math_file : string;
  shortest_file : string;
  bit_vectors : string;
  telemetry : string;
  work_dir : string;
  count : int;
}

(* A part of the check that needs no other: [run] prints its report, and
   raises [Failed] or exits 1 where a comparison fails. *)
type job = { name : string; run : unit -> unit }

(* The programs one job generates and compares: few enough that no job is
   much longer than the longest group of written programs. *)
let programs_per_job = 100

let generated_prefix = "generated-programs-"

(* The generated programs from the number [first] to the number [last],
   counted from 1.  A program is what the generator draws after those before
   it from the one seed, so the programs before [first] are drawn too, and
   not compared: the programs are the same whatever the jobs.  Once one has
   failed, every program that comes is a smaller one to compare. *)
let generated_programs_agree runner ~first ~last =
  let drawn = ref 0 in
  let failed = ref false in
  let compared generated =
    if not !failed then incr drawn;
    !drawn < first
    ||
    match property runner ~basis:(Basis.declarations ()) generated with
    | holds -> holds
    | exception failure ->
        (* Said at once: the search for a smaller program may outlast the
           job's deadline. *)
        if not !failed then
          Printf.eprintf "differential: the generated program %d differs, as drawn:\n%s\n%!" !drawn
            (Pretty.program generated.program);
        failed := true;
        raise failure
  in
  let test =
    QCheck2.Test.make ~count:last ~name:"the VM agrees with the evaluator"
      ~print:(fun (generated : Program_gen.t) -> Pretty.program generated.program)
      QCheck2.Gen.(
        let* objects = bool in
        Program_gen.generate ~floats:true ~objects)
      compared
  in
  match QCheck2.Test.check_exn ~rand:(Random.State.make [| seed |]) test with
  | exception QCheck2.Test.Test_fail (_, reports) ->
      fail "the generated program %d of the seed %d differs:\n%s" !drawn seed
        (String.concat "\n" reports)
  | () -> ()

(* Each seeded fault, and whether the check catches it. *)
let seeded_faults_caught runner ~seeded =
  List.iter
    (fun (what, caught) -> if not (caught ()) then fail "%s" what)
    [
      ("the decoder accepts or misreads words of its checks", decoder_checks);
      ( "the seeded runner's disagreeing strategies were not caught",
        fun () -> seeded_runner_bites seeded );
      ( "a concatenation's list left out of a root map was not caught",
        fun () -> concat_root_seeds_caught runner );
      ( "a field load of the wrong word was not caught",
        fun () -> field_seed_caught runner ~opcode:Opcode_ldf seeded_field_text );
      ( "a run of field loads from the wrong word was not caught",
        fun () ->
          field_seed_caught ~fields:Fields_together runner ~opcode:Opcode_ldf3 seeded_run_text );
      ( "a field store of the wrong word was not caught",
        fun () -> field_seed_caught runner ~opcode:Opcode_stf seeded_store_text );
      ( "another constant added to a field was not caught",
        fun () -> field_seed_caught runner ~opcode:Opcode_addof seeded_sum_text );
      ( "a capture loaded from the wrong word was not caught",
        fun () -> field_seed_caught runner ~opcode:Opcode_ldf seeded_closure_text );
      ( "a closure shape with a field dropped was not refused",
        fun () -> closure_shape_seed_caught runner );
      ( "a constant closure with a payload word its shape does not state was not refused by its \
         constant rule",
        fun () -> constant_closure_seed_refused runner );
      ( "builds differing only in a closure shape's function or a constant byte would not both be \
         run",
        rerun_decision_bites );
      ( "a truncated constant section was not refused by its constant rule",
        fun () -> truncated_constant_refused runner );
    ]

(* Appends to a writer *)

(* What the runner fills a block with before a run. *)
let unwritten = '\xA5'

(* A run over a block of [room] bytes against the evaluator's: the answer, the
   bytes counted, and every byte behind them as it was, since no append that a
   program can write begins to write before nothing can refuse it. *)
let append_run_agrees runner ~room ~entry input answer contents =
  match run_working ~room ~entry runner ~function_table:input.function_table ~code:input.code
          ~shapes:input.shapes ~constants:input.constants ~root_maps:input.root_maps with
  | vm, Some { block = Some { count; bytes }; _ } -> (
      let held = String.length contents in
      match compare_answers (layouts_of int) int answer vm with
      | No_verdict why -> fail "no verdict: %s" why
      | Agreed _ when count <> held -> fail "the writer counts %d bytes, not %d" count held
      | Agreed _ when bytes <> contents ^ String.make (room - held) unwritten ->
          fail "the block holds %S, the evaluator's %S" bytes contents
      | Agreed _ -> ())
  | _, (Some { block = None; _ } | None) -> fail "the runner gave no block"

(* No program makes a writer, and [main] takes none, so the runner starts
   [start], a function lent its writer at a [local] parameter, as a callback
   is, that [main] of the compiled text calls with a writer it
   never gets.  A function that calls itself is no caller's copy, so it is
   there to start; the slot of [again], past its writer, is zero then, as all
   of a new stack is. *)
let with_start text =
  text
  ^ "\nfun lent (n : int) : Buffer.writer = case lent (n + 1) of w => if n = 0 then lent 7 else w\n\
     fun start (w : local Buffer.writer, again : int) = if again = 0 then main w else 1 + start (w, again - 1)\n\
     fun main () = start (lent 0, 1)\n"

(* The ID of [start] in [compiled], as its listing has it. *)
let start_of compiled =
  let id line =
    match String.split_on_char ' ' line with
    | "function" :: id :: name :: "entry" :: _ when String.starts_with ~prefix:"start." name ->
        decimal id
    | _ -> None
  in
  match Driver.listing compiled with
  | Error _ -> fail "a program with no listing"
  | Ok text -> (
      match List.find_map id (String.split_on_char '\n' text) with
      | Some id -> id
      | None -> fail "the program's start is not among its functions")

let append_builds = ("as chosen", Driver.chosen) :: off_switches

(* [appends_agree runner name text rooms]: [text], whose [main] takes a
   writer, built each way and run over a block of each of the [rooms] that the
   evaluator's outcomes give; the count of its runs. *)
let appends_agree runner name text ~builds rooms =
  let typed = oracle_main ~basis:(Basis.declarations ()) text in
  let evaluated room =
    let writer = Writer.make ~capacity:room in
    match oracle_answer ~writer int typed with
    | Answer answer -> (room, answer, Writer.contents writer)
    | Build_fault why | Region_stop why | Oracle_no_verdict why ->
        fail "%s: the evaluator: %s" name why
  in
  let runs = List.map evaluated (rooms (fun room -> evaluated room)) in
  let input (what, options) =
    match Driver.program options ~path:"appends.sml" (with_start text) with
    | Ok compiled -> (what, start_of compiled, runner_input compiled)
    | Error (Internal why) -> fail "%s, %s: internal error of the compiler: %s" name what why
    | Error (Refused why) -> fail "%s, %s: refused: %s\n%s" name what (String.concat "; " why) text
  in
  let distinct =
    List.fold_left
      (fun kept ((_, _, input) as build) ->
        if List.exists (fun (_, _, other) -> same_runner_input input other) kept then kept
        else build :: kept)
      [] (List.map input builds)
  in
  List.iter
    (fun (what, entry, input) ->
      List.iter
        (fun (room, answer, contents) ->
          try append_run_agrees runner ~room ~entry input answer contents
          with Failed why -> fail "%s, %s, over %d bytes: %s\n%s" name what room why text)
        runs)
    distinct;
  List.length runs * List.length distinct

(* The largest block the generated programs are given, above all they append,
   and the rooms at which what they do changes, each with the one below. *)
let edges evaluated =
  let largest = 1 + (4 * 3 * 90) in
  let _, _, all = evaluated largest in
  let results = Array.init (String.length all + 2) evaluated in
  let outcome room =
    let _, answer, contents = results.(room) in
    (answer, contents)
  in
  let differs room = room > 0 && outcome room <> outcome (room - 1) in
  List.filter
    (fun room -> room = 0 || differs room || (room + 1 < Array.length results && differs (room + 1)))
    (List.init (Array.length results) Fun.id)

let generated_appends = 150

let writer_programs_agree runner =
  let written =
    List.fold_left
      (fun total ({ name; text; runs } : Writer_programs.program) ->
        let rooms _ = List.map (fun (run : Writer_programs.run) -> run.capacity) runs in
        total + appends_agree runner name text ~builds:append_builds rooms)
      0 Writer_programs.programs
  in
  let generated =
    List.init generated_appends (fun i ->
        let text = Writer_gen.program (Random.State.make [| seed; i |]) in
        appends_agree runner (Printf.sprintf "append program %d" i) text
          ~builds:[ List.nth append_builds (i mod List.length append_builds) ]
          edges)
  in
  Printf.printf
    "differential: appends to a writer: %d runs of %d written programs and %d of %d generated \
     ones agree in answer, count and bytes\n"
    written
    (List.length Writer_programs.programs)
    (List.fold_left ( + ) 0 generated)
    generated_appends

(* The whole check, in the order of its report. *)
let jobs (inputs : inputs) =
  let runner_of path = { path; work_dir = inputs.work_dir } in
  let runner = runner_of inputs.runner in
  let written =
    [
      ( "seeded-faults",
        fun () -> seeded_faults_caught runner ~seeded:(runner_of inputs.seeded) );
      ( "bit-programs",
        fun () ->
          bit_programs_agree runner ~vectors:inputs.bit_vectors ~telemetry:inputs.telemetry );
      ("build-programs", fun () -> build_programs_hold runner ~vectors:inputs.bit_vectors);
      ("writer-programs", fun () -> writer_programs_agree runner);
      ("string-programs", fun () -> string_programs_hold runner ~shortest_file:inputs.shortest_file);
      ("written-programs", fun () -> written_programs_agree runner);
      ("closure-counts", fun () -> closure_counts_hold runner);
      ("copied-calls", fun () -> copied_calls_hold runner);
      ("first-tests", fun () -> first_tests_hold runner);
      ("copied-loops", fun () -> copied_loops_hold runner);
      ("known-lengths", fun () -> known_lengths_hold runner);
      ("stops", fun () -> stops_hold runner);
      ("code-and-copies", fun () -> code_and_copies runner);
      ("copies-and-later-passes", fun () -> copies_meet_later_passes runner);
      ("text-equality-counts", fun () -> text_equality_counts_hold runner);
      ("window-counts", fun () -> window_counts_hold runner);
      ("shared-counts", fun () -> shared_counts_hold runner);
      ("parse-counts", fun () -> parse_counts_hold runner);
      ( "forged-views",
        fun () -> forged_views_hold runner ~start_only:(runner_of inputs.start_only) );
      ("block-order-counts", fun () -> block_order_counts_hold runner);
      ("loop-test-counts", fun () -> loop_test_counts_hold runner);
      ("index-constant-counts", fun () -> index_constants_hold runner);
      ("held-bound-counts", fun () -> held_bound_counts_hold runner);
      ("held-constant-counts", fun () -> held_constant_counts_hold runner);
      ("chain-start-counts", fun () -> chain_start_counts_hold runner);
      ( "full-and-crowded-frames",
        fun () ->
          full_frames_compile ();
          wide_refs_compile ();
          crowded_sums_compile ();
          wide_matches_compile ();
          crowded_frames_compile () );
      ("row-counts", fun () -> row_counts_hold runner);
      ("string-counts", fun () -> string_counts_hold runner);
      ("build-counts", fun () -> build_counts_hold runner);
      ("size-counts", fun () -> size_counts_hold runner);
      ("run-build-counts", fun () -> run_build_counts_hold runner);
      ("concat-counts", fun () -> concat_counts_hold runner);
      ("vector-concat-counts", fun () -> vector_concat_counts_hold runner);
      ("row-programs", fun () -> row_programs_hold runner);
      ( "float-programs",
        fun () ->
          float_programs_hold runner ~seeded_nan:(runner_of inputs.seeded_nan)
            ~vectors_file:inputs.vectors_file );
      ("math-programs", fun () -> math_programs_hold runner ~math_file:inputs.math_file);
    ]
  in
  let generated =
    List.init
      ((inputs.count + programs_per_job - 1) / programs_per_job)
      (fun i ->
        let first = (i * programs_per_job) + 1 in
        let last = min inputs.count (first + programs_per_job - 1) in
        ( Printf.sprintf "%s%d-to-%d" generated_prefix first last,
          fun () -> generated_programs_agree runner ~first ~last ))
  in
  List.map (fun (name, run) -> { name; run }) (written @ generated)

(* What the counts say of the whole run: [everywhere] those of every job,
   [generated] those of the generated programs.  Exits 1 where they are not
   what the check needs. *)
let print_totals ~count everywhere generated =
  let found key = Option.value ~default:0 (List.assoc_opt key generated) in
  let found_everywhere key = Option.value ~default:0 (List.assoc_opt key everywhere) in
  let judged = total agreed generated + total no_verdict generated in
  if judged <> count then (
    Printf.eprintf "differential: %d of %d generated programs were judged\n" judged count;
    exit 1);
  let share = float_of_int (total no_verdict generated) /. float_of_int count in
  Printf.printf "differential: %d programs, %d agreed:\n" count (total agreed generated);
  print_counts agreed generated;
  Printf.printf "%d without a verdict (%.1f%%, at most %.0f%%):\n" (total no_verdict generated)
    (100. *. share) (100. *. max_no_verdict_share);
  print_counts no_verdict generated;
  List.iter
    (fun (what, options) ->
      Printf.printf "%d %s%s\n" (found_everywhere (run_again ^ what)) run_again what;
      if options = emit_every then
        Printf.printf "%d %s\n" (found_everywhere duplicate_bytes) duplicate_bytes)
    off_switches;
  Printf.printf "%d %s%s\n" (found_everywhere (run_again ^ other_builds)) run_again other_builds;
  Printf.printf "%d %s\n" (found_everywhere builds_giving_code) builds_giving_code;
  if found_everywhere builds_giving_code = 0 then (
    prerr_endline "differential: no program was built with functions as code";
    exit 1);
  Printf.printf "Of the generated programs, %s:\n" (fst many_copies);
  print_counts programs_with_code generated;
  Printf.printf "%d stops of theirs, %d of them in a copy and %d in a fn given\n"
    (found stops_counted) (found stops_in_copies) (found stops_in_code);
  let require what found least =
    if found < least then (
      Printf.eprintf "differential: too few %s: %d of %d programs\n" what found count;
      exit 1)
  in
  let of_count per_cent = int_of_float (per_cent *. float_of_int count /. 100.) in
  Printf.printf "%d ran %s\n" (found on_derived_stacks) on_derived_stacks;
  require ("programs " ^ on_derived_stacks) (found on_derived_stacks)
    (of_count least_on_derived_stacks);
  require "stops in a fn given as code" (found stops_in_code) (of_count 1.);
  List.iter
    (fun (kind, least) ->
      require ("programs that " ^ kind) (found (programs_with_code ^ kind)) (of_count least))
    least_programs_with_code;
  Printf.printf "%d use a region, %d of them agreed, run again %d times\n"
    (found region_programs_drawn) (found region_programs_agreed) (found region_program_reruns);
  if share > max_no_verdict_share then (
    prerr_endline "differential: too many programs without a verdict";
    exit 1)

(* The wall-clock time one job may take: a job that hangs is killed then.
   The longest takes about two minutes on a host with as much other work as
   it has cores; the limit is about fifteen times that. *)
let deadline_seconds = 1_800.

(* The most a job may write, far above any report. *)
let output_limit = 1 lsl 20

(* Runs the job [name] here, as a worker does: its report, closed by its
   counts. *)
let run_job inputs name =
  match List.find_opt (fun job -> job.name = name) (jobs inputs) with
  | None ->
      Printf.eprintf "differential: no job is named %s\n" name;
      exit 2
  | Some { run; _ } -> (
      match run () with
      | () -> print_string (Jobs.closing ~name (tallied ()))
      | exception Failed why ->
          prerr_endline ("differential: " ^ why);
          exit 1)

(* Runs every job in a process of its own, [workers] at a time, each in its
   own directory under the run's, and prints their reports in the order of
   the jobs.  A job that fails does not stop the others; the first failure
   of the report is the first difference of the check. *)
let run_all (inputs : inputs) ~workers =
  let directory name = Filename.concat inputs.work_dir name in
  let jobs = jobs inputs in
  List.iter
    (fun { name; _ } ->
      if not (Sys.file_exists (directory name)) then Sys.mkdir (directory name) 0o755)
    jobs;
  let arguments name =
    [ "--job"; name; inputs.runner; inputs.seeded; inputs.seeded_nan; inputs.start_only;
      inputs.vectors_file; inputs.math_file; inputs.shortest_file; inputs.bit_vectors;
      inputs.telemetry; directory name; string_of_int inputs.count ]
  in
  let results =
    Jobs.map_at_once ~at_once:workers
      (fun { name; _ } ->
        ( name,
          Jobs.read ~name
            (Spawn.run ~program:Sys.executable_name ~arguments:(arguments name) ~environment:[]
               ~output_limit ~seconds:deadline_seconds) ))
      jobs
  in
  let failed =
    List.filter_map
      (fun (name, result) ->
        match result with
        | Ok (report : Jobs.report) ->
            print_string report.text;
            None
        | Error (why, output) ->
            Printf.printf "%s%!" output;
            Printf.eprintf "differential: the job %s %s\n%!" name why;
            Some name)
      results
  in
  if failed <> [] then (
    Printf.eprintf "differential: %d of %d jobs failed: %s\n" (List.length failed)
      (List.length jobs) (String.concat " " failed);
    exit 1);
  let counts_of select =
    Jobs.sum
      (List.filter_map
         (fun (name, result) -> if select name then Result.to_option result else None)
         results)
  in
  print_totals ~count:inputs.count
    (counts_of (fun _ -> true))
    (counts_of (String.starts_with ~prefix:generated_prefix))

let () =
  let usage () =
    prerr_endline
      "usage: differential.exe [--workers N | --job NAME] RUNNER SEEDED_RUNNER \
       NAN_SEEDED_RUNNER START_ONLY_RUNNER VECTORS MATH_VECTORS SHORTEST_VECTORS BIT_VECTORS \
       TELEMETRY WORK_DIR [COUNT]";
    exit 2
  in
  let positive text =
    match int_of_string_opt text with
    | Some n when n > 0 -> n
    | Some _ | None -> usage ()
  in
  let inputs = function
    | runner :: seeded :: seeded_nan :: start_only :: vectors_file :: math_file :: shortest_file
      :: bit_vectors :: telemetry :: work_dir :: rest ->
        let count =
          match rest with [] -> default_count | [ count ] -> positive count | _ :: _ -> usage ()
        in
        { runner; seeded; seeded_nan; start_only; vectors_file; math_file; shortest_file;
          bit_vectors; telemetry; work_dir; count }
    | _ -> usage ()
  in
  match List.tl (Array.to_list Sys.argv) with
  | "--job" :: name :: files -> run_job (inputs files) name
  | "--workers" :: workers :: files -> run_all (inputs files) ~workers:(positive workers)
  | files ->
      run_all (inputs files)
        ~workers:(Jobs.default_workers ~cores:(Domain.recommended_domain_count ()))
