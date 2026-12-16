(* Cli: what an smlmc argument list asks for, and smlmc's answer.

   Input: the arguments after the program name, and [read], the one way to
   read a file, which Smlmc supplies.  Output: an [outcome]: the file to
   write if any, the text for standard output and standard error, and the
   exit status, which Smlmc applies in that order.  Cli does no I/O of its
   own, so the answer is tested without running the binary or touching a
   file.

   [commands] lists every subcommand the design and plan name.  asm and
   dis are implemented; each other command names the plan item that
   provides it and answers "not implemented yet" with a nonzero status, so
   no caller mistakes a stub for success.  An unknown or missing command,
   or the wrong count of arguments, gets the usage text.  No argument and
   no byte of an input is echoed: none is text smlmc vouches for.

   Entry point: [run], at the end.  Caller: Smlmc. *)

type input =
  | Contents of string
  | Too_large
  | Unreadable of string

type file = { path : string; contents : string }

type outcome = {
  status : int;
  stdout : string;
  stderr : string;
  write : file option;
}

type action =
  | Assemble
  | Disassemble
  | Provided_by of string

type command = { name : string; summary : string; action : action }

let commands =
  [ { name = "build";
      summary = "compile a program into an image";
      action = Provided_by "M4.6" };
    { name = "asm";
      summary = "assemble instruction text into a code section";
      action = Assemble };
    { name = "dis";
      summary = "print a code section as instruction text";
      action = Disassemble };
    { name = "plan";
      summary = "print the planning report of a firmware build";
      action = Provided_by "M9d.6" } ]

(* The status of a request smlmc cannot carry out as asked: an unknown or
   missing command, one not implemented yet, or the wrong arguments. *)
let refused_status = 2

(* The status of a request carried out whose input smlmc refuses: a file
   it cannot read, text that does not assemble, code that does not
   decode. *)
let input_refused_status = 1

let usage =
  let line command =
    Printf.sprintf "  %-6s %s\n" command.name command.summary
  in
  "usage: smlmc COMMAND [ARGUMENT...]\ncommands:\n"
  ^ String.concat "" (List.map line commands)

let answer ~status ~stdout ~stderr =
  { status; stdout; stderr; write = None }

let refuse message = answer ~status:refused_status ~stdout:"" ~stderr:message

let input_refused command message =
  answer
    ~status:input_refused_status
    ~stdout:""
    ~stderr:(Printf.sprintf "smlmc %s: %s\n" command message)

let not_implemented command item =
  refuse
    (Printf.sprintf
       "smlmc %s: not implemented yet: provided by plan item %s\n"
       command.name
       item)

let assembled ~code text =
  match Asm.assemble text with
  | Error error -> input_refused "asm" (Asm.describe error)
  | Ok bytes ->
    { (answer ~status:0 ~stdout:"" ~stderr:"") with
      write = Some { path = code; contents = bytes } }

let assemble_file ~read ~source ~code =
  match read ~path:source ~limit:Asm.max_source_bytes with
  | Contents text -> assembled ~code text
  | Too_large ->
    input_refused
      "asm"
      (Printf.sprintf
         "the source is larger than %d bytes"
         Asm.max_source_bytes)
  | Unreadable reason ->
    input_refused "asm" ("cannot read the source: " ^ reason)

let assemble ~read arguments =
  match arguments with
  | [ source; code ] -> assemble_file ~read ~source ~code
  | _ -> refuse "usage: smlmc asm SOURCE CODE\n"

let disassembled bytes =
  match Dis.disassemble bytes with
  | Error refusal -> input_refused "dis" (Dis.describe refusal)
  | Ok text -> answer ~status:0 ~stdout:text ~stderr:""

let disassemble_file ~read ~code =
  match read ~path:code ~limit:Code_units.max_bytes with
  | Contents bytes -> disassembled bytes
  | Too_large -> input_refused "dis" (Dis.describe Code_section_size)
  | Unreadable reason -> input_refused "dis" ("cannot read the code: " ^ reason)

let disassemble ~read arguments =
  match arguments with
  | [ code ] -> disassemble_file ~read ~code
  | _ -> refuse "usage: smlmc dis CODE\n"

let find_command word =
  List.find_opt (fun command -> String.equal command.name word) commands

let answer_command ~read word arguments =
  match find_command word with
  | None -> refuse ("smlmc: unknown command\n" ^ usage)
  | Some ({ action = Provided_by item; _ } as command) ->
    not_implemented command item
  | Some { action = Assemble; _ } -> assemble ~read arguments
  | Some { action = Disassemble; _ } -> disassemble ~read arguments

let run ~read args =
  match args with
  | [] -> refuse ("smlmc: missing command\n" ^ usage)
  | word :: arguments -> answer_command ~read word arguments
