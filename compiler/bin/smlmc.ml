(* Smlmc: the compiler's command-line entry, and its only I/O.

   Refuses a host whose OCaml int is narrower than 63 bits (the compiler's
   arithmetic assumes a 64-bit host), then asks Cli what the arguments
   mean, handing it [read_file].  It applies the answer: writes the file
   the answer names, then its standard output, then its standard error,
   and exits with its status.  A write of the file or of standard output
   that fails replaces the rest of the answer with a failure and status 1,
   so lost output is never reported as success; standard error is the
   channel that failure is reported on, and its own failure is lost.

   If smlmc fails, a file is written whole or not at all: its bytes go to
   PATH.partial, created only if no such file exists, which is renamed to
   PATH once written and closed, and removed on any failure.  Nothing is
   synced, so a crash of the host can still leave PATH short.  Errors name
   the system's reason, never a path.  Everything else lives in Cli. *)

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

(* A close can report a write that failed late, so its error counts. *)
let close_and_rename descriptor ~partial ~path =
  match Unix.close descriptor; Unix.rename partial path with
  | exception (Unix.Unix_error _ as failure) ->
    remove_quietly partial;
    raise failure
  | () -> ()

(* Writes [contents] to the open [partial], closes it and renames it to
   [path]; on a failure, closes and removes it and raises. *)
let publish descriptor ~partial ~path contents =
  match write_all descriptor contents with
  | exception (Unix.Unix_error _ as failure) ->
    close_quietly descriptor;
    remove_quietly partial;
    raise failure
  | () -> close_and_rename descriptor ~partial ~path

let write_file (file : Cli.file) =
  let partial = file.path ^ ".partial" in
  let flags = [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_EXCL; Unix.O_CLOEXEC ] in
  let descriptor = restarting (fun () -> Unix.openfile partial flags 0o644) in
  publish descriptor ~partial ~path:file.path file.contents

let fail_write what reason =
  Printf.eprintf "smlmc: cannot write %s: %s\n" what reason;
  exit write_failed_status

(* The partial file exists only when an earlier run was stopped while
   writing; the message says what to remove without naming the path. *)
let output_failure (error : Unix.error) =
  if error = EEXIST then "its .partial file exists: remove it"
  else Unix.error_message error

let apply_write (write : Cli.file option) =
  match Option.iter write_file write with
  | exception Unix.Unix_error (error, _, _) ->
    fail_write "the output" (output_failure error)
  | () -> ()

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
  apply_write outcome.write;
  print_stdout outcome.stdout;
  prerr_string outcome.stderr;
  exit outcome.status
