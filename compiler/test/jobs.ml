let map_at_once ~at_once f inputs =
  let inputs = Array.of_list inputs in
  let results = Array.map (fun _ -> None) inputs in
  let next = Atomic.make 0 in
  let rec work () =
    let i = Atomic.fetch_and_add next 1 in
    if i < Array.length inputs then begin
      results.(i) <-
        Some (match f inputs.(i) with
          | result -> Ok result
          | exception failure -> Error failure);
      work ()
    end
  in
  List.iter Thread.join (List.init at_once (fun _ -> Thread.create work ()));
  List.map
    (function
      | Some (Ok result) -> result
      | Some (Error failure) -> raise failure
      | None -> assert false)
    (Array.to_list results)

let default_workers ~cores = max 1 (min 8 (cores / 4))

type report = { text : string; tallies : (string * int) list }

let last_line name = Printf.sprintf "job %S ended" name

(* The line between a report's text and its counts: without it, text that
   ends in the middle of a line would take the first count with it. *)
let first_line name = Printf.sprintf "job %S counts" name

let closing ~name tallies =
  first_line name ^ "\n"
  ^ String.concat ""
    (List.map (fun (key, count) -> Printf.sprintf "tally %d %S\n" count key) tallies)
  ^ last_line name ^ "\n"

let tally_of line =
  match Scanf.sscanf line "tally %d %S%!" (fun count key -> (key, count)) with
  | tally -> Some tally
  | exception (Scanf.Scan_failure _ | Failure _ | End_of_file) -> None

(* The report in [output], read from its end: the last line, the tallies
   before it, the line that begins them, and the text before that. *)
let closed ~name output =
  let rec before tallies = function
    | line :: earlier -> (
        match tally_of line with
        | Some tally -> before (tally :: tallies) earlier
        | None when line = first_line name ->
            Some { text = String.concat "\n" (List.rev ("" :: earlier)); tallies }
        | None -> None)
    | [] -> None
  in
  match List.rev (String.split_on_char '\n' output) with
  | "" :: last :: earlier when last = last_line name -> before [] earlier
  | _ -> None

let read ~name (finished : (Spawn.finished, string) result) =
  match finished with
  | Error why -> Error ("cannot start: " ^ why, "")
  | Ok { ending; output; truncated } -> (
      match ending with
      | Timed_out -> Error ("ran past its deadline", output)
      | Signaled signal -> Error (Printf.sprintf "ended by signal %d" signal, output)
      | Exited status when status <> 0 -> Error (Printf.sprintf "exited %d" status, output)
      | Exited _ when truncated -> Error ("wrote too much", output)
      | Exited _ -> (
          match closed ~name output with
          | Some report -> Ok report
          | None -> Error ("ended before its report did", output)))

let sum reports =
  List.concat_map (fun { tallies; _ } -> tallies) reports
  |> List.sort compare
  |> List.fold_left
       (fun summed (key, count) ->
         match summed with
         | (last, n) :: rest when last = key -> (key, n + count) :: rest
         | _ -> (key, count) :: summed)
       []
  |> List.rev
