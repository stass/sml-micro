(* Smlnj_stub: a program test_smlnj runs in place of SML/NJ, to show
   that an SML/NJ that fails is reported as failing and never as
   agreement (design 18, "Tests").  It answers the way SML/NJ would, in
   order, every frame its argument files ask for: each load mark and
   probe written through Frame.write, and each case Oracle.observe
   answers.  A probe answers "yes", a load mark "loaded", a case "x".
   The variable SMLNJ_STUB names how it fails:

     no_banner      exits at once, status 0, without output
     old            writes the banner of release 110.98.1 and exits
     silent         qualifies, then exits without output on a comparison
     drop_last      qualifies, then answers all but the last frame
     stop_in_basis  qualifies, then answers up to the load mark of the
                    Basis file list.sml and exits 1, as SML/NJ does at a
                    file that does not type-check *)

let banner = "Standard ML of New Jersey [Version 2026.3; 64-bit]\n"

(* Each label in [text] after one of the [openings], in order. *)
let labels text =
  let openings = [ "Frame.write (\""; "Oracle.observe \"" ] in
  let next position =
    let found =
      List.filter_map
        (fun opening ->
          Option.map
            (fun at -> (at, at + String.length opening))
            (Smlnj_oracle.find_from text opening position))
        openings
    in
    match List.sort compare found with first :: _ -> Some first | [] -> None
  in
  let rec from position found =
    match next position with
    | None -> List.rev found
    | Some (_, start) -> (
        match String.index_from_opt text start '"' with
        | None -> List.rev found
        | Some stop -> from stop (String.sub text start (stop - start) :: found))
  in
  from 0 []

let answer label =
  let answer =
    if String.starts_with ~prefix:"probe-" label then "yes"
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
  match Sys.getenv_opt "SMLNJ_STUB" with
  | Some "no_banner" -> ()
  | Some "old" ->
      print_string
        "Standard ML of New Jersey (64-bit) v110.98.1 [built: Mon Jan 1]\n"
  | Some ("silent" | "drop_last" | "stop_in_basis") when probing -> qualify ()
  | Some "silent" -> ()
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
        "smlnj_stub: SMLNJ_STUB is not no_banner, old, silent, drop_last or \
         stop_in_basis";
      exit 2
