(* Smlnj_stub: a program test_smlnj runs in place of SML/NJ, to show
   that an SML/NJ that fails is reported as failing and never as
   agreement.  It answers the way SML/NJ would, in
   order, every frame its argument files ask for: each load mark and
   probe written through Frame.write, and each case Oracle.observe
   answers.  A probe answers "yes", a load mark "loaded", a case "x".
   The variable SMLNJ_STUB names how it fails:

     no_banner      exits at once, status 0, without output
     old            writes the banner of release 110.99.6.1, of the 110
                    series, and exits
     old_year       writes the banner of release 2026.2, numbered by
                    year, and exits
     silent         qualifies, then exits without output on a comparison
     drop_last      qualifies, then answers all but the last frame
     stop_in_basis  qualifies, then answers up to the load mark of the
                    Basis file list.sml and exits 1, as SML/NJ does at a
                    file that does not type-check
     hang           starts, then sleeps 30 seconds without output, as an
                    SML/NJ that never finishes would
     no_int64       answers the probe of Int64 "no", as an installation
                    without Int64 would
     crash          qualifies, then ends itself with SIGSEGV on a comparison
     differ         qualifies, then answers "y" for SML/NJ's side

   A mode of a comparison, silent, drop_last, stop_in_basis, hang, crash or
   differ, may name a binding, MODE@BINDING: it then fails only on a
   comparison with a case of BINDING, and answers every other run in
   full, as the mode answers does every run. *)

let banner = "Standard ML of New Jersey [Version 2026.3; 64-bit]\n"

(* Each label in [text] after one of the [openings], in order; a stem
   after Oracle.both stands for its two labels. *)
let labels text =
  let openings = [ "Frame.write (\""; "Oracle.both \"" ] in
  let next position =
    let found =
      List.filter_map
        (fun opening ->
          Option.map
            (fun at -> (at, at + String.length opening, opening))
            (Smlnj_oracle.find_from text opening position))
        openings
    in
    match List.sort compare found with first :: _ -> Some first | [] -> None
  in
  let rec from position found =
    match next position with
    | None -> List.rev found
    | Some (_, start, opening) -> (
        match String.index_from_opt text start '"' with
        | None -> List.rev found
        | Some stop ->
            let label = String.sub text start (stop - start) in
            let asked =
              if opening = "Oracle.both \"" then
                [ label ^ "/smlnj"; label ^ "/basis" ]
              else [ label ]
            in
            from stop (asked @ found))
  in
  from 0 []

let answer label =
  let answer =
    if label = "probe-Int64" && Sys.getenv_opt "SMLNJ_STUB" = Some "no_int64"
    then "no"
    else if String.starts_with ~prefix:"probe-" label then "yes"
    else if String.starts_with ~prefix:"load/" label then "loaded"
    else "x"
  in
  print_string (Smlnj_oracle.frame label "complete" answer)

let () =
  let files = List.tl (Array.to_list Sys.argv) in
  let asked =
    List.concat_map
      (fun path -> labels (In_channel.with_open_bin path In_channel.input_all))
      files
  in
  let probing = List.map Filename.basename files = [ "probe.sml" ] in
  let qualify () =
    print_string banner;
    List.iter answer asked
  in
  let mode =
    match Option.map (String.split_on_char '@') (Sys.getenv_opt "SMLNJ_STUB") with
    | Some [ mode; binding ] ->
        if List.exists (String.starts_with ~prefix:(binding ^ "/")) asked then
          Some mode
        else Some "answers"
    | Some [ mode ] -> Some mode
    | Some _ | None -> None
  in
  match mode with
  | Some "answers" -> qualify ()
  | Some "no_banner" -> ()
  | Some "old" ->
      print_string
        "Standard ML of New Jersey (64-bit) v110.99.6.1 [built: Mon Jan 1]\n"
  | Some "old_year" ->
      print_string "Standard ML of New Jersey [Version 2026.2; 64-bit]\n"
  | Some ("silent" | "drop_last" | "stop_in_basis" | "no_int64" | "crash" | "differ")
    when probing ->
      qualify ()
  | Some "silent" -> ()
  | Some "hang" -> Unix.sleepf 30.0
  | Some "crash" -> Unix.kill (Unix.getpid ()) Sys.sigsegv
  | Some "differ" ->
      print_string banner;
      List.iter
        (fun label ->
          if String.ends_with ~suffix:"/smlnj" label then
            print_string (Smlnj_oracle.frame label "complete" "y")
          else answer label)
        asked
  | Some "drop_last" -> (
      print_string banner;
      match List.rev asked with
      | [] -> ()
      | _last :: earlier -> List.iter answer (List.rev earlier))
  | Some "stop_in_basis" ->
      print_string banner;
      let stop label =
        String.starts_with ~prefix:"load/basis" label
        && String.ends_with ~suffix:"-list.sml" label
      in
      List.iter answer
        (List.take_while (fun label -> not (stop label)) asked);
      print_string "list.sml:1.1 Error: operator and operand do not agree\n";
      exit 1
  | _ ->
      prerr_endline
        "smlnj_stub: SMLNJ_STUB is not no_banner, old, old_year, silent, \
         drop_last, stop_in_basis, hang, no_int64, crash or differ, \
         one of these and @BINDING, or answers";
      exit 2
