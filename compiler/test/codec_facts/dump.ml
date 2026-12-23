(* The sendable dump: the figures and the codec tables the compiler gives
   message types, for check.rb to compare with spec/codec.

     dump.exe figures PROGRAM.sml

   prints, for each function of the program (Message_types) and each message
   limit, one line:

     NAME LIMIT slots S objects K words W smallest M largest E
     NAME LIMIT refused RULE FIGURE

   RULE being the constraint of spec/codec that refuses the figure, whose
   value FIGURE is.  A program that does not compile, or a type that holds a
   part no message does, stops the run.

     dump.exe tables PROGRAM.sml

   prints the descriptors of the program's message types as facts of
   spec/codec (Table_facts), after a comment for each type that names its
   descriptor:

     # NAME DESCRIPTOR

   and each app's sections, of an image whose program builds no object, in
   hexadecimal:

     # image APP shapes HEX constants HEX schemas HEX

     dump.exe listing PROGRAM.sml

   prints what a build's listing says of those descriptors.

     dump.exe generated SEED COUNT

   prints the descriptors of the sendable types of COUNT generated programs
   (Type_gen), each program an app, after a comment with the number of
   descriptors:

     # descriptors N *)

(* The least and the greatest message limit of an app, and those between them
   at which a case's figures change: the fixed bytes of its choices, and the
   first limit at which its words pass their bound. *)
let limits = [ 1; 7; 8; 9; 24; 64; 67; 68; 256 ]

let fail message =
  prerr_endline message;
  exit 1

let verdict : (Sendable.t, Sendable.error) result -> string = function
  | Ok { figures = { slots; objects; words; smallest; largest }; _ } ->
      Printf.sprintf "slots %d objects %d words %d smallest %d largest %d" slots
        objects words smallest largest
  | Error { refusal = Too_many_slots n; _ } ->
      Printf.sprintf "refused too_many_slots %d" n
  | Error { refusal = Too_many_objects { objects; _ }; _ } ->
      Printf.sprintf "refused too_many_objects %d" objects
  | Error { refusal = Too_many_words { words; _ }; _ } ->
      Printf.sprintf "refused too_many_words %d" words
  | Error { refusal = Beyond_limit { smallest; _ }; _ } ->
      Printf.sprintf "refused no_value_within_limit %d" smallest
  | Error ({ refusal = Holds _; _ } as error) -> fail (Sendable.describe error)

let program path =
  let text = In_channel.with_open_bin path In_channel.input_all in
  match Message_types.of_text ~path text with
  | Error message -> fail message
  | Ok types ->
      ( types,
        List.map
          (fun name -> (name, Option.get (Message_types.ty types name)))
          (Message_types.names types) )

let print_figures path =
  let types, named = program path in
  List.iter
    (fun (name, ty) ->
      List.iter
        (fun limit ->
          Printf.printf "%s %d %s\n" name limit
            (verdict (Message_types.check types ty ~limit)))
        limits)
    named

(* A limit under which every case is accepted. *)
let table_limit = 64

(* The entries of a table without the names of its constructors. *)
let rec unnamed run =
  List.map
    (function
      | (Codec_table.Fixed _ | Byte_string _) as entry -> entry
      | Vector vector ->
          Vector { vector with element_run = unnamed vector.element_run }
      | Datatype datatype ->
          Datatype
            {
              datatype with
              alternatives = List.map unnamed_alternative datatype.alternatives;
            })
    run

and unnamed_alternative { constructor = _; action } =
  let action : Codec_table.action =
    match action with
    | (Null | Singleton) as action -> action
    | In_place { run; unused } -> In_place { run = unnamed run; unused }
    | Box { payload; run } -> Box { payload; run = unnamed run }
  in
  { constructor = ""; action }

(* The descriptors of [messages], each message's number that of its own
   table.  The specification finds two numbers of one table and cannot find
   one number of two, of which the dump shows one. *)
let numbered messages =
  let descriptors = Descriptors.number ~limit:table_limit messages in
  let tables =
    List.map
      (fun ({ table; _ } : Descriptors.descriptor) -> unnamed table)
      (Descriptors.descriptors descriptors)
  in
  List.iter
    (fun (message : Sendable.t) ->
      let number = Descriptors.number_of descriptors message in
      if List.nth tables number <> unnamed message.table then
        fail
          (String.concat "" (Types.describe [ message.ty ])
          ^ ": a number of another table"))
    messages;
  descriptors

(* What an image holds of a program without a function, for its messages
   alone. *)
let laid_out types descriptors =
  let layout = Message_types.layout types in
  let program : Core_ir.program =
    { datatypes = Layout.declarations layout; functions = []; entries = []; objects = [] }
  in
  match Core_check.check program with
  | Error _ -> fail "a program of datatypes alone is refused"
  | Ok checked -> (
      match
        Layout.shapes layout ~messages:(Schema_entries.vectors descriptors) checked
      with
      | Error too_large -> fail (Layout.describe_too_large_object too_large)
      | Ok shapes -> (layout, shapes))

let hex text =
  String.concat ""
    (List.map (fun c -> Printf.sprintf "%02x" (Char.code c)) (List.of_seq (String.to_seq text)))

let print_sections app types descriptors =
  let layout, shapes = laid_out types descriptors in
  let constants =
    match Constant_section.place shapes (Schema_entries.with_singletons descriptors []) with
    | Ok constants -> constants
    | Error refusal -> fail (Constant_section.describe refusal)
  in
  let function_id _ = fail "a closure of a program without a function" in
  match Shape_section.write (Shape_entries.entries ~function_id shapes) with
  | Error rule -> fail (Image.shape_rule_info rule).name
  | Ok section ->
      Printf.printf "# image %s shapes %s constants %s schemas %s\n" app
        (hex (section :> string))
        (hex (Emit.constant_bytes layout constants))
        (hex
           (Schema_section.write (Schema_entries.entries shapes constants descriptors)
             :> string))

let case_messages path =
  let types, named = program path in
  let messages =
    List.map
      (fun (name, ty) ->
        match Message_types.check types ty ~limit:table_limit with
        | Ok message -> (name, message)
        | Error error -> fail (name ^ ": " ^ Sendable.describe error))
      named
  in
  (types, messages, numbered (List.map snd messages))

let print_listing path =
  let types, _, descriptors = case_messages path in
  let _, shapes = laid_out types descriptors in
  print_string (Message_listing.text ~message_limit:table_limit shapes descriptors)

let print_tables path =
  let types, messages, descriptors = case_messages path in
  List.iter
    (fun (name, message) ->
      Printf.printf "# %s %s\n" name
        (Table_facts.descriptor "cases"
           (Descriptors.number_of descriptors message)))
    messages;
  print_string (Table_facts.app "cases" ~limit:table_limit descriptors);
  print_sections "cases" types descriptors

(* The sendable types of a generated program. *)
let generated_messages text =
  match Message_types.of_text text with
  | Error message -> fail (message ^ "\n" ^ text)
  | Ok types ->
      ( types,
        List.filter_map
        (fun name ->
          let ty = Option.get (Message_types.ty types name) in
          Result.to_option (Message_types.check types ty ~limit:table_limit))
        (Message_types.names types) )

let print_generated seed count =
  let state = Random.State.make [| seed |] in
  let apps =
    List.init count (fun _ ->
        let types, messages = generated_messages (Type_gen.program state) in
        (types, numbered messages))
  in
  Printf.printf "# descriptors %d\n"
    (List.fold_left
       (fun sum (_, app) -> sum + List.length (Descriptors.descriptors app))
       0 apps);
  List.iteri
    (fun i (types, descriptors) ->
      let app = Printf.sprintf "p%d" i in
      print_string (Table_facts.app app ~limit:table_limit descriptors);
      print_sections app types descriptors)
    apps

let () =
  match Array.to_list Sys.argv with
  | [ _; "figures"; path ] -> print_figures path
  | [ _; "tables"; path ] -> print_tables path
  | [ _; "listing"; path ] -> print_listing path
  | [ _; "generated"; seed; count ] ->
      print_generated (int_of_string seed) (int_of_string count)
  | _ ->
      fail
        "usage: dump.exe figures PROGRAM.sml | tables PROGRAM.sml | listing \
         PROGRAM.sml | generated SEED COUNT"
