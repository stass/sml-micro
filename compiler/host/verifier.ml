(* Verifier: smlm-verify run on an app's image, and its answer.

   [run] hands the tool its argument vector through Spawn, the one way to
   run a program, and [judge] reads the answer: the exit status says which
   verdict it is, and the text must be that verdict's line exactly. The
   tool is ours, but its answer reaches the user's terminal, so only
   printable ASCII is relayed and anything else is a [No_verdict] that
   quotes nothing. The tool needs no environment, so it gets none. A run
   that takes longer than [seconds] or writes more than [output_limit]
   bytes gives no verdict.

   Entry points: [run], [judge] (pure, for the tests).  Caller: Smlmc. *)

type verdict = Admitted | Refused of string | No_verdict of string

let tool = "smlm-verify"

(* The verdict is one short line and a diagnostic a few; far more is no
   answer of the tool. *)
let output_limit = 4096

(* The tool reads an image of bounded size once; a run this long is
   no answer either. *)
let seconds = 60.0

let beside ~executable = Filename.concat (Filename.dirname executable) tool

let printable text =
  String.for_all (fun byte -> byte >= ' ' && byte <= '~') text

(* The lines of [output], when every one of them is printable. *)
let printable_lines output =
  let lines =
    List.filter
      (fun line -> not (String.equal line ""))
      (String.split_on_char '\n' output)
  in
  if List.for_all printable lines then Some lines else None

let refused_prefix = "refused: "

let refusal output =
  match printable_lines output with
  | Some [ line ]
    when String.starts_with ~prefix:refused_prefix line
         && String.length line > String.length refused_prefix ->
      let prefix = String.length refused_prefix in
      Refused (String.sub line prefix (String.length line - prefix))
  | Some _ | None -> No_verdict "the verifier's refusal is not one line"

let diagnostic output =
  match printable_lines output with
  | Some (_ :: _ as lines) ->
      No_verdict ("the verifier gave no verdict: " ^ String.concat "; " lines)
  | Some [] | None ->
      No_verdict "the verifier gave no verdict and no printable reason"

let answer (ending : Spawn.ending) output =
  match ending with
  | Exited 0 when String.equal output "admitted\n" -> Admitted
  | Exited 0 -> No_verdict "the verifier exited 0 without \"admitted\""
  | Exited 1 -> refusal output
  | Exited 2 -> diagnostic output
  | Exited status ->
      No_verdict (Printf.sprintf "the verifier exited with status %d" status)
  | Signaled signal ->
      No_verdict
        (Printf.sprintf "the verifier was ended by signal %d (OCaml's number)"
           signal)
  | Timed_out ->
      No_verdict
        (Printf.sprintf "the verifier ran past %.0f seconds and was killed"
           seconds)

let judge ({ ending; output; truncated } : Spawn.finished) =
  if truncated then
    No_verdict
      (Printf.sprintf "the verifier wrote more than %d bytes" output_limit)
  else answer ending output

let run ~verifier ~kinds ~image =
  match
    let table = match kinds with None -> [] | Some file -> [ "--kinds"; file ] in
    Spawn.run ~program:verifier ~arguments:(table @ [ "app"; image ])
      ~environment:[] ~output_limit ~seconds
  with
  | Ok finished -> judge finished
  | Error reason ->
      No_verdict ("cannot run " ^ tool ^ " from smlmc's directory: " ^ reason)
