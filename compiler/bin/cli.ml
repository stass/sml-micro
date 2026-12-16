(* Cli: what an smlmc argument list asks for, and smlmc's answer.

   Input: the arguments after the program name.  Output: an [outcome], the
   text for standard error and the exit status, which the Smlmc executable
   prints and exits with.  Pure: no I/O, so the answer is tested without
   running the binary.

   [commands] lists every subcommand the design and plan name, with the
   plan item that provides it.  Until that item lands, the command answers
   "not implemented yet" with a nonzero status, so no caller mistakes a
   stub for success.  An unknown or missing command gets the usage text.
   The argument itself is never echoed: it is not text smlmc vouches for.

   Entry point: [run], at the end.  Caller: Smlmc. *)

type outcome = { status : int; stderr : string }

type command = { name : string; summary : string; provided_by : string }

let commands =
  [ { name = "build";
      summary = "compile a program into an image";
      provided_by = "M4.6" };
    { name = "asm";
      summary = "assemble instruction text into code units";
      provided_by = "M1.3" };
    { name = "dis";
      summary = "print a listing of an image";
      provided_by = "M1.3" };
    { name = "plan";
      summary = "print the planning report of a firmware build";
      provided_by = "M9d.6" } ]

(* The status of a request smlmc cannot carry out as asked: an unknown or
   missing command, or one not implemented yet. *)
let refused_status = 2

let usage =
  let line command =
    Printf.sprintf "  %-6s %s\n" command.name command.summary
  in
  "usage: smlmc COMMAND [ARGUMENT...]\ncommands:\n"
  ^ String.concat "" (List.map line commands)

let refuse message = { status = refused_status; stderr = message }

let not_implemented command =
  refuse
    (Printf.sprintf
       "smlmc %s: not implemented yet: provided by plan item %s\n"
       command.name
       command.provided_by)

let find_command word =
  List.find_opt (fun command -> String.equal command.name word) commands

let answer_command word =
  match find_command word with
  | None -> refuse ("smlmc: unknown command\n" ^ usage)
  | Some command -> not_implemented command

let run args =
  match args with
  | [] -> refuse ("smlmc: missing command\n" ^ usage)
  | word :: _ -> answer_command word
