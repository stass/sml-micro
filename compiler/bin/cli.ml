(* Cli: what an smlmc argument list asks for, and smlmc's answer.

   Input: the arguments after the program name, and [read], the one way to
   read a file, which Smlmc supplies.  Output: an [outcome]: the file to
   write if any, the text for standard output and standard error, and the
   exit status, which Smlmc applies in that order.  Cli does no I/O of its
   own, so the answer is tested without running the binary or touching a
   file.

   [commands] lists every subcommand the compiler is to have.  build,
   asm and dis are implemented; each other command names the plan item that
   provides it and answers "not implemented yet" with a nonzero status, so
   no caller mistakes a stub for success.  An unknown or missing command,
   or the wrong count of arguments, gets the usage text.  No argument and
   no byte of an input is echoed: none is text smlmc vouches for.  A
   diagnostic about a program names its source path, escaped (Driver).

   Exit statuses: 0 done; 1 the input is refused; 2 the request cannot be
   carried out as asked; 3 an internal error, a defect of the compiler.

   Entry point: [run], at the end.  Caller: Smlmc. *)

type input =
  | Contents of string
  | Too_large
  | Unreadable of string

type role = Image | Code | Listing

let role_word = function
  | Image -> "IMAGE"
  | Code -> "CODE"
  | Listing -> "LISTING"

type file = { role : role; path : string; contents : string }

type output =
  | Nothing
  | File of file
  | Image of {
      sources : string list;
      image : file;
      listing : file option;
    }

type outcome = {
  status : int;
  stdout : string;
  stderr : string;
  output : output;
}

type action =
  | Build
  | Assemble
  | Disassemble
  | Provided_by of string

type command = { name : string; summary : string; action : action }

let commands =
  [ { name = "build";
      summary = "compile a program into an image";
      action = Build };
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

(* The status of a defect of the compiler: a check of its own output
   failed. *)
let internal_status = 3

let usage =
  let line command =
    Printf.sprintf "  %-6s %s\n" command.name command.summary
  in
  "usage: smlmc COMMAND [ARGUMENT...]\ncommands:\n"
  ^ String.concat "" (List.map line commands)

let answer ~status ~stdout ~stderr =
  { status; stdout; stderr; output = Nothing }

let refuse message = answer ~status:refused_status ~stdout:"" ~stderr:message

(* Each message on a line of its own, after the command's name. *)
let input_refused_each command messages =
  answer
    ~status:input_refused_status
    ~stdout:""
    ~stderr:
      (String.concat ""
         (List.map (Printf.sprintf "smlmc %s: %s\n" command) messages))

let input_refused command message = input_refused_each command [ message ]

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
      output = File { role = Code; path = code; contents = bytes } }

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

let internal command message =
  answer
    ~status:internal_status
    ~stdout:""
    ~stderr:(Printf.sprintf "smlmc %s: internal error: %s\n" command message)

let driver_refused (refusal : Driver.refusal) =
  match refusal with
  | Refused messages -> input_refused_each "build" messages
  | Internal message -> internal "build" message

let image ~sources ~image ~listing compiled =
  match Driver.image compiled with
  | Ok contents ->
    { (answer ~status:0 ~stdout:"" ~stderr:"") with
      output =
        Image { sources; image = { role = Image; path = image; contents }; listing }
    }
  | Error refusal -> driver_refused refusal

(* The listing is made only when LISTING is given. *)
let listed ~sources ~image:path ~listing compiled =
  match listing with
  | None -> image ~sources ~image:path ~listing:None compiled
  | Some listing -> (
    match Driver.listing compiled with
    | Ok text ->
      let listing = { role = Listing; path = listing; contents = text } in
      image ~sources ~image:path ~listing:(Some listing) compiled
    | Error refusal -> driver_refused refusal)

let compiled ~sources ~image ~listing program =
  match program with
  | Ok compiled -> listed ~sources ~image ~listing compiled
  | Error refusal -> driver_refused refusal

(* The bytes of one input of a build, called [word], and what [next] makes
   of them. *)
let build_input ~read ~word ~path ~limit next =
  match read ~path ~limit with
  | Contents text -> next text
  | Too_large ->
    input_refused "build" (Printf.sprintf "the %s is larger than %d bytes" word limit)
  | Unreadable reason ->
    input_refused "build" (Printf.sprintf "cannot read the %s: %s" word reason)

let build_source ~read ~source next =
  build_input ~read ~word:"source" ~path:source ~limit:Parse.max_source_bytes next

let build_file ~read ~source ~image ~listing =
  build_source ~read ~source (fun text ->
      compiled ~sources:[ source ] ~image ~listing
        (Driver.program Driver.chosen ~path:source text))

let build_app ~read ~manifest:path ~source ~image ~listing =
  build_input ~read ~word:"manifest" ~path ~limit:Manifest.max_bytes (fun text ->
      match Manifest.read text with
      | Error reason -> input_refused "build" ("the manifest: " ^ reason)
      | Ok manifest ->
        build_source ~read ~source (fun text ->
            compiled ~sources:[ path; source ] ~image ~listing
              (Driver.app Driver.chosen ~manifest ~path:source text)))

let outputs_overlap =
  refuse
    "smlmc build: two of MANIFEST, SOURCE, IMAGE and LISTING name the same file, \
     or one names another's .partial file\n"

(* The words of a build: its one option, [--listing LISTING], at most once
   and anywhere, and the other words in their order; [None] when the
   option repeats or has no path, or another word starts with [--]. *)
let rec build_words ~listing others words =
  match words with
  | [] -> Some (listing, List.rev others)
  | "--listing" :: path :: words when Option.is_none listing ->
    build_words ~listing:(Some path) others words
  | "--listing" :: _ -> None
  | word :: _ when String.starts_with ~prefix:"--" word -> None
  | word :: words -> build_words ~listing (word :: others) words

let rec spelled_twice = function
  | [] -> false
  | path :: paths -> List.exists (String.equal path) paths || spelled_twice paths

(* Two of the files spelled alike are one file: an output written twice,
   or the source written over.  Smlmc finds the ones spelled differently,
   and an output that is another's or the source's partial file. *)
let build ~read arguments =
  match build_words ~listing:None [] arguments with
  | Some (listing, [ source; image ]) ->
    if spelled_twice (source :: image :: Option.to_list listing) then
      outputs_overlap
    else build_file ~read ~source ~image ~listing
  | Some (listing, [ manifest; source; image ]) ->
    if spelled_twice (manifest :: source :: image :: Option.to_list listing) then
      outputs_overlap
    else build_app ~read ~manifest ~source ~image ~listing
  | Some _ | None ->
    refuse "usage: smlmc build [--listing LISTING] [MANIFEST] SOURCE IMAGE\n"

let verifier_refused refusal =
  internal "build" ("the verifier refused the image: " ^ refusal)

let no_verdict reason = refuse ("smlmc build: " ^ reason ^ "\n")

let find_command word =
  List.find_opt (fun command -> String.equal command.name word) commands

let answer_command ~read word arguments =
  match find_command word with
  | None -> refuse ("smlmc: unknown command\n" ^ usage)
  | Some ({ action = Provided_by item; _ } as command) ->
    not_implemented command item
  | Some { action = Build; _ } -> build ~read arguments
  | Some { action = Assemble; _ } -> assemble ~read arguments
  | Some { action = Disassemble; _ } -> disassemble ~read arguments

let run ~read args =
  match args with
  | [] -> refuse ("smlmc: missing command\n" ^ usage)
  | word :: arguments -> answer_command ~read word arguments
