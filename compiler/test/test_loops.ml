(* The loops of graphs written by hand: each block's successors, and for
   each loop its header and its blocks. *)

let place =
  let start = { Lexing.dummy_pos with pos_fname = "loops.sml"; pos_lnum = 1; pos_cnum = 0 } in
  let span = Span.of_lexing (start, start) in
  let names, (_ : Core_name.authority) = Core_name.program_names () in
  Place.v span ~written_in:(Core_name.func names "f" span) ~entered_at:None

let block successors : Ssa_ir.block =
  let terminator : Ssa_ir.terminator =
    match successors with
    | [] -> Return []
    | [ target ] -> Jump { target; arguments = [] }
    | holds :: fails :: _ ->
        let one = Core_ir.Constant (Bool true) in
        Compare_branch
          {
            comparison =
              { operation = Equality Equal_to; at = Bool; left = one; right = one; place };
            holds;
            fails;
          }
  in
  { parameters = []; instructions = []; terminator; place }

let labels held = List.filter (fun label -> held.(label)) (List.init (Array.length held) Fun.id)
let loops graph = Loops.of_blocks (Array.of_list (List.map block graph))
let holds { Loops.header; holds; each_pass = _ } = (header, labels holds)
let each_pass { Loops.header; holds = _; each_pass } = (header, labels each_pass)

let check ?(of_loop = holds) what graph expected () =
  Alcotest.(check (list (pair int (list int)))) what expected (List.map of_loop (loops graph))

let () =
  let case what graph expected = Alcotest.test_case what `Quick (check what graph expected) in
  Alcotest.run "loops"
    [
      ( "natural loops",
        [
          case "none" [ [ 1; 2 ]; [ 2 ]; [] ] [];
          case "of one block" [ [ 1 ]; [ 1; 2 ]; [] ] [ (1, [ 1 ]) ];
          case "headed by the entry" [ [ 1; 2 ]; [ 0 ]; [] ] [ (0, [ 0; 1 ]) ];
          case "two jumps back make one"
            [ [ 1 ]; [ 2; 5 ]; [ 3; 4 ]; [ 1 ]; [ 1 ]; [] ]
            [ (1, [ 1; 2; 3; 4 ]) ];
          case "one in another"
            [ [ 1 ]; [ 2; 4 ]; [ 3; 1 ]; [ 2 ]; [] ]
            [ (1, [ 1; 2; 3 ]); (2, [ 2; 3 ]) ];
          case "a cycle with two entries is none" [ [ 1; 2 ]; [ 2 ]; [ 1; 3 ]; [] ] [];
          case "a block the entry does not reach makes none" [ [ 1 ]; []; [ 1 ] ] [];
        ] );
      ( "blocks of every pass",
        let every what graph expected =
          Alcotest.test_case what `Quick (check ~of_loop:each_pass what graph expected)
        in
        [
          every "not those of one side" [ [ 1 ]; [ 2; 5 ]; [ 3; 4 ]; [ 1 ]; [ 1 ]; [] ]
            [ (1, [ 1; 2 ]) ];
          every "the blocks where two sides meet" [ [ 1 ]; [ 2; 5 ]; [ 3; 4 ]; [ 4 ]; [ 1 ]; [] ]
            [ (1, [ 1; 2; 4 ]) ];
        ] );
    ]
