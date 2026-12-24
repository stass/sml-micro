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
   PATH once written and closed, and removed on any failure. Several files
   of one command are renamed only once all are written and none would replace
   a directory; a rename that fails after that removes the ones before it, and
   an older file of a later name stays. An image, and its listing when asked
   for, are both written so, and smlm-verify, found beside this executable, a
   link to it resolved (Verifier.beside), judges the image's partial file
   before either file is renamed: a refusal or no verdict removes every
   partial and replaces the answer (Cli.verifier_refused, Cli.no_verdict), so
   an image smlmc leaves is one the verifier admitted, and a listing is left
   only beside its image. Two files of a command that are one file (an input,
   an output, an output's partial) are found by the files' identities, not
   their spellings, and refused (Cli.outputs_overlap, Cli.generated_overlap),
   before the verifier runs; an output that is an input is refused before
   anything is written, so no input is written over.  Nothing is synced, so
   a crash of the host can still leave PATH short. The errors of this
   module name the system's reason and the output's role, never a path.
   Everything else lives in Cli. *)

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

(* The partial file of the output with this role exists already: an
   earlier run was stopped while writing it, or it is another file the
   command names (see [write_partials]). *)
exception Partial_exists of Cli.role

(* PATH.partial, where an output's bytes go before it is renamed to PATH. *)
let partial_path (file : Cli.file) = file.path ^ ".partial"

(* Writes [file]'s bytes whole to PATH.partial, created only if no such
   file exists, and answers that path; on a failure, raises with nothing
   left behind. *)
let write_partial (file : Cli.file) =
  let partial = partial_path file in
  let flags = [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_EXCL; Unix.O_CLOEXEC ] in
  let descriptor =
    match restarting (fun () -> Unix.openfile partial flags 0o644) with
    | exception Unix.Unix_error (EEXIST, _, _) -> raise (Partial_exists file.role)
    | descriptor -> descriptor
  in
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

(* What applying the output came to: written, or an answer that replaces
   the rest of Cli's. *)
type applied = Written | Replaced of Cli.outcome

(* The file [path] names as the file system knows it, not as it is
   spelled, or [None] when nothing can be found there.  [stat] is
   Unix.stat for the file a read of the path reaches, through symbolic
   links, and Unix.lstat for the entry a rename replaces.  A path that
   cannot be examined counts as nothing there: it cannot be written over
   either, as the open or rename of it fails with its own error. *)
let identity stat path =
  match stat path with
  | exception Unix.Unix_error _ -> None
  | (stats : Unix.stats) -> Some (stats.st_dev, stats.st_ino)

(* The file that a read of [path] reaches, and the entry that names it: one
   file unless the entry is a symbolic link, which a rename would replace. *)
let input_identities path =
  List.sort_uniq compare [ identity Unix.stat path; identity Unix.lstat path ]

(* Whether two of the files a command names are one file now, however spelled
   or linked: each input, and each output and each output's partial as
   renamed.  No two may be one file: an output that is an input would be
   renamed over it, one that is another output or its partial would leave a set
   that is not the one written, and of an image not the one judged. *)
let named_twice ~sources files =
  let identities =
    List.concat_map input_identities sources
    @ List.concat_map
         (fun (file : Cli.file) ->
           [ identity Unix.lstat file.path;
             identity Unix.lstat (partial_path file) ])
         files
  in
  let rec twice = function
    | [] -> false
    | identity :: identities -> List.mem identity identities || twice identities
  in
  twice (List.filter_map Fun.id identities)

(* An output whose bytes are in its partial file, not yet renamed. *)
type pending = { file : Cli.file; partial : string }

let remove_pending pending =
  List.iter (fun { partial; _ } -> remove_quietly partial) pending

(* Writes the partial of each of [files], in order.  If one's partial
   exists already as another file the build names, two outputs are one
   file spelled two ways: [None], and nothing is left behind. *)
let write_partials ~sources files =
  let rec write pending = function
    | [] -> Some (List.rev pending)
    | (file : Cli.file) :: rest -> (
      match write_partial file with
      | exception Partial_exists _ when named_twice ~sources files ->
        remove_pending pending;
        None
      | exception failure ->
        remove_pending pending;
        raise failure
      | partial -> write ({ file; partial } :: pending) rest)
  in
  write [] files

(* Raises where a rename of [file]'s partial would fail on a directory. *)
let refuse_directory (file : Cli.file) =
  match (Unix.lstat file.path).st_kind with
  | S_DIR -> raise (Unix.Unix_error (EISDIR, "rename", ""))
  | S_REG | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK
  | (exception Unix.Unix_error _) -> ()

(* Renames each partial, an image's once the verifier admitted it.  A failure
   leaves none of the outputs: those renamed before it are removed, and
   the partials after it. *)
let publish pending =
  let rec rename renamed = function
    | [] -> ()
    | { file; partial } :: rest -> (
      match rename_partial ~partial file with
      | exception (Unix.Unix_error _ as failure) ->
        remove_pending rest;
        List.iter remove_quietly renamed;
        raise failure
      | () -> rename (file.path :: renamed) rest)
  in
  match List.iter (fun { file; _ } -> refuse_directory file) pending with
  | exception (Unix.Unix_error _ as failure) ->
    remove_pending pending;
    raise failure
  | () -> rename [] pending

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

(* The verifier judges the image's partial file, by the table of kinds in
   another where the image needs one; every output is kept only if it admits
   it, and the table never. *)
let verdict_applied ~(image : Cli.file) ~(kinds : Cli.file option) pending =
  let is_table { file; _ } = Option.is_some kinds && file.Cli.role = Cli.Kinds_table in
  let tables, outputs = List.partition is_table pending in
  match
    Verifier.run ~verifier:(verifier ()) ~kinds:(Option.map partial_path kinds)
      ~image:(partial_path image)
  with
  | Admitted ->
    remove_pending tables;
    publish outputs;
    Written
  | Refused refusal ->
    remove_pending pending;
    Replaced (Cli.verifier_refused refusal)
  | No_verdict reason ->
    remove_pending pending;
    Replaced (Cli.no_verdict reason)

(* The named files are compared as each comes to exist: before anything
   is written, the ones there already, the source among them; as a
   partial is made, an output spelled two ways, whose partial is there
   already; once all are made, an output that is another's partial.  A
   link made to the source by another program after the last comparison,
   while the verifier runs, is not found: the outputs' directories are
   trusted not to change under smlmc. *)
let with_partials ~sources ~overlap files apply =
  if named_twice ~sources files then Replaced overlap
  else
    match write_partials ~sources files with
    | None -> Replaced overlap
    | Some pending when named_twice ~sources files ->
      remove_pending pending;
      Replaced overlap
    | Some pending -> apply pending

let verified_image ~sources ~image ~kinds ~listing =
  with_partials ~sources ~overlap:Cli.outputs_overlap
    ((image :: Option.to_list kinds) @ Option.to_list listing)
    (verdict_applied ~image ~kinds)

(* Files that no verifier judges: all appear, or none. *)
let all_files ~sources files =
  with_partials ~sources ~overlap:Cli.generated_overlap files (fun pending ->
      publish pending;
      Written)

let write_output (output : Cli.output) =
  match output with
  | Nothing -> Written
  | File file ->
    write_file file;
    Written
  | Image { sources; image; kinds; listing } -> verified_image ~sources ~image ~kinds ~listing
  | Files { sources; files } -> all_files ~sources files

(* A partial file that exists already is named by its output's role, and
   the message says what to remove without naming the path. *)
let apply_output (output : Cli.output) =
  match write_output output with
  | exception Partial_exists role ->
    fail_write (Cli.role_word role) "its .partial file exists: remove it"
  | exception Unix.Unix_error (error, _, _) ->
    fail_write "the output" (Unix.error_message error)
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
