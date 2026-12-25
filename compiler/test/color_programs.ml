(* Color_programs: programs over the colors of [Color], for the differential
   test. *)

(* A color of its parts, white first. *)
let color (white, red, green, blue) =
  Printf.sprintf "0wx%02X%02X%02X%02X" white red green blue

let held n = max 0 (min 255 n)

(* The wheel by its three edges, red, green and blue, 85 places apart: a color
   between two of them is as much of each as the place is near it. *)
let wheel place =
  let n = ((place mod 256) + 256) mod 256 in
  let into = 3 * (n mod 85) in
  match n / 85 with
  | 0 -> (0, 255 - into, into, 0)
  | 1 -> (0, 0, 255 - into, into)
  | 2 -> (0, into, 0, 255 - into)
  | _ -> (0, 255, 0, 0)

let dim (white, red, green, blue) level =
  let part n = n * held level / 255 in
  (part white, part red, part green, part blue)

let number n = if n < 0 then "~" ^ string_of_int (-n) else string_of_int n

(* A program of [cases], each the arguments of [call] and the color that it
   gives.  The arguments come from a list, so that the call is made when the
   program runs. *)
let stating name ~arguments ~call cases : String_programs.program =
  {
    name;
    outcome = Value;
    text =
      Printf.sprintf
        "fun holds (%s, color : u32) = %s = color\n\
         fun main () = if List.all holds [%s] then 1 else General.unreachable ()\n"
        arguments call
        (String.concat ",\n  "
           (List.map
              (fun (given, gives) -> Printf.sprintf "(%s, %s)" given (color gives))
              cases));
  }

let numbers list = String.concat ", " (List.map number list)

(* What a program states of [Color.rgb] and [Color.rgbw]: the numbers given, and
   the parts of the color. *)
let of_three =
  List.map
    (fun (red, green, blue) ->
      (numbers [ red; green; blue ], (0, held red, held green, held blue)))
    [ (0, 0, 0); (255, 128, 0); (1, 2, 3); (255, 255, 255); (-1, 256, 128); (256, -1, 255);
      (300, 300, -300); (-2147483647, 65536, 257) ]

let of_four =
  List.map
    (fun (red, green, blue, white) ->
      ( numbers [ red; green; blue; white ],
        (held white, held red, held green, held blue) ))
    [ (1, 2, 3, 4); (255, 255, 255, 255); (0, 0, 0, 256); (0, 0, 0, -1);
      (256, -1, 7, 128) ]

let places =
  List.init 256 Fun.id
  @ [ 256; 257; 341; 511; 512; -1; -85; -86; -256; -257 ]

let dimmed =
  List.concat_map
    (fun given ->
      List.map
        (fun level ->
          ( Printf.sprintf "%s, %s" (color given) (number level),
            dim given level ))
        [ 0; 1; 77; 127; 128; 254; 255; 256; -1 ])
    [ (0, 255, 128, 0); (255, 255, 255, 255); (1, 2, 3, 4); (255, 0, 255, 0);
      (0, 255, 0, 255); (128, 127, 254, 253); (0, 0, 0, 0) ]

(* Every value of a part, in all four places, at levels from both ends. *)
let every_part : String_programs.program =
  {
    name = "Color.dim of every part";
    outcome = Value;
    text =
      "fun all (n, level) =\n\
      \  n = 256 orelse\n\
      \  let val d = n * level div 255 in\n\
      \    Color.dim (Color.rgbw (n, n, n, n), level) = Color.rgbw (d, d, d, d)\n\
      \    andalso all (n + 1, level)\n\
      \  end\n\
       fun main () =\n\
      \  if List.all (fn level => all (0, level)) [1, 2, 85, 128, 253, 254, 255] then 1\n\
      \  else General.unreachable ()\n";
  }

let dimming =
  [
    stating "Color.dim" ~arguments:"given, level" ~call:"Color.dim (given, level)"
      dimmed;
    every_part;
  ]

let written_programs =
  [
    stating "Color.rgb, each number held" ~arguments:"red, green, blue"
      ~call:"Color.rgb (red, green, blue)" of_three;
    stating "Color.rgbw, each number held" ~arguments:"red, green, blue, white"
      ~call:"Color.rgbw (red, green, blue, white)" of_four;
    stating "Color.wheel at every place" ~arguments:"place"
      ~call:"Color.wheel place"
      (List.map (fun place -> (number place, wheel place)) places);
  ]
  @ dimming
