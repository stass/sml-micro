(* Fuzz targets of the two readers of untrusted input in Code: Dis reads
   bytes, Asm reads text.

   Each target takes any input and checks that the reader answers without
   raising, and that an input it accepts round-trips: bytes that
   disassemble assemble back to the same bytes, and text that assembles
   disassembles to text that assembles to the same bytes.  Inputs are
   random bytes and random text over the characters instruction text uses,
   and, so that the generators reach past the first refusal, bytes
   of instructions whose opcode is mostly one of the table, and lines built from the
   table's mnemonics with random operand words.  The random state has a
   fixed seed; the counts bound the time a gate run spends. *)

let opcode_numbers =
  List.map (fun opcode -> (Isa.opcode_info opcode).number) Isa.opcode_list

let mnemonics =
  List.map (fun opcode -> (Isa.opcode_info opcode).mnemonic) Isa.opcode_list

module Gen = QCheck2.Gen

(* A byte that is usually an opcode, then as many bytes as that opcode's
   instruction has, or a few. *)
let instruction_gen =
  let length_of number =
    match Isa.opcode_of_number number with
    | Some opcode -> (Isa.opcode_info opcode).length
    | None -> 1
  in
  let from number =
    Gen.map
      (fun operands -> String.make 1 (Char.chr number) ^ operands)
      (Gen.string_size (Gen.return (length_of number - 1)))
  in
  Gen.bind (Gen.oneof [ Gen.oneof_list opcode_numbers; Gen.int_range 0 0xFF ]) from

let bytes_gen =
  Gen.oneof
    [ Gen.string_size (Gen.int_range 0 64);
      Gen.map (String.concat "") (Gen.list_size (Gen.int_range 0 32) instruction_gen) ]

let word_chars = [ 'r'; '+'; '-'; '0'; '1'; '5'; '9' ]

let word_gen =
  Gen.oneof
    [ Gen.oneof_list mnemonics;
      Gen.string_size ~gen:(Gen.oneof_list word_chars) (Gen.int_range 0 7);
      Gen.map (Printf.sprintf "r%d") (Gen.int_range (-2) 300);
      Gen.map Int.to_string (Gen.int_range (-40000) 70000) ]

let separator_gen = Gen.oneof_list [ " "; ","; " , "; "\t"; ""; ";" ]

let line_gen =
  let join parts =
    String.concat "" (List.concat_map (fun (word, sep) -> [ word; sep ]) parts)
  in
  let parts = Gen.pair word_gen separator_gen in
  Gen.map join (Gen.list_size (Gen.int_range 0 6) parts)

let text_char_gen =
  Gen.oneof [ Gen.printable; Gen.oneof_list [ '\n'; '\t'; ';'; ','; '\xFF' ] ]

let text_gen =
  Gen.oneof
    [ Gen.string_size ~gen:text_char_gen (Gen.int_range 0 80);
      Gen.map
        (String.concat "\n")
        (Gen.list_size (Gen.int_range 0 8) line_gen) ]

let dis_round_trips bytes =
  match Dis.disassemble bytes with
  | Error _ -> true
  | Ok text -> Asm.assemble text = Ok bytes

let listing_reassembles bytes =
  match Dis.disassemble bytes with
  | Error _ -> false
  | Ok listing -> Asm.assemble listing = Ok bytes

let asm_round_trips text =
  match Asm.assemble text with
  | Error _ -> true
  | Ok bytes -> listing_reassembles bytes

let dis_target =
  QCheck2.Test.make
    ~name:"dis answers any bytes, and what it reads round-trips"
    ~count:20_000
    ~print:String.escaped
    bytes_gen
    dis_round_trips

let asm_target =
  QCheck2.Test.make
    ~name:"asm answers any text, and what it reads round-trips"
    ~count:20_000
    ~print:String.escaped
    text_gen
    asm_round_trips

let () =
  Alcotest.run
    "fuzz code"
    [ ( "targets",
        [ QCheck_alcotest.to_alcotest
            ~rand:(Random.State.make [| 5 |])
            dis_target;
          QCheck_alcotest.to_alcotest
            ~rand:(Random.State.make [| 7 |])
            asm_target ] ) ]
