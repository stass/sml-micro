(* Spawn: the compiler's one way to run another program (CLAUDE.md,
   "Subprocesses").

   [run] starts the program with Unix.create_process_env, which execs the
   file named directly with the environment given, and never hands the
   arguments to a shell (an executable file with no #! line is still run by
   /bin/sh as a script: tracker spawn_process_group); a name without a
   slash is made relative ("./NAME") so that it is never looked up in PATH.
   Its standard input is the null device; its standard output and standard
   error share one pipe, which [collected] reads until its end or the
   deadline, keeping at most [output_limit] bytes and reading the rest only
   to drop it, so the program never blocks on a full pipe. Then [ended]
   waits for the program to exit until the deadline, polling; at the
   deadline it is killed and reaped (the program alone, not anything it
   started: tracker spawn_process_group). Every descriptor this module
   opens is close-on-exec, so a program run in parallel inherits none of
   them, and each is closed before [run] returns. A system call a signal
   interrupts is repeated.

   Entry point: [run].  Caller: Verifier. *)

type ending = Exited of int | Signaled of int | Timed_out

type finished = { ending : ending; output : string; truncated : bool }

let chunk_bytes = 4096

(* How long [ended] sleeps between polls of a program that closed its
   output but has not exited yet. *)
let poll_seconds = 0.001

let rec restarting call =
  match call () with
  | exception Unix.Unix_error (Unix.EINTR, _, _) -> restarting call
  | result -> result

let close_quietly descriptor =
  match Unix.close descriptor with
  | exception Unix.Unix_error _ -> ()
  | () -> ()

let executable program =
  if String.contains program '/' then program else "./" ^ program

(* The child's process ID and the read end of its output pipe; on a
   failure every descriptor opened here is closed and the error raised. *)
let started ~program ~arguments ~environment =
  let null = Unix.openfile "/dev/null" [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 in
  match Unix.pipe ~cloexec:true () with
  | exception (Unix.Unix_error _ as failure) ->
      close_quietly null;
      raise failure
  | output, input -> (
      let argv = Array.of_list (program :: arguments) in
      match
        Unix.create_process_env (executable program) argv
          (Array.of_list environment) null input input
      with
      | exception (Unix.Unix_error _ as failure) ->
          List.iter close_quietly [ null; output; input ];
          raise failure
      | pid ->
          close_quietly null;
          close_quietly input;
          (pid, output))

type collected = { kept : string; dropped : bool; at_end : bool }

(* Reads [output] to its end ([at_end]) or to the deadline. *)
let collected ~deadline ~output_limit output =
  let kept = Buffer.create chunk_bytes in
  let chunk = Bytes.create chunk_bytes in
  let dropped = ref false in
  let rec read () =
    let remaining () = deadline -. Unix.gettimeofday () in
    if remaining () <= 0.0 then false
    else
      match
        restarting (fun () ->
            Unix.select [ output ] [] [] (Float.max 0.0 (remaining ())))
      with
      | [], _, _ -> read ()
      | _ :: _, _, _ ->
          let got =
            restarting (fun () -> Unix.read output chunk 0 chunk_bytes)
          in
          if got = 0 then true
          else begin
            let room = max 0 (output_limit - Buffer.length kept) in
            if got > room then dropped := true;
            Buffer.add_subbytes kept chunk 0 (min got room);
            read ()
          end
  in
  let at_end = read () in
  { kept = Buffer.contents kept; dropped = !dropped; at_end }

let ending_of (status : Unix.process_status) =
  match status with
  | WEXITED code -> Exited code
  | WSIGNALED signal -> Signaled signal
  (* Only waitpid with WUNTRACED reports a stopped child; none here does. *)
  | WSTOPPED signal -> Signaled signal

let killed pid =
  (match Unix.kill pid Sys.sigkill with
  | exception Unix.Unix_error _ -> ()
  | () -> ());
  let reaped = restarting (fun () -> Unix.waitpid [] pid) in
  ignore (reaped : int * Unix.process_status)

(* The program's ending: its status once it exits, or [Timed_out] when it
   is still running at the deadline, or when [at_end] is false (its
   output was still open at the deadline). *)
let ended ~deadline ~at_end pid =
  let rec poll () =
    match restarting (fun () -> Unix.waitpid [ Unix.WNOHANG ] pid) with
    | 0, _ ->
        if Unix.gettimeofday () >= deadline then begin
          killed pid;
          Timed_out
        end
        else begin
          restarting (fun () -> Unix.sleepf poll_seconds);
          poll ()
        end
    | _, status -> ending_of status
  in
  if at_end then poll ()
  else begin
    killed pid;
    Timed_out
  end

let finished ~deadline ~output_limit pid output =
  match collected ~deadline ~output_limit output with
  | exception (Unix.Unix_error _ as failure) ->
      killed pid;
      raise failure
  | { kept; dropped; at_end } ->
      let ending = ended ~deadline ~at_end pid in
      { ending; output = kept; truncated = dropped }

let run ~program ~arguments ~environment ~output_limit ~seconds =
  let deadline = Unix.gettimeofday () +. seconds in
  match started ~program ~arguments ~environment with
  | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)
  | pid, output ->
      let result =
        match finished ~deadline ~output_limit pid output with
        | exception Unix.Unix_error (error, _, _) ->
            Error (Unix.error_message error)
        | finished -> Ok finished
      in
      close_quietly output;
      result
