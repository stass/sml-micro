(* Tests of the builds that follow one a limit refuses (Driver): the choices
   given up in their order, each once and none taken back; and programs that
   fill a frame under the compiler's choices, which compile without some. *)

let compiled ?(options = Driver.chosen) text =
  match Driver.program options ~path:"test.sml" text with
  | Ok _ -> ()
  | Error (Refused texts) -> Alcotest.fail (String.concat "\n" texts)
  | Error (Internal what) -> Alcotest.fail what

(* The options once each choice is given up after those before it, from
   [options], the first. *)
let in_turn options =
  List.rev
    (List.fold_left
       (fun builds give_up -> give_up (List.hd builds) :: builds)
       [ options ] Driver.choices_given_up)

let ends_plainest () =
  Alcotest.check Alcotest.bool "every choice of the plainest build is one given up" true
    (List.nth (in_turn Driver.chosen) (List.length Driver.choices_given_up)
    = Driver.plainest Driver.chosen)

let each_changes () =
  let builds = in_turn Driver.chosen in
  List.iteri
    (fun at give_up ->
      let build = List.nth builds at in
      if give_up build = build then Alcotest.failf "choice %d is given up before its turn" at)
    Driver.choices_given_up

(* Whatever the builds start from, giving a choice up changes nothing in a
   build that comes after. *)
let none_returns options () =
  let builds = in_turn options in
  List.iteri
    (fun at give_up ->
      List.iteri
        (fun later build ->
          if later > at && give_up build <> build then
            Alcotest.failf "choice %d is back in build %d" at later)
        builds)
    Driver.choices_given_up

(* A function that holds [refs] elements of an array over a write to it, each
   in a ref too, and reads [elements] of another array on both sides of a
   write to a third: loads that telling the arrays apart, or following what
   the refs hold, keeps in slots all at once. *)
let loads_over_writes ~refs ~elements =
  let lines count line = String.concat "" (List.init count (fun at -> line (at + 1))) in
  let sum name factor =
    Printf.sprintf "    val %s0 = 0\n" name
    ^ lines elements (fun at ->
          Printf.sprintf "    val %s%d = %s%d * %d + Array.sub (tab, %d)\n" name at name (at - 1)
            factor at)
  in
  String.concat ""
    [
      "fun work (inp : int array, tab : int array, other : int array, q : int ref) =\n  let\n";
      lines refs (fun at -> Printf.sprintf "    val x%d = Array.sub (inp, %d)\n" at at);
      "    val () = Array.update (inp, 0, 1)\n";
      lines refs (fun at -> Printf.sprintf "    val a%d = ref x%d\n" at at);
      "    val () = q := 5\n";
      sum "s" 3;
      Printf.sprintf "    val () = Array.update (other, 0, s%d)\n" elements;
      sum "t" 11;
      Printf.sprintf "    val () = q := t%d\n    val z0 = 0\n" elements;
      lines refs (fun at -> Printf.sprintf "    val z%d = z%d * 5 + x%d\n" at (at - 1) at);
      Printf.sprintf "    val () = q := z%d\n    val w0 = 0\n" refs;
      lines refs (fun at -> Printf.sprintf "    val w%d = w%d * 7 + !a%d\n" at (at - 1) at);
      Printf.sprintf "  in z%d + w%d + !q end\n" refs refs;
      Printf.sprintf
        "fun main () = work (Array.array (%d, 2), Array.array (%d, 3), Array.array (2, 4), ref 1)\n"
        (refs + 1) (elements + 1);
    ]

(* A function with 135 products of two loads that only its last branch adds up,
   which work moved to that branch holds as 270 operands; with [twice] values
   computed on both sides of a loop, [pairs] elements read again after writes
   to other arrays, and [refs] refs written last and never read, each of which
   takes a slot less under another choice.  So it fits with work left where it
   is and every other choice on, and not with fewer. *)
let products_for_a_branch ~twice ~pairs ~refs =
  let lines count line = String.concat "" (List.init count (fun at -> line (at + 1))) in
  let sums = twice + pairs in
  String.concat ""
    [
      "fun work (inp : int array, tab : int array, other : int array, q : int ref, n0 : int, m0 : \
       int) =\n  let\n    val n = n0 mod 16\n    val m = m0 mod 16\n";
      lines refs (Printf.sprintf "    val l%d = ref n\n");
      lines pairs (fun at -> Printf.sprintf "    val t%d = Array.sub (tab, %d)\n" at at);
      lines 135 (fun at ->
          Printf.sprintf
            "    val e%d = Array.sub (inp, %d)\n    val f%d = Array.sub (inp, %d)\n\
            \    val g%d = (e%d mod 16) * (f%d mod 16)\n"
            at at at (300 + at) at at at);
      lines twice (fun at ->
          Printf.sprintf
            "    val x%d = Array.sub (inp, %d)\n    val c%d = (x%d mod 16) * %d\n" at at at at
            (at + 3));
      "    val () = Array.update (inp, 0, n)\n    val () = Array.update (other, 0, n)\n\
      \    val () = q := 5\n    fun go (i, v) = if i >= n then v else go (i + 1, i)\n\
      \    val z0 = go (0, m)\n";
      lines refs (fun at -> Printf.sprintf "    val () = l%d := n + %d\n" at at);
      lines twice (fun at -> Printf.sprintf "    val d%d = (x%d mod 16) * %d\n" at at (at + 3));
      lines pairs (fun at -> Printf.sprintf "    val u%d = Array.sub (tab, %d)\n" at at);
      lines sums (fun at ->
          let product =
            if at <= twice then Printf.sprintf "c%d * d%d" at at
            else Printf.sprintf "t%d * u%d" (at - twice) (at - twice)
          in
          Printf.sprintf "    val z%d = z%d * 5 + %s\n" at (at - 1) product);
      Printf.sprintf "  in z%d + (if n = 1 then 0%s else 0) + !q end\n" sums
        (lines 135 (Printf.sprintf " + g%d"));
      "fun main () =\n  let val nn = Array.array (2, 3)\n\
      \  in work (Array.array (700, 2), Array.array (700, 3), Array.array (2, 4), ref 1,\n\
      \    Array.sub (nn, 0), Array.sub (nn, 1)) end\n";
    ]

let filling name text = Alcotest.test_case name `Quick (fun () -> compiled text)

let () =
  Alcotest.run "simpler builds"
    [
      ( "order",
        [
          Alcotest.test_case "ends in the plainest build" `Quick ends_plainest;
          Alcotest.test_case "each choice has its turn" `Quick each_changes;
          Alcotest.test_case "none returns" `Quick (none_returns Driver.chosen);
          Alcotest.test_case "none that is off returns" `Quick
            (none_returns (Driver.plainest Driver.chosen));
        ] );
      ( "frames",
        [
          filling "refs and elements over writes" (loads_over_writes ~refs:150 ~elements:150);
          filling "many refs over writes" (loads_over_writes ~refs:220 ~elements:60);
          filling "a branch's work beside refs"
            (products_for_a_branch ~twice:65 ~pairs:0 ~refs:70);
          filling "a branch's work beside elements over writes"
            (products_for_a_branch ~twice:0 ~pairs:100 ~refs:0);
        ] );
    ]
