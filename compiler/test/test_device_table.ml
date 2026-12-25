(* The [devices] table of a project file against the devices that a program takes:
   what the image asks for, and each refusal by its whole text; then hostile
   tables.  Entries takes the place of a program's typed entries. *)

let kinds_text =
  "structure = \"Bus\"\n\
   [kind.device]\n\
   ends = [\"cancel\"]\n\
   default_end = \"cancel\"\n\
   identity = [\"address\"]\n\
   [kind.device.parameters]\n\
   address = { type = \"u8\", least = 8, greatest = 119 }\n\
   pull = { words = [\"up\", \"down\", \"none\"], default = \"none\" }\n\
   offset = { type = \"i8\", default = -2 }\n\
   fast = { type = \"bool\", default = false }\n\
   [kind.device.operations]\n\
   read = { form = \"call\", price = 1 }\n"

let kinds =
  match Kinds.with_product [ ("bus.toml", kinds_text) ] with
  | Ok kinds -> kinds
  | Error reason -> failwith reason

let device kind field : Process_entry.device = { field; kind }
let pin = device "Pin.output"
let bus = device "Bus.device"

let process name =
  Printf.sprintf
    "[[process]]\nname = \"%s\"\nentry = \"main\"\nstart = 1\nstack_bytes = 1024\n\
     heap_space_bytes = 2048\nscratch_bytes = 0\non_fault = \"stop\"\n"
    name

let app = "[app]\nmax_message_bytes = 48\n"

(* A file of [devices], whose table begins on line 1, and what it asks for. *)
let file classes devices =
  devices ^ app ^ String.concat "" (List.map (fun (name, _) -> process name) classes)

let asked ?(classes = [ ("blink", [ pin "led" ]) ]) devices =
  Result.bind (Manifest.read ~path:"blink.toml" (file classes devices)) (fun (manifest : Manifest.t) ->
      let given (stated : Manifest.process_class) (name, devices) = (name, stated.table, devices) in
      Device_table.requests manifest.devices ~kinds (List.map2 given manifest.classes classes))

let table lines = "[devices]\n" ^ lines ^ "\n"

(* {1 What is asked} *)

let request device values : Container.request = { device; values; end_policy = 1 }

let asks () =
  let is what ?classes lines expected =
    Alcotest.(check bool) what true (asked ?classes (table lines) = Ok expected)
  in
  (* The end policies of a pin are high, hold, low and release. *)
  let released device : Container.request = { device; values = []; end_policy = 4 } in
  is "a name" "led = \"D7\"" [ ("led", released "D7") ];
  is "a table of the name alone" "led = { on = \"D7\" }" [ ("led", released "D7") ];
  is "a table under a header" "[devices.led]\non = \"D7\"" [ ("led", released "D7") ];
  is "the longest name" ("led = \"" ^ String.make 31 '~' ^ "\"") [ ("led", released (String.make 31 '~')) ];
  let classes = [ ("a", [ bus "x"; bus "y" ]); ("b", [ pin "led'" ]) ] in
  (* The parameters are address, fast, offset and pull, a word by its place among
     down, none and up. *)
  is "parameters and defaults" ~classes
    "x = { address = 8, on = \"I2C0\" }\n\"led'\" = \"D7\"\n\
     y = { on = \"I2C0\", address = 119, pull = \"up\", offset = 127, fast = true }"
    [ ("x", request "I2C0" [ 8; 0; -2; 1 ]); ("led'", released "D7"); ("y", request "I2C0" [ 119; 1; 127; 2 ]) ];
  is "one name as two kinds"
    ~classes:[ ("a", [ bus "x"; pin "led" ]) ]
    "led = \"D7\"\nx = { on = \"D7\", address = 8 }"
    [ ("led", released "D7"); ("x", request "D7" [ 8; 0; -2; 1 ]) ];
  Alcotest.(check bool) "no device and no table" true (asked ~classes:[ ("a", []) ] "" = Ok []);
  Alcotest.(check bool) "no device and an empty table" true (asked ~classes:[ ("a", []) ] (table "") = Ok [])

(* {1 Refusals} *)

let where = "where NAME is the name that the board prints beside it, such as D7 or I2C0"
let led_line = "led = \"NAME\", " ^ where
let bus_line = "x = { on = \"NAME\", address = 8 }, " ^ where
let one_bus = [ ("a", [ bus "x" ]) ]
let no_name name =
  ": \"" ^ name ^ "\" is no name that a board prints, which has 1 to 31 letters, digits and marks of \
   ASCII and no blank: write "

let refusals =
  [ ( "a device that no entry takes", None, table "led = \"D7\"\nlamp = \"D8\"",
      "3:1: [devices] lamp: no entry of the program takes a device of this name, only led (Pin.output)" );
    ( "one of several", Some [ ("a", [ pin "led"; pin "red" ]); ("b", [ bus "x" ]) ], table "  lde = \"D7\"",
      "2:3: [devices] lde: no entry of the program takes a device of this name, only led (Pin.output), \
       red (Pin.output) and x (Bus.device)" );
    ( "a line of a program without devices", Some [ ("a", []) ], table "led = \"D7\"",
      "2:1: [devices] led: no entry of the program takes a device: remove the line" );
    ( "a device without a line", None, table "",
      "1:1: [devices] has no line for led, which the program takes: add " ^ led_line );
    ( "a device whose kind needs a parameter, without a line", Some one_bus, table "",
      "1:1: [devices] has no line for x, which the program takes: add " ^ bus_line );
    ( "a field that stands in quotes, without a line", Some [ ("a", [ pin "led'" ]) ], table "",
      "1:1: [devices] has no line for led', which the program takes: add \"led'\" = \"NAME\", " ^ where );
    ( "no table", None, "",
      "3:1: [[process]] the entry of the class blink takes a device led, and the file has no [devices] \
       table: add it, and under it " ^ led_line );
    ( "no table, for the second class", Some [ ("a", []); ("b", [ pin "led" ]) ], "",
      "11:1: [[process]] the entry of the class b takes a device led, and the file has no [devices] \
       table: add it, and under it " ^ led_line );
    ("the table is a value", None, "devices = 7\n", "1:1: devices is not a [devices] table");
    ( "a number for a name", None, table "led = 7",
      "2:1: [devices] led is not the name of a device: write " ^ led_line );
    ( "a list for a name", None, table "led = [\n  \"D7\",\n  \"D8\" ]",
      "4:3: [devices] led is not the name of a device: write " ^ led_line );
    ( "a number under on", None, table "led = { on = 7 }",
      "2:9: [devices] led on is not the name of a device: write " ^ led_line );
    ( "a name without its quotes", None, table "led = D7",
      "2:7: not TOML: Malformed key-value pair (missing value?); a value that is text stands in quotes, as \
       in key = \"text\"" );
    ( "a line twice", None, table "led = \"D7\"\nled = \"D8\"",
      "3:1: not TOML: duplicate key 'led' overrides a value of type string with a value of type string: \
       remove one of the two" );
    ( "an unknown parameter of a kind without one", None, table "led = { on = \"D7\", pull = \"up\" }",
      "2:20: [devices] led pull: Pin.output has no parameters: remove it" );
    ( "an unknown parameter", Some one_bus, table "x = { on = \"I2C0\", adress = 8 }",
      "2:20: [devices] x adress: Bus.device has no parameter of this name, only address, fast, offset \
       and pull" );
    ( "an end policy", None, table "led = { on = \"D7\", end = \"high\" }",
      "2:20: [devices] led end: a choice of what a device does when the app ends is not offered: remove \
       it, and the default of Pin.output holds, which is release" );
    ( "a table without the name", None, table "led = { }",
      "2:1: [devices] led has no key on, the name of the device: write " ^ led_line );
    ( "a parameter without a value", Some one_bus, table "x = { on = \"I2C0\" }",
      "2:1: [devices] x states no address, a parameter without a default of Bus.device: write " ^ bus_line );
    ( "a name alone for a kind that needs a parameter", Some one_bus, table "x = \"I2C0\"",
      "2:1: [devices] x states no address, a parameter without a default of Bus.device: write " ^ bus_line );
    ( "a number out of range", Some one_bus, table "x = { on = \"I2C0\", address = 0x78 }",
      "2:20: [devices] x address is not from 8 to 119" );
    ( "a text for a number", Some one_bus, table "x = { on = \"I2C0\", address = \"8\" }",
      "2:20: [devices] x address is not an integer" );
    ( "a parameter of a field named as it", Some [ ("a", [ bus "address" ]) ],
      table "address = { on = \"I2C0\", address = 300 }",
      "2:26: [devices] address address is not from 8 to 119" );
    ( "a text that is not TOML after one of several lines", None, table "led = \"\"\"\nD7\"\"\"\nx = D7",
      " not TOML: Malformed key-value pair (missing value?)" );
    ( "a word that is none", Some one_bus, table "x = { on = \"I2C0\", address = 8, pull = \"left\" }",
      "2:33: [devices] x pull: left is none of the words down, none, up" );
    ( "a number for a flag", Some one_bus, table "x = { on = \"I2C0\", address = 8, fast = 1 }",
      "2:33: [devices] x fast is not true or false" );
    ( "a pin twice", Some [ ("a", [ pin "led"; pin "lamp" ]) ], table "led = \"D7\"\nlamp = \"D7\"",
      "3:1: [devices] lamp: led has the device \"D7\" already: write another name for one of the two" );
    ( "an address twice on one bus", Some [ ("a", [ bus "x" ]); ("b", [ bus "y" ]) ],
      table "y = { on = \"I2C0\", address = 8 }\nx = { on = \"I2C0\", address = 8, fast = true }",
      "3:1: [devices] x: y has the device \"I2C0\" already: write another name or another address for one \
       of the two" );
    ( "a field of two classes", Some [ ("a", [ pin "led" ]); ("b", [ pin "led" ]) ], table "led = \"D7\"",
      "13:1: [[process]] the entries of the classes a and b both take a device led: each class needs \
       an entry of its own, whose field has a name of its own, so that each has a line in [devices]" );
    ("an empty name", None, table "led = \"\"", "2:1: [devices] led" ^ no_name "" ^ led_line);
    ( "a name with a control character", None, table "led = \"D7\\u001b[2J\"",
      "2:1: [devices] led" ^ no_name "D7\\027[2J" ^ led_line );
    ( "a name that is not ASCII", None, table "led = \"D\xc3\xa9\"",
      "2:1: [devices] led" ^ no_name "D\\195\\169" ^ led_line );
    ("a name with a blank", None, table "led = \"D 7\"", "2:1: [devices] led" ^ no_name "D 7" ^ led_line);
    ( "a name of 32 characters", None, table ("led = \"" ^ String.make 32 'D' ^ "\""),
      "2:1: [devices] led" ^ no_name (String.make 32 'D') ^ led_line );
    ( "a key with a control character", None, table "\"l\\u001bd\" = \"D7\"",
      "2:1: [devices] l\\027d: no entry of the program takes a device of this name, only led (Pin.output)" )
  ]

let refusal (what, classes, devices, reason) =
  Alcotest.test_case what `Quick (fun () ->
      match asked ?classes devices with
      | Ok _ -> Alcotest.fail "not refused"
      | Error text -> Alcotest.(check string) "the line" ("blink.toml:" ^ reason) text)

(* {1 Hostile tables} *)

module Gen = QCheck2.Gen

let words =
  [ "["; "]"; "{"; "}"; "="; "."; ","; "\n"; "\n"; "\""; "\"\"\""; "'"; "\\"; "#"; "led"; "x"; "x.on"; "on"; "end";
    "address"; "pull"; "fast"; "\"D7\""; "\"I2C0\""; "\"up\""; "\"\\u001b[2J\""; "\"\xc3\xa9\""; "8"; "-1"; "true";
    "led = \"D7\"\n"; "x = { on = \"I2C0\", address = 8 }\n"; "[devices]"; "[devices.x]\n"; "\255"; "\000"; " " ]

let table_gen =
  let valid = "led = \"D7\"\nx = { on = \"I2C0\", address = 8, pull = \"up\" }\n" in
  Gen.(
    map (String.concat "") (list_size (int_range 0 10) (oneof_list words)) >>= fun piece ->
    pair (int_range 0 (String.length valid)) (int_range 0 20) >>= fun (at, cut) ->
    let resumed = min (String.length valid) (at + cut) in
    let after = String.sub valid resumed (String.length valid - resumed) in
    oneof_list [ piece; String.sub valid 0 at ^ piece ^ after ])

(* A refusal is a line of printable ASCII with the file's name and a place in the
   text, if any, and what is asked for is what a request can hold, of values that
   the kinds admit. *)
let answered lines =
  let is_printable c = c >= ' ' && c <= '~' in
  let admitted (field, ({ device; values; end_policy } : Container.request)) =
    device <> "" && String.length device <= 31
    && String.for_all (fun c -> c > ' ' && is_printable c) device
    &&
    match (field, values) with
    | "led", [] -> end_policy = 4
    | "x", [ address; fast; offset; pull ] ->
        end_policy = 1 && address >= 8 && address <= 119 && (fast = 0 || fast = 1) && offset >= -128
        && offset <= 127 && pull >= 0 && pull <= 2
    | _ -> false
  in
  let classes = [ ("a", [ pin "led"; bus "x" ]) ] in
  let is_place line column =
    match List.nth_opt (String.split_on_char '\n' (file classes (table lines))) (line - 1) with
    | Some text -> column >= 1 && column <= String.length text + 1
    | None -> false
  in
  match asked ~classes (table lines) with
  | Error reason ->
    String.starts_with ~prefix:"blink.toml:" reason && String.for_all is_printable reason
    && (match Scanf.sscanf_opt reason "blink.toml:%u:%u:" (fun line column -> (line, column)) with
       | Some (line, column) -> is_place line column
       | None -> String.starts_with ~prefix:"blink.toml: " reason)
  | Ok requests -> List.length requests = 2 && List.for_all admitted requests

let any_table =
  QCheck_alcotest.to_alcotest
    ~rand:(Random.State.make [| 139 |])
    (QCheck2.Test.make ~name:"any table is answered" ~count:20_000 ~print:String.escaped table_gen answered)

let () =
  Alcotest.run "device table"
    [ ("asked", [ Alcotest.test_case "requests" `Quick asks ]);
      ("refused", List.map refusal refusals);
      ("hostile", [ any_table ]) ]
