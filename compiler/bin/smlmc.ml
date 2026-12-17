(* Smlmc: the compiler's command-line entry, and its only I/O.

   Refuses a host whose OCaml int is narrower than 63 bits (the compiler's
   arithmetic assumes a 64-bit host), then asks Cli what the arguments
   mean, handing it [read_file].  It applies the answer: writes what the
   answer names, then its standard output, then its standard error, and
   exits with its status.  A write of a file or of standard output that
   fails replaces the rest of the answer with a failure and status 1, so
   lost output is never reported as success; standard error is the
   channel that failure is reported on, and its own failure is lost.

   If smlmc fails, a file is written whole or not at all: its bytes go to
   PATH.partial, created only if no such file exists, which is renamed to
   PATH once written and closed, and removed on any failure. An image's two
   sections are both written so, and smlm-verify, found beside this
   executable, a link to it resolved (Verifier.beside), judges the two
   partial files before either is renamed: a refusal or no verdict removes
   both and replaces the answer (Cli.verifier_refused, Cli.no_verdict), so
   an image smlmc leaves is one the verifier admitted. Two outputs that are
   one file, or one output that is the other's partial file, are found by
   the files' identities, not their spellings, and refused before the
   verifier runs (Cli.outputs_overlap). Nothing is synced, so a crash of
   the host can still leave PATH short. The errors of this module name the
   system's reason, never a path. Everything else lives in Cli. *)

let chunk_bytes = 65536

let write_failed_status = 1

(* Repeats a system call that a signal interrupted. *)
let rec restarting call =
  match call () with
  | exception Unix.Unix_error (Unix.EINTR, _, _) -> restarting call
  | result -> result

let close_quietly descriptor =
  match Unix.close descriptor with
  | exception Unix.Unix_error _ -> ()
  | () -> ()

(* Reads at most limit + 1 bytes, which is enough to tell whether the file
   holds more than limit. *)
let read_up_to descriptor ~limit =
  let contents = Buffer.create chunk_bytes in
  let chunk = Bytes.create chunk_bytes in
  let finished = ref false in
  while (not !finished) && Buffer.length contents <= limit do
    let wanted = min chunk_bytes (limit + 1 - Buffer.length contents) in
    let got = restarting (fun () -> Unix.read descriptor chunk 0 wanted) in
    if got = 0 then finished := true
    else Buffer.add_subbytes contents chunk 0 got
  done;
  if Buffer.length contents > limit then Cli.Too_large
  else Cli.Contents (Buffer.contents contents)

let read_open descriptor ~limit =
  let input =
    match read_up_to descriptor ~limit with
    | exception Unix.Unix_error (error, _, _) ->
      Cli.Unreadable (Unix.error_message error)
    | input -> input
  in
  close_quietly descriptor;
  input

(* Only a regular file is read, so a read ends: a FIFO or a device could
   block or never end.  The open does not block on a FIFO with no writer,
   and on a regular file O_NONBLOCK changes nothing. *)
let read_regular descriptor ~limit =
  match (Unix.fstat descriptor).st_kind with
  | exception Unix.Unix_error (error, _, _) ->
    close_quietly descriptor;
    Cli.Unreadable (Unix.error_message error)
  | S_REG -> read_open descriptor ~limit
  | S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK ->
    close_quietly descriptor;
    Cli.Unreadable "not a regular file"

let read_file ~path ~limit =
  let flags =
    [ Unix.O_RDONLY; Unix.O_NONBLOCK; Unix.O_NOCTTY; Unix.O_CLOEXEC ]
  in
  match restarting (fun () -> Unix.openfile path flags 0) with
  | exception Unix.Unix_error (error, _, _) ->
    Cli.Unreadable (Unix.error_message error)
  | descriptor -> read_regular descriptor ~limit

let write_all descriptor contents =
  let written = ref 0 in
  while !written < String.length contents do
    let count = String.length contents - !written in
    let write () = Unix.write_substring descriptor contents !written count in
    written := !written + restarting write
  done

let remove_quietly path =
  match Unix.unlink path with
  | exception Unix.Unix_error _ -> ()
  | () -> ()

(* Writes [contents] to the open [partial] and closes it; on a failure,
   closes and removes it and raises.  A close can report a write that
   failed late, so its error counts. *)
let written descriptor ~partial contents =
  match write_all descriptor contents with
  | exception (Unix.Unix_error _ as failure) ->
    close_quietly descriptor;
    remove_quietly partial;
    raise failure
  | () -> (
    match Unix.close descriptor with
    | exception (Unix.Unix_error _ as failure) ->
      remove_quietly partial;
      raise failure
    | () -> ())

(* Writes [file]'s bytes whole to PATH.partial, created only if no such
   file exists, and answers that path; on a failure, raises with nothing
   left behind. *)
let write_partial (file : Cli.file) =
  let partial = file.path ^ ".partial" in
  let flags = [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_EXCL; Unix.O_CLOEXEC ] in
  let descriptor = restarting (fun () -> Unix.openfile partial flags 0o644) in
  written descriptor ~partial file.contents;
  partial

let rename_partial ~partial (file : Cli.file) =
  match Unix.rename partial file.path with
  | exception (Unix.Unix_error _ as failure) ->
    remove_quietly partial;
    raise failure
  | () -> ()

let write_file (file : Cli.file) =
  rename_partial ~partial:(write_partial file) file

let fail_write what reason =
  Printf.eprintf "smlmc: cannot write %s: %s\n" what reason;
  exit write_failed_status

(* The partial file exists only when an earlier run was stopped while
   writing; the message says what to remove without naming the path. *)
let output_failure (error : Unix.error) =
  if error = EEXIST then "its .partial file exists: remove it"
  else Unix.error_message error

(* What applying the output came to: written, or an answer that replaces
   the rest of Cli's. *)
type applied = Written | Replaced of Cli.outcome

(* The file at [path] as the file system knows it, not as it is spelled,
   or [None] when nothing is there. *)
let identity path =
  match Unix.lstat path with
  | exception Unix.Unix_error _ -> None
  | stats -> Some (stats.st_dev, stats.st_ino)

let same_file one other =
  match (identity one, identity other) with
  | Some one, Some other -> one = other
  | None, _ | _, None -> false

(* Writes both partials.  If the code's partial exists already as the
   function table's partial, the two outputs are one file spelled two
   ways: [None], and nothing is left behind. *)
let write_image_partials ~functions ~(code : Cli.file) =
  let functions_partial = write_partial functions in
  match write_partial code with
  | exception Unix.Unix_error (EEXIST, _, _)
    when same_file (code.path ^ ".partial") functions_partial ->
    remove_quietly functions_partial;
    None
  | exception (Unix.Unix_error _ as failure) ->
    remove_quietly functions_partial;
    raise failure
  | code_partial -> Some (functions_partial, code_partial)

(* An output path that names either partial would have one rename move a
   file over the other's partial, leaving a pair the verifier never
   judged; the two partials are distinct files, so these are all the
   overlaps. *)
let overlapping ~(functions : Cli.file) ~(code : Cli.file) partials =
  List.exists
    (fun output -> List.exists (same_file output) partials)
    [ functions.path; code.path ]

(* Renames both partials once the verifier admitted them.  A failure
   leaves neither file of the pair: the function table, renamed first, is
   removed if the code cannot follow it. *)
let publish_image ~functions ~code (functions_partial, code_partial) =
  match rename_partial ~partial:functions_partial functions with
  | exception (Unix.Unix_error _ as failure) ->
    remove_quietly code_partial;
    raise failure
  | () -> (
    match rename_partial ~partial:code_partial code with
    | exception (Unix.Unix_error _ as failure) ->
      remove_quietly functions.path;
      raise failure
    | () -> ())

(* smlm-verify beside the file this executable is, a symbolic link to it
   resolved, so a link to smlmc elsewhere finds the verifier of its own
   release. *)
let verifier () =
  let executable =
    match Unix.realpath Sys.executable_name with
    | exception Unix.Unix_error _ -> Sys.executable_name
    | resolved -> resolved
  in
  Verifier.beside ~executable

let verdict_applied ~functions ~code (functions_partial, code_partial) =
  let discard () =
    remove_quietly functions_partial;
    remove_quietly code_partial
  in
  match
    Verifier.run ~verifier:(verifier ()) ~functions:functions_partial
      ~code:code_partial
  with
  | Admitted ->
    publish_image ~functions ~code (functions_partial, code_partial);
    Written
  | Refused refusal ->
    discard ();
    Replaced (Cli.verifier_refused refusal)
  | No_verdict reason ->
    discard ();
    Replaced (Cli.no_verdict reason)

let verified_image ~(functions : Cli.file) ~(code : Cli.file) =
  match write_image_partials ~functions ~code with
  | None -> Replaced Cli.outputs_overlap
  | Some (functions_partial, code_partial) ->
    let partials = [ functions_partial; code_partial ] in
    if overlapping ~functions ~code partials then begin
      remove_quietly functions_partial;
      remove_quietly code_partial;
      Replaced Cli.outputs_overlap
    end
    else verdict_applied ~functions ~code (functions_partial, code_partial)

let write_output (output : Cli.output) =
  match output with
  | Nothing -> Written
  | File file ->
    write_file file;
    Written
  | Image { functions; code } -> verified_image ~functions ~code

let apply_output (output : Cli.output) =
  match write_output output with
  | exception Unix.Unix_error (error, _, _) ->
    fail_write "the output" (output_failure error)
  | applied -> applied

let print_stdout text =
  match write_all Unix.stdout text with
  | exception Unix.Unix_error (error, _, _) ->
    fail_write "standard output" (Unix.error_message error)
  | () -> ()

let () =
  if Sys.int_size < 63 then begin
    prerr_string "smlmc: unsupported host: smlmc needs a 64-bit host\n";
    exit 2
  end;
  let args =
    match Array.to_list Sys.argv with
    | [] -> []
    | _program :: args -> args
  in
  let outcome = Cli.run ~read:read_file args in
  match apply_output outcome.output with
  | Replaced replacement ->
    prerr_string replacement.stderr;
    exit replacement.status
  | Written ->
    print_stdout outcome.stdout;
    prerr_string outcome.stderr;
    exit outcome.status
