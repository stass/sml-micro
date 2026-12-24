(* Listing: the readable listing of a build.

   Four parts, or five, each headed by its name on a line of its own:
   - [slots]: the program with its slots (Slots_print), its frames, moves,
     scratch words and root maps;
   - [code]: for each function, a line with its ID, name, entry, count of
     bytes and last slot, then each of its instructions as the image holds
     it: the PC in the code section, its bytes in hexadecimal, the
     instruction in the one spelling the assembler reads (Dis), and after
     [;] its source chain (Place.chain): the construct it computes and the
     calls the copy that holds it was entered by, each with the function
     it is written in, the path escaped;
   - [placement], the placement report: a line for each PC of the code
     section at which emission recorded an allocation site or a closure
     site (Emit.func), in PC order: where the object goes (the heap, or
     the region the program names, described by where that region is
     bound, and whether the allocation is checked), with the reason: an
     allocation goes to a region only where the program names one, and to
     the heap otherwise; the object's bytes, header included, or that its
     length is computed; the closure site's kind; and after [;] the
     instruction's source chain, as in [code];
   - [size]: the code bytes of each function, the duplicate function
     bytes (Emit.program), then the bytes of the code section, the words
     and bytes of the function table, the entries and bytes of the root-map
     table, and the bytes of all three, measured on the sections written;
     and the working memory that admission of this code needs.

   - [inlining], where the pass that copies functions for calls ran: the
     functions it made, and a line for each callee it judged with its size,
     its sites and whether they got copies;
   - [functions as code], where a program with functions as code was asked
     for: its instances and the functions declined;
   - where the build these two describe was refused, and this one is of the
     program as written with every call kept, the diagnostics of that refusal.

   The code is decoded from the emitted bytes, not from what emission
   meant to write, so the listing shows the image's bytes.  Emission
   records one origin for each instruction it encodes; the listing checks
   that the decoder finds those instructions at those PCs, and refuses as
   an internal error an instruction with no origin, an origin with no
   instruction, or the two at different PCs.  The text is not an
   interface: no tool reads it back.

   Entry point: [text].  Caller: Driver. *)

let chain origin = String.concat " inlined at " (List.map Place.describe (Place.chain origin))

let hexadecimal code ~pc ~length =
  String.concat " " (List.init length (fun i -> Printf.sprintf "%02x" (Char.code code.[pc + i])))

(* The lines of one function's instructions, each paired with the origin
   emission gave its PC. *)
let instruction_lines buffer ~entry ~name ~services (func : Emit.func) =
  let code = func.code.code in
  let decoded =
    match Dis.instructions code with
    | Ok decoded -> decoded
    | Error refusal ->
        Internal_error.unlocated
          ("the listing cannot decode the code of " ^ name ^ ": "
         ^ Dis.describe refusal)
  in
  let service_at pc =
    match Option.map (List.nth_opt services) (List.assoc_opt pc func.service_sites) with
    | Some (Some class_name) -> " ; service " ^ class_name
    | Some None -> Internal_error.unlocated ("the listing met an unknown service in " ^ name)
    | None -> ""
  in
  let rec lines decoded origins =
    match (decoded, origins) with
    | [], [] -> ()
    | (pc, instruction) :: decoded, (at, origin) :: origins
      when pc = at ->
        Buffer.add_string buffer
          (Printf.sprintf "%6d  %-17s  %-24s ; %s%s\n" (entry + pc)
             (hexadecimal code ~pc ~length:(Instruction.length instruction))
             (Dis.line instruction) (chain origin) (service_at pc));
        lines decoded origins
    | (pc, _) :: _, (at, _) :: _ ->
        Internal_error.unlocated
          (Printf.sprintf
             "the listing decoded an instruction of %s at PC %d where \
              emission recorded one at PC %d"
             name pc at)
    | _ :: _, [] ->
        Internal_error.unlocated
          ("the listing met an instruction of " ^ name
         ^ " whose origin emission did not record")
    | [], _ :: _ ->
        Internal_error.unlocated
          ("the listing met an origin of " ^ name
         ^ " past the instructions of its code")
  in
  lines decoded func.origins

let code_part buffer ~services functions entries =
  Buffer.add_string buffer "code\n";
  List.iteri
    (fun id (entry, (func : Emit.func)) ->
      let name = Core_name.func_text func.name in
      Buffer.add_string buffer
        (Printf.sprintf "function %d %s: entry %d, %d bytes, last slot %d\n"
           id name entry
           (String.length func.code.code)
           func.code.last_slot);
      instruction_lines buffer ~entry ~name ~services func)
    (List.combine entries functions)

(* The working memory that admission needs: the map of the instruction
   starts of one function at a time, a bit for each byte of the largest. *)
let admission_bytes functions =
  let largest =
    List.fold_left
      (fun most (func : Emit.func) -> max most (String.length func.code.code))
      0 functions
  in
  (largest + 7) / 8

(* The section sizes are the lengths of the sections written, not counts
   times a width, so the report cannot drift from the image. *)
let size_part buffer (emitted : Emit.program) (sections : Code_sections.t) =
  Buffer.add_string buffer "size\n";
  List.iteri
    (fun id (func : Emit.func) ->
      Buffer.add_string buffer
        (Printf.sprintf "function %d %s: %d bytes\n" id
           (Core_name.func_text func.name)
           (String.length func.code.code)))
    emitted.functions;
  Buffer.add_string buffer
    (Printf.sprintf "duplicate function bytes: %d\n" emitted.duplicate_bytes);
  let code_bytes = String.length sections.code_section in
  let table_bytes = String.length sections.function_table in
  Buffer.add_string buffer
    (Printf.sprintf "code section: %d bytes\n" code_bytes);
  Buffer.add_string buffer
    (Printf.sprintf "function table: %d words, %d bytes\n"
       (table_bytes / (Image.word_info Image_types.Word_function).bytes)
       table_bytes);
  let map_bytes = String.length sections.root_map_table in
  Buffer.add_string buffer
    (Printf.sprintf "root-map table: %d entries, %d bytes\n"
       (map_bytes / Image.root_map_entry_bytes) map_bytes);
  Buffer.add_string buffer
    (Printf.sprintf "all three: %d bytes\n" (code_bytes + table_bytes + map_bytes));
  Buffer.add_string buffer
    (Printf.sprintf "admission's working memory: %d bytes\n"
       (admission_bytes emitted.functions))

(* Where the object of the instruction at [origin] goes, and why.  A
   region is described by where it is bound, said from the instruction,
   never by its listing name, which may be one the program did not
   write. *)
let destination_text origin (destination : Core_ir.array_placement) =
  let described region =
    Core_name.region_described (Core_name.region_binder region)
      ~place:(Span.describe_from ~here:(Place.span origin) (Core_name.region_span region))
  in
  match destination with
  | Placed Heap -> "the heap: no region named"
  | Placed (In region) -> described region ^ ": named by the program"
  | Checked region -> described region ^ ": named by the program, checked"

(* [count n noun] is [n] and [noun], with an s unless [n] is one. *)
let count n noun = Printf.sprintf "%d %s%s" n noun (if n = 1 then "" else "s")

let bytes_text = function
  | Some bytes -> count bytes "byte"
  | None -> "length computed"

let closure_text (site : Emit.closure_site) =
  match site with
  | Closure_built { captures } -> "closure of " ^ count captures "capture"
  | Closure_call -> "closure call"
  | Wrapper_bounce -> "wrapper bounce"

(* One line for each PC that holds a site, the allocation's parts before
   the closure's where an instruction is both, as a closure's creation
   is.  Functions come in the order of their entries and sites in the
   order of their PCs, so the lines are in code-section PC order. *)
let placement_part buffer functions entries =
  Buffer.add_string buffer "placement\n";
  List.iter2
    (fun entry (func : Emit.func) ->
      let pcs =
        List.sort_uniq Int.compare
          (List.map fst func.allocation_sites @ List.map fst func.closure_sites)
      in
      List.iter
        (fun pc ->
          match List.assoc_opt pc func.origins with
          | Some origin ->
              let allocation =
                match List.assoc_opt pc func.allocation_sites with
                | Some (site : Emit.allocation_site) ->
                    [ destination_text origin site.destination; bytes_text site.bytes ]
                | None -> []
              in
              let closure =
                Option.to_list (Option.map closure_text (List.assoc_opt pc func.closure_sites))
              in
              Buffer.add_string buffer
                (Printf.sprintf "%6d  %s ; %s\n" (entry + pc)
                   (String.concat ", " (allocation @ closure))
                   (chain origin))
          | None ->
              Internal_error.unlocated
                (Printf.sprintf
                   "the placement report met a site of %s at PC %d, where \
                    emission recorded no instruction"
                   (Core_name.func_text func.name) pc))
        pcs)
    entries functions

type choices = {
  report : Inlining.report option;
  in_guards : Inlining.report;
  instances : string option;
  refused : string list;
}

let callee_text ({ name; size; sites; copied } : Inlining.callee) =
  Printf.sprintf "callee %s: %s, %s, %s\n" (Core_name.func_text name)
    (match size with
    | Some size -> Printf.sprintf "size %d" size
    | None -> "over the largest size copied")
    (count sites "site")
    (if copied then "copied" else "kept")

let in_guards_part buffer ({ callees; copies; in_guards = _ } : Inlining.report) =
  if copies > 0 then begin
    Buffer.add_string buffer
      (Printf.sprintf "functions made as copies once guards stood in place: %d\n" copies);
    List.iter
      (fun (callee : Inlining.callee) ->
        if callee.copied then Buffer.add_string buffer (callee_text callee))
      callees
  end

let inlining_part buffer (report : Inlining.report) =
  Buffer.add_string buffer "inlining\n";
  Buffer.add_string buffer (Printf.sprintf "functions made as copies: %d\n" report.copies);
  List.iter (fun callee -> Buffer.add_string buffer (callee_text callee)) report.callees

let choices_part buffer { report; in_guards; instances; refused } =
  Option.iter (inlining_part buffer) report;
  in_guards_part buffer in_guards;
  Option.iter
    (fun instances ->
      Buffer.add_string buffer "functions as code\n";
      Buffer.add_string buffer instances)
    instances;
  List.iter
    (fun text ->
      Buffer.add_string buffer
        ("the program as written built, every call kept, since this was refused: "
       ^ text ^ "\n"))
    refused

let text choices checked (emitted : Emit.program) sections ~messages ~services =
  let ssa = Slots_check.program checked in
  let entries =
    Code_sections.entries
      (List.map (fun (func : Emit.func) -> func.code) emitted.functions)
  in
  let buffer = Buffer.create 4096 in
  Buffer.add_string buffer "slots\n";
  Buffer.add_string buffer
    (Slots_print.program ssa (Slots_check.slots checked));
  code_part buffer ~services emitted.functions entries;
  placement_part buffer emitted.functions entries;
  Buffer.add_string buffer messages;
  size_part buffer emitted sections;
  choices_part buffer choices;
  Buffer.contents buffer
