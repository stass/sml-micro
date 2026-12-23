(* Smlnj_level1: the Basis against SML/NJ's, level 1, run by
   the dune alias smlnj and by make check-smlnj.  Its argument is the
   directory of the oracle's SML files (smlnj/).  It finds [sml] (the
   variable SML, else the first [sml] in PATH), qualifies the
   installation, then compares every paired binding on the cases
   Smlnj_inputs generates, in parts that are each one SML/NJ run, and
   exits 0 only when every case's two answers are the same bytes and
   each seeded fault makes the comparison fail the way it should: a
   Basis file that does not type-check, List.partition applying its
   predicate from right to left, List.nth answering at the length,
   Array.update without its store, and a fault mapping without
   Subscript.  Every failure of a run, a missing SML/NJ and SML/NJ's own
   failures included, exits 1 naming its cause: nothing passes unrun. *)

let fail message =
  prerr_endline ("smlnj_level1: " ^ message);
  exit 1

let installed () =
  let executable path =
    Sys.file_exists path && (Unix.stat path).st_perm land 0o111 <> 0
  in
  match Sys.getenv_opt "SML" with
  | Some path -> path
  | None -> (
      let directories =
        String.split_on_char ':' (Option.value (Sys.getenv_opt "PATH") ~default:"")
      in
      match
        List.find_opt
          (fun d -> d <> "" && executable (Filename.concat d "sml"))
          directories
      with
      | Some d -> Filename.concat d "sml"
      | None ->
          fail "SML/NJ missing (no sml in PATH and SML unset)")

(* The Basis with [extra] appended to [file] (list.sml unless named),
   and that file's name as the comparison loads it. *)
let planted ?(file = "list.sml") extra =
  let index =
    match
      List.find_index
        (fun (path, _) -> Filename.basename path = file)
        Basis_text.files
    with
    | Some i -> i
    | None -> fail ("the Basis has no " ^ file ^ " to plant a fault in")
  in
  ( List.mapi
      (fun i (path, text) -> if i = index then (path, text ^ "\n" ^ extra ^ "\n") else (path, text))
      Basis_text.files,
    Printf.sprintf "basis%02d-%s" index file )

(* An answer's value line and calls line, as shown. *)
let parts answer =
  let text = Smlnj_oracle.shown answer in
  match Smlnj_oracle.find_from text "\\ncalls " 0 with
  | Some at -> (String.sub text 0 at, String.sub text at (String.length text - at))
  | None -> (text, "")

let differing outcomes =
  List.filter
    (fun (o : Smlnj_oracle.outcome) ->
      not (Smlnj_oracle.same_answer o.basis o.smlnj))
    outcomes

let describe (o : Smlnj_oracle.outcome) =
  Printf.sprintf "%s %s: the Basis answers %s, SML/NJ %s" o.case.binding
    (String.concat " " o.case.arguments)
    (Smlnj_oracle.shown o.basis) (Smlnj_oracle.shown o.smlnj)

(* The most cases one SML/NJ run compares, so that neither its time nor
   its memory grows with the Basis.  Each run also loads the Basis anew,
   about 10 CPU seconds, so much smaller parts cost more in all. *)
let cases_per_part = 1500

(* The most SML/NJ runs at one time: the host is shared with other work. *)
let runs_at_once = 4

(* The wall-clock time one SML/NJ run, one part's, may take.  The longest
   part takes about 50 CPU seconds, and took 68 seconds of wall time on a
   host with as much other work as it has cores; the limit is about ten
   times that, so a slower or busier host still finishes, while an SML/NJ
   that hangs is killed after ten minutes. *)
let deadline_seconds = 600.0

let () =
  let directory =
    if Array.length Sys.argv = 2 then Sys.argv.(1)
    else fail "usage: smlnj_level1 DIRECTORY-OF-THE-ORACLE'S-SML-FILES"
  in
  let installation =
    {
      Smlnj_oracle.program = installed ();
      environment = [ "PATH=/usr/bin:/bin" ];
      seconds = deadline_seconds;
    }
  in
  let qualified =
    match Smlnj_oracle.qualify installation with
    | Ok qualified -> qualified
    | Error failure -> fail (Smlnj_oracle.describe_failure failure)
  in
  let entries =
    match
      Smlnj_oracle.read_classification
        (In_channel.with_open_bin
           (Filename.concat directory "classification")
           In_channel.input_all)
    with
    | Ok entries -> entries
    | Error errors -> fail (String.concat "; " errors)
  in
  let cases =
    match Smlnj_inputs.cases (Basis.declarations ()) entries with
    | Ok cases -> cases
    | Error errors -> fail (String.concat "; " errors)
  in
  let cases_of binding =
    List.filter (fun (c : Smlnj_oracle.case) -> c.binding = binding) cases
  in
  let sources = Smlnj_oracle.sources ~directory ~basis:Basis_text.files in
  let compare_parts sources cases =
    Smlnj_oracle.compare_parts ~size:cases_per_part ~at_once:runs_at_once
      qualified sources entries cases
  in
  (* The one part of a seeded fault's few cases. *)
  let run_seeded sources cases =
    match compare_parts sources cases with
    | [ (_, result) ] -> result
    | parts ->
        fail (Printf.sprintf "a seeded fault's cases make %d parts" (List.length parts))
  in
  let seeded name check = function
    | Ok outcomes -> (
        match check (differing outcomes) with
        | None -> ()
        | Some what -> fail (Printf.sprintf "the seeded fault %s %s" name what))
    | Error failure ->
        fail
          (Printf.sprintf "the seeded fault %s failed the run otherwise: %s" name
             (Smlnj_oracle.describe_failure failure))
  in
  (* A Basis file that does not type-check fails to load, by name. *)
  (let basis, file = planted "structure Planted = struct val x : int = \"x\" end" in
   match run_seeded { sources with basis } (cases_of "List.length") with
   | Ok _ -> fail ("the planted Basis loaded: " ^ file)
   | Error failure ->
       let described = Smlnj_oracle.describe_failure failure in
       let expected = "SML/NJ did not finish loading " ^ file ^ ";" in
       if not (String.starts_with ~prefix:expected described) then
         fail
           ("the planted Basis failed otherwise than by not loading " ^ file
          ^ ": " ^ described));
  (* List.partition from right to left: every value agrees, the order of
     the callbacks does not. *)
  (let basis, _ =
     planted
       "structure List = struct open List fun partition p xs = List.foldr \
        (fn (x, (ys, ns)) => if p x then (x :: ys, ns) else (ys, x :: ns)) \
        ([], []) xs end"
   in
   seeded "partition right to left"
     (fun differ ->
       if differ = [] then Some "was not caught"
       else
         match
           List.find_opt
             (fun (o : Smlnj_oracle.outcome) ->
               fst (parts o.basis) <> fst (parts o.smlnj))
             differ
         with
         | Some o -> Some ("differs in a value: " ^ describe o)
         | None -> None)
     (run_seeded { sources with basis } (cases_of "List.partition")));
  (* List.nth at the length: a value against SML/NJ's Bounds. *)
  (let basis, _ =
     planted
       "structure List = struct open List fun nth (xs, i) = if i > 0 andalso \
        i = length xs then List.last xs else List.nth (xs, i) end"
   in
   seeded "nth at the length"
     (fun differ ->
       if
         List.exists
           (fun (o : Smlnj_oracle.outcome) ->
             String.starts_with ~prefix:"value " (fst (parts o.basis))
             && fst (parts o.smlnj) = "fault Bounds")
           differ
       then None
       else Some "was not caught as a value against Bounds")
     (run_seeded { sources with basis } (cases_of "List.nth")));
  (* Array.update with its store dropped: its outcome, a fault outside
     the array included, and its callbacks agree; the array's contents
     after the call do not. *)
  (let basis, _ =
     planted ~file:"array.sml"
       "structure Array = struct open Array fun update (a : 'a array, i : \
        int, _ : 'a) = ignore (Array.sub (a, i)) end"
   in
   (* An answer's outcome without its state line; the shown answer
      escapes its newlines, as [parts] expects. *)
   let before_state text =
     match Smlnj_oracle.find_from text "\\nstate " 0 with
     | Some at -> String.sub text 0 at
     | None -> text
   in
   seeded "Array.update without its store"
     (fun differ ->
       if differ = [] then Some "was not caught"
       else
         match
           List.find_opt
             (fun (o : Smlnj_oracle.outcome) ->
               before_state (fst (parts o.basis))
               <> before_state (fst (parts o.smlnj))
               || snd (parts o.basis) <> snd (parts o.smlnj))
             differ
         with
         | Some o -> Some ("differs otherwise than in the array's state: " ^ describe o)
         | None -> None)
     (run_seeded { sources with basis } (cases_of "Array.update")));
  (* A fault mapping without Subscript: SML/NJ's List.nth raises an
     exception no fault maps, which fails the run. *)
  (let line = "    | fault Subscript = SOME \"Bounds\"\n" in
   let oracle =
     match Smlnj_oracle.find_from sources.oracle line 0 with
     | Some at ->
         String.sub sources.oracle 0 at
         ^ String.sub sources.oracle (at + String.length line)
             (String.length sources.oracle - at - String.length line)
     | None -> fail "oracle.sml maps no Subscript to remove"
   in
   match run_seeded { sources with oracle } (cases_of "List.nth") with
   | Ok _ -> fail "the seeded fault Subscript unmapped was not caught"
   | Error failure ->
       let described = Smlnj_oracle.describe_failure failure in
       let has text = Option.is_some (Smlnj_oracle.find_from described text 0) in
       if
         not
           (String.starts_with ~prefix:"case List.nth/" described
           && has "/smlnj raised exception Subscript")
       then
         fail ("the seeded fault Subscript unmapped failed otherwise: " ^ described));
  let parts = compare_parts sources cases in
  let outcomes =
    List.concat_map (fun (_, result) -> Result.value result ~default:[]) parts
  in
  let differ = differing outcomes in
  List.iter (fun o -> prerr_endline ("smlnj_level1: differs: " ^ describe o)) differ;
  let failed =
    List.filter_map
      (fun (part, result) ->
        match result with
        | Ok _ -> None
        | Error failure ->
            Some
              (Smlnj_oracle.describe_part part ^ ": "
              ^ Smlnj_oracle.describe_failure failure))
      parts
  in
  List.iter (fun failure -> prerr_endline ("smlnj_level1: " ^ failure)) failed;
  if failed <> [] || differ <> [] then
    fail
      (Printf.sprintf "%d of %d parts failed; %d of the %d cases answered differ"
         (List.length failed) (List.length parts) (List.length differ)
         (List.length outcomes));
  Printf.printf "smlnj_level1: %d cases of %d bindings agree\n"
    (List.length outcomes)
    (List.length (List.sort_uniq compare (List.map (fun (c : Smlnj_oracle.case) -> c.binding) cases)))
