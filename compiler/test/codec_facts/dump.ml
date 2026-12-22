(* The sendable dump: the figures the compiler gives the message types of a
   program, for check.rb to compare with what spec/codec derives.

     dump.exe PROGRAM.sml

   prints, for each function of the program (Message_types) and each message
   limit, one line:

     NAME LIMIT slots S objects K words W smallest M largest E
     NAME LIMIT refused RULE FIGURE

   RULE being the constraint of spec/codec that refuses the figure, whose
   value FIGURE is.  A program that does not compile, or a type that holds a
   part no message does, stops the run. *)

(* The least and the greatest message limit of an app, and those between them
   at which a case's figures change: the fixed bytes of its choices, and the
   first limit at which its words pass their bound. *)
let limits = [ 1; 7; 8; 9; 24; 64; 67; 68; 256 ]

let fail message =
  prerr_endline message;
  exit 1

let verdict ty = function
  | Ok ({ slots; objects; words; smallest; largest } : Sendable_types.figures)
    ->
      Printf.sprintf "slots %d objects %d words %d smallest %d largest %d" slots
        objects words smallest largest
  | Error (Sendable_types.Too_many_slots n) ->
      Printf.sprintf "refused too_many_slots %d" n
  | Error (Too_many_objects { objects; _ }) ->
      Printf.sprintf "refused too_many_objects %d" objects
  | Error (Too_many_words { words; _ }) ->
      Printf.sprintf "refused too_many_words %d" words
  | Error (Beyond_limit { smallest; _ }) ->
      Printf.sprintf "refused no_value_within_limit %d" smallest
  | Error (Holds _ as refusal) -> fail (Sendable.describe ty refusal)

let () =
  match Array.to_list Sys.argv with
  | [ _; path ] -> (
      let text = In_channel.with_open_bin path In_channel.input_all in
      match Message_types.of_text ~path text with
      | Error message -> fail message
      | Ok types ->
          List.iter
            (fun name ->
              let ty = Option.get (Message_types.ty types name) in
              List.iter
                (fun limit ->
                  Printf.printf "%s %d %s\n" name limit
                    (verdict ty (Message_types.check types ty ~limit)))
                limits)
            (Message_types.names types))
  | _ -> fail "usage: dump.exe PROGRAM.sml"
