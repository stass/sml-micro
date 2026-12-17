(* Smlnj_level1: the Basis against SML/NJ's, level 1 of design 18, run by
   the dune alias smlnj.  It finds [sml] (the variable SML, else the first
   [sml] in PATH), qualifies the installation, then compares the cases
   below, a smoke run of List bindings on fixed inputs, and exits 0 only
   when every case's two answers are the same bytes and a Basis with a
   file planted that does not type-check fails to load, naming that
   file.  Every failure of the run, SML/NJ's own included, exits 1
   naming its cause. *)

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
      | None -> fail "SML/NJ is not installed: no sml in PATH and SML unset")

(* The fixed inputs: the empty list, one element, several, an index at
   -1, 0, the last element and the length, and predicates that record
   their arguments, so the order of callbacks is compared too. *)
let cases =
  let case binding printer arguments =
    { Smlnj_oracle.binding; printer; arguments }
  in
  let ints = "Oracle.list Oracle.int" in
  let even = "Oracle.callback Oracle.int (fn x => x mod 2 = 0)" in
  let minus =
    "Oracle.callback (Oracle.pair (Oracle.int, Oracle.int)) (fn (x, a) => x - a)"
  in
  [
    case "List.length" "Oracle.int" [ "[]" ];
    case "List.length" "Oracle.int" [ "[1, 2, 3]" ];
    case "List.rev" ints [ "[1, 2, 3]" ];
    case "List.nth" "Oracle.int" [ "([7, 8, 9], ~1)" ];
    case "List.nth" "Oracle.int" [ "([7, 8, 9], 0)" ];
    case "List.nth" "Oracle.int" [ "([7, 8, 9], 2)" ];
    case "List.nth" "Oracle.int" [ "([7, 8, 9], 3)" ];
    case "List.hd" "Oracle.int" [ "[]" ];
    case "List.filter" ints [ even; "[1, 2, 3, 4]" ];
    case "List.partition" ("Oracle.pair (" ^ ints ^ ", " ^ ints ^ ")")
      [ even; "[1, 2, 3, 4]" ];
    case "List.foldl" "Oracle.int" [ minus; "0"; "[1, 2, 3]" ];
    case "List.foldr" "Oracle.int" [ minus; "0"; "[1, 2, 3]" ];
    (* SML/NJ runs the Basis's Int.~ and Int.abs at its 63-bit int: at
       minInt only the observation's range check gives SMLMicro's
       Overflow (design 18, "Level 1"). *)
    case "Int.~" "Oracle.int" [ "~2147483648" ];
    case "Int.~" "Oracle.int" [ "~2147483647" ];
    case "Int.abs" "Oracle.int" [ "~2147483648" ];
    case "Int.abs" "Oracle.int" [ "2147483647" ];
    (* SML raises Domain on a NaN, a fault only from a conversion. *)
    case "Real.floor" "Oracle.int" [ "0.0 / 0.0" ];
    case "Real.floor" "Oracle.int" [ "~2.5" ];
  ]

(* The Basis with List's file followed by a declaration that does not
   type-check, and that file's name as the comparison loads it. *)
let planted =
  let plant (path, text) =
    if Filename.basename path = "list.sml" then
      (path, text ^ "\nstructure Planted = struct val x : int = \"x\" end\n")
    else (path, text)
  in
  let index =
    match
      List.find_index
        (fun (path, _) -> Filename.basename path = "list.sml")
        Basis_text.files
    with
    | Some i -> i
    | None -> fail "the Basis has no list.sml to plant a fault in"
  in
  (List.map plant Basis_text.files, Printf.sprintf "basis%02d-list.sml" index)

let () =
  let installation =
    { Smlnj_oracle.program = installed (); environment = [ "PATH=/usr/bin:/bin" ] }
  in
  let qualified =
    match Smlnj_oracle.qualify installation with
    | Ok qualified -> qualified
    | Error failure -> fail (Smlnj_oracle.describe_failure failure)
  in
  let entries =
    match
      Smlnj_oracle.read_classification
        (In_channel.with_open_bin "smlnj/classification" In_channel.input_all)
    with
    | Ok entries -> entries
    | Error errors -> fail (String.concat "; " errors)
  in
  (let basis, file = planted in
   match Smlnj_oracle.compare_cases qualified ~basis entries cases with
   | Ok _ -> fail ("the planted Basis loaded: " ^ file)
   | Error failure ->
       let described = Smlnj_oracle.describe_failure failure in
       let expected = "SML/NJ did not finish loading " ^ file ^ ";" in
       if not (String.starts_with ~prefix:expected described) then
         fail
           ("the planted Basis failed otherwise than by not loading " ^ file
          ^ ": " ^ described));
  match
    Smlnj_oracle.compare_cases qualified ~basis:Basis_text.files entries cases
  with
  | Error failure -> fail (Smlnj_oracle.describe_failure failure)
  | Ok outcomes ->
      let differing =
        List.filter
          (fun (o : Smlnj_oracle.outcome) ->
            not (Smlnj_oracle.same_answer o.basis o.smlnj))
          outcomes
      in
      List.iter
        (fun (o : Smlnj_oracle.outcome) ->
          prerr_endline
            (Printf.sprintf
               "smlnj_level1: %s %s differs: the Basis answers %s, SML/NJ %s"
               o.case.binding
               (String.concat " " o.case.arguments)
               (Smlnj_oracle.shown o.basis)
               (Smlnj_oracle.shown o.smlnj)))
        differing;
      if differing <> [] then exit 1;
      Printf.printf "smlnj_level1: %d cases agree\n" (List.length outcomes)
