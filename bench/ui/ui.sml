(* ui: a small user interface, a thermostat's panel, from input events to
   pixels.

   main () runs the benchmark [iterations] times and returns 40137, the check
   value, or the first result that differs from it.  One iteration makes the
   panel, plays a recorded stream of touches and clock ticks to it, drawing
   what changed after each, and takes a checksum of the framebuffer. *)

val iterations = 1

(* A rectangle of pixels, from left and top up to but not including right
   and bottom. *)
datatype rect = Rect of {left : int, top : int, right : int, bottom : int}

val nowhere = Rect {left = 0, top = 0, right = 0, bottom = 0}

fun isEmpty (Rect {left, top, right, bottom}) =
  left >= right orelse top >= bottom

fun intersection (Rect a, Rect b) =
  Rect {left = Int.max (#left a, #left b), top = Int.max (#top a, #top b),
        right = Int.min (#right a, #right b),
        bottom = Int.min (#bottom a, #bottom b)}

(* The smallest rectangle around both. *)
fun around (Rect a, Rect b) =
  Rect {left = Int.min (#left a, #left b), top = Int.min (#top a, #top b),
        right = Int.max (#right a, #right b),
        bottom = Int.max (#bottom a, #bottom b)}

fun overlaps (a, b) = not (isEmpty (intersection (a, b)))

fun contains (Rect {left, top, right, bottom}, x, y) =
  left <= x andalso x < right andalso top <= y andalso y < bottom

fun sameRect (Rect a, Rect b) =
  #left a = #left b andalso #top a = #top b andalso #right a = #right b
  andalso #bottom a = #bottom b

fun inset (Rect {left, top, right, bottom}, by) =
  Rect {left = left + by, top = top + by, right = right - by,
        bottom = bottom - by}

val screenWidth = 96
val screenHeight = 64
val screen = Rect {left = 0, top = 0, right = screenWidth,
                   bottom = screenHeight}

(* The framebuffer: rows of pixels, each a color of 5 bits of red, 6 of green
   and 5 of blue in two bytes, the high one first, as a display takes them. *)
fun newFramebuffer () : u8 array =
  Array.array (2 * screenWidth * screenHeight, 0w0)

val black = 0x0000
val dark = 0x2124
val gray = 0x7bef
val white = 0xffff
val orange = 0xfc00
val blue = 0x041f

fun setPixel (pixels, x, y, color) =
  let val i = 2 * (y * screenWidth + x) in
    Array.update (pixels, i, U8.fromInt (color div 256));
    Array.update (pixels, i + 1, U8.fromInt (color mod 256))
  end

(* Applies f to the integers from first up to but not including last. *)
fun for (first, last, f) =
  if first < last then (f first; for (first + 1, last, f)) else ()

(* Drawing changes only pixels inside clip. *)
fun fill (pixels, clip, rect, color) =
  let val Rect {left, top, right, bottom} = intersection (clip, rect) in
    for (top, bottom, fn y =>
      for (left, right, fn x => setPixel (pixels, x, y, color)))
  end

(* The glyphs that the panel shows, 5 pixels wide and 7 high: a byte for each
   column, whose bit 0 is the top row. *)
val glyphWidth = 5
val glyphHeight = 7
val glyphs : (char * u8 * u8 * u8 * u8 * u8) list =
  [(#" ", 0wx00, 0wx00, 0wx00, 0wx00, 0wx00),
   (#"+", 0wx08, 0wx08, 0wx3e, 0wx08, 0wx08),
   (#"-", 0wx08, 0wx08, 0wx08, 0wx08, 0wx08),
   (#"0", 0wx3e, 0wx41, 0wx41, 0wx41, 0wx3e),
   (#"1", 0wx00, 0wx42, 0wx7f, 0wx40, 0wx00),
   (#"2", 0wx62, 0wx51, 0wx49, 0wx49, 0wx46),
   (#"3", 0wx41, 0wx49, 0wx49, 0wx49, 0wx36),
   (#"4", 0wx0f, 0wx08, 0wx08, 0wx7f, 0wx08),
   (#"5", 0wx27, 0wx45, 0wx45, 0wx45, 0wx39),
   (#"6", 0wx3e, 0wx49, 0wx49, 0wx49, 0wx30),
   (#"7", 0wx01, 0wx01, 0wx71, 0wx0d, 0wx03),
   (#"8", 0wx36, 0wx49, 0wx49, 0wx49, 0wx36),
   (#"9", 0wx06, 0wx49, 0wx49, 0wx49, 0wx3e),
   (#"A", 0wx7c, 0wx12, 0wx11, 0wx12, 0wx7c),
   (#"C", 0wx3e, 0wx41, 0wx41, 0wx41, 0wx41),
   (#"D", 0wx7f, 0wx41, 0wx41, 0wx41, 0wx3e),
   (#"E", 0wx7f, 0wx49, 0wx49, 0wx49, 0wx41),
   (#"F", 0wx7f, 0wx09, 0wx09, 0wx09, 0wx01),
   (#"H", 0wx7f, 0wx08, 0wx08, 0wx08, 0wx7f),
   (#"I", 0wx00, 0wx41, 0wx7f, 0wx41, 0wx00),
   (#"L", 0wx7f, 0wx40, 0wx40, 0wx40, 0wx40),
   (#"M", 0wx7f, 0wx02, 0wx0c, 0wx02, 0wx7f),
   (#"N", 0wx7f, 0wx06, 0wx08, 0wx30, 0wx7f),
   (#"O", 0wx3e, 0wx41, 0wx41, 0wx41, 0wx3e),
   (#"R", 0wx7f, 0wx09, 0wx19, 0wx29, 0wx46),
   (#"T", 0wx01, 0wx01, 0wx7f, 0wx01, 0wx01)]

(* The columns of each character, all empty for one without a glyph. *)
val font : u8 vector vector =
  Vector.tabulate (128, fn code =>
    case List.find (fn (c, _, _, _, _, _) => Char.ord c = code) glyphs of
      SOME (_, a, b, c, d, e) => vector [a, b, c, d, e]
    | NONE => vector [0w0, 0w0, 0w0, 0w0, 0w0])

fun drawGlyph (pixels, clip, x, y, char, color) =
  let val columns = Vector.sub (font, Char.ord char) in
    for (0, glyphWidth, fn i =>
      let val column = Vector.sub (columns, i) in
        for (0, glyphHeight, fn j =>
          if U8.andb (column, U8.shiftLeft (0w1, U32.fromInt j)) <> 0w0
             andalso contains (clip, x + i, y + j)
          then setPixel (pixels, x + i, y + j, color)
          else ())
      end)
  end

(* A text is a list of characters; each takes its glyph and a column of
   space. *)
fun textWidth text = List.length text * (glyphWidth + 1)

fun drawText (pixels, clip, x, y, text, color) =
  case text of
    [] => ()
  | char :: rest =>
      (drawGlyph (pixels, clip, x, y, char, color);
       drawText (pixels, clip, x + glyphWidth + 1, y, rest, color))

(* Draws a text in the middle of a rectangle. *)
fun drawCentered (pixels, clip, Rect {left, top, right, bottom}, text, color) =
  drawText (pixels, clip, left + (right - left - textWidth text + 1) div 2,
            top + (bottom - top - glyphHeight) div 2, text, color)

fun sameText ([], []) = true
  | sameText (c :: cs, d :: ds) =
      Char.ord c = Char.ord d andalso sameText (cs, ds)
  | sameText _ = false

(* A natural number in decimal. *)
fun digits n =
  let
    fun onto (n, rest) =
      let val rest = Char.chr (Char.ord #"0" + n mod 10) :: rest
      in if n < 10 then rest else onto (n div 10, rest) end
  in onto (n, []) end

(* A widget has the bounds that the layout gives it, and what it was last
   drawn with: a widget is drawn again when that is no longer what its
   function answers.  A level goes from 0 to 100. *)
datatype widget = Widget of {bounds : rect ref, kind : kind}
and kind =
    Column of widget list
  | Row of widget list
  | Label of {text : unit -> char list, shown : char list ref}
  | Button of {text : unit -> char list, shown : char list ref,
               pressed : bool ref, action : unit -> unit}
  | Gauge of {level : unit -> int, shown : int ref}
  | Slider of {level : unit -> int, shown : int ref, set : int -> unit}

fun newWidget kind = Widget {bounds = ref nowhere, kind = kind}
fun column children = newWidget (Column children)
fun row children = newWidget (Row children)
fun label text = newWidget (Label {text = text, shown = ref []})
fun button (text, action) =
  newWidget (Button {text = text, shown = ref [], pressed = ref false,
                     action = action})
fun gauge level = newWidget (Gauge {level = level, shown = ref 0})
fun slider (level, set) =
  newWidget (Slider {level = level, shown = ref 0, set = set})

(* The damage: rectangles to draw again, none of which overlap.  One that
   overlaps others takes their place and is grown around them. *)
fun damage (damaged, rect) =
  let
    fun merge (rect, apart, []) = rect :: apart
      | merge (rect, apart, other :: rest) =
          if overlaps (rect, other) then
            merge (around (rect, other), [], List.revAppend (apart, rest))
          else merge (rect, other :: apart, rest)
  in
    if isEmpty rect then () else damaged := merge (rect, [], !damaged)
  end

(* Asks every widget what it has to show, and damages those where that
   changed.  The answer is whether a text has another length, so that the
   layout may change. *)
fun refresh (damaged, Widget {bounds, kind}) =
  let
    fun refreshText (text, shown) =
      let
        val new = text ()
        val old = !shown
      in
        if sameText (old, new) then false
        else
          (shown := new;
           damage (damaged, !bounds);
           List.length old <> List.length new)
      end
    fun refreshLevel (level, shown) =
      let val new = level () in
        if new = !shown then ()
        else (shown := new; damage (damaged, !bounds));
        false
      end
    fun refreshAll children =
      List.foldl (fn (child, resized) => refresh (damaged, child)
                                         orelse resized) false children
  in
    case kind of
      Column children => refreshAll children
    | Row children => refreshAll children
    | Label {text, shown} => refreshText (text, shown)
    | Button {text, shown, ...} => refreshText (text, shown)
    | Gauge {level, shown} => refreshLevel (level, shown)
    | Slider {level, shown, ...} => refreshLevel (level, shown)
  end

val gap = 2
val levelWidth = 24

(* The width and the height that a widget needs. *)
fun needs (Widget {kind, ...}) =
  case kind of
    Column children =>
      List.foldl (fn (child, (width, height)) =>
        let val (w, h) = needs child
        in (Int.max (width, w), height + h) end) (0, 0) children
  | Row children =>
      List.foldl (fn (child, (width, height)) =>
        let val (w, h) = needs child
        in (width + w, Int.max (height, h)) end) (0, 0) children
  | Label {shown, ...} => (textWidth (!shown) + gap, glyphHeight + gap)
  | Button {shown, ...} =>
      (textWidth (!shown) + 4 * gap, glyphHeight + 2 * gap)
  | Gauge _ => (levelWidth, glyphHeight + gap)
  | Slider _ => (levelWidth, glyphHeight + gap)

fun stretches (Widget {kind, ...}) =
  case kind of Gauge _ => true | Slider _ => true | _ => false

(* Gives a widget its bounds.  The rows of a column share the height that is
   left over, and the gauges and sliders of a row the width. *)
fun place (damaged, widget as Widget {bounds, kind}, rect) =
  let
    val Rect {left, top, right, bottom} = rect
    val (width, height) = needs widget
    fun share (spare, count) = if count = 0 then 0 else spare div count
  in
    if sameRect (!bounds, rect) then ()
    else
      (damage (damaged, !bounds);
       damage (damaged, rect);
       bounds := rect);
    case kind of
      Column children =>
        let val extra = share (bottom - top - height, List.length children) in
          ignore (List.foldl (fn (child, y) =>
            let val next = y + #2 (needs child) + extra in
              place (damaged, child, Rect {left = left, top = y,
                                           right = right, bottom = next});
              next
            end) top children)
        end
    | Row children =>
        let
          val stretched = List.length (List.filter stretches children)
          val extra = share (right - left - width, stretched)
        in
          ignore (List.foldl (fn (child, x) =>
            let
              val next = x + #1 (needs child)
                         + (if stretches child then extra else 0)
            in
              place (damaged, child, Rect {left = x, top = top, right = next,
                                           bottom = bottom});
              next
            end) left children)
        end
    | _ => ()
  end

(* The pixel column of a level between the ends of a rectangle. *)
fun levelToX (Rect {left, right, ...}, level) =
  left + level * (right - left - 1) div 100

fun xToLevel (Rect {left, right, ...}, x) =
  Int.max (0, Int.min (100, (x - left) * 100 div (right - left - 1)))

(* Draws the part of a widget that is inside clip. *)
fun draw (pixels, clip, Widget {bounds, kind}) =
  let val rect = !bounds in
    if not (overlaps (clip, rect)) then ()
    else drawKind (pixels, clip, rect, kind)
  end

and drawKind (pixels, clip, rect, kind) =
  case kind of
    Column children => List.app (fn c => draw (pixels, clip, c)) children
  | Row children => List.app (fn c => draw (pixels, clip, c)) children
  | Label {shown, ...} =>
      drawCentered (pixels, clip, rect, !shown, white)
  | Button {shown, pressed, ...} =>
      let val face = inset (rect, 1) in
        fill (pixels, clip, face, white);
        fill (pixels, clip, inset (face, 1),
              if !pressed then orange else gray);
        drawCentered (pixels, clip, face, !shown,
                      if !pressed then black else white)
      end
  | Gauge {shown, ...} =>
      let
        val track as Rect {left, top, bottom, ...} = inset (rect, 2)
        val x = levelToX (track, !shown)
      in
        fill (pixels, clip, track, dark);
        fill (pixels, clip, Rect {left = left, top = top, right = x + 1,
                                  bottom = bottom}, orange)
      end
  | Slider {shown, ...} =>
      let
        val track as Rect {left, top, right, bottom} = inset (rect, 2)
        val middle = (top + bottom) div 2
        val x = levelToX (track, !shown)
      in
        fill (pixels, clip, Rect {left = left, top = middle, right = right,
                                  bottom = middle + 1}, gray);
        fill (pixels, clip, Rect {left = x - 1, top = top, right = x + 2,
                                  bottom = bottom}, blue)
      end

(* The innermost button or slider at a point. *)
fun find (widget as Widget {bounds, kind}, x, y) =
  let
    fun first [] = NONE
      | first (child :: rest) =
          case find (child, x, y) of
            NONE => first rest
          | found => found
  in
    if not (contains (!bounds, x, y)) then NONE
    else
      case kind of
        Column children => first children
      | Row children => first children
      | Button _ => SOME widget
      | Slider _ => SOME widget
      | _ => NONE
  end

(* What the thermostat keeps: temperatures in degrees Celsius, and the speed
   of its fan from 0 to 100. *)
type thermostat = {on : bool ref, target : int ref, room : int ref,
                   fan : int ref}

val outside = 12

(* The panel for a thermostat. *)
fun panel ({on, target, room, fan} : thermostat) =
  let
    fun change by () = target := Int.max (5, Int.min (35, !target + by))
    fun status () =
      if not (!on) then [#"O", #"F", #"F"]
      else if !room < !target then [#"H", #"E", #"A", #"T"]
      else if !room > !target then [#"C", #"O", #"O", #"L"]
      else [#"I", #"D", #"L", #"E"]
    fun degrees temperature () = digits (!temperature) @ [#"C"]
  in
    column
      [row [label (fn () => [#"R", #"O", #"O", #"M"]), label (degrees room),
            label status],
       row [button (fn () => [#"-"], change ~1), label (degrees target),
            button (fn () => [#"+"], change 1),
            gauge (fn () => !room * 2)],
       row [label (fn () => [#"F", #"A", #"N"]),
            slider (fn () => !fan, fn level => fan := level),
            label (fn () => digits (!fan))],
       row [button (fn () => if !on then [#"O", #"F", #"F"] else [#"O", #"N"],
                    fn () => on := not (!on)),
            gauge (fn () => if !on then !fan else 0)]]
  end

(* A second passes: the room gets warmer or colder, faster with the fan. *)
fun tick ({on, target, room, fan} : thermostat) =
  let
    val goal = if !on then !target else outside
    val step = if !on then 1 + !fan div 50 else 1
  in
    if !room < goal then room := Int.min (goal, !room + step)
    else room := Int.max (goal, !room - step)
  end

datatype event =
    Press of int * int
  | Move of int * int
  | Release of int * int
  | Tick

(* The recorded events: the target is raised and lowered, the fan's slider is
   dragged past its ends, a button is let go of outside it, and the
   thermostat is turned off and on. *)
val events =
  [Tick, Press (40, 22), Release (41, 23), Press (41, 23), Release (42, 24),
   Press (42, 22), Release (43, 23), Press (40, 23), Release (41, 24), Tick,
   Press (38, 40), Move (44, 40), Move (51, 39), Move (59, 38), Move (68, 40),
   Move (77, 39), Move (88, 38), Move (95, 40), Tick, Release (95, 38), Tick,
   Tick, Press (6, 23), Release (7, 24), Press (7, 24), Release (8, 25),
   Press (8, 23), Release (9, 24), Press (9, 24), Release (10, 25),
   Press (6, 23), Release (7, 24), Press (7, 24), Release (8, 25), Tick, Tick,
   Press (8, 24), Release (18, 30), Press (70, 39), Move (61, 39),
   Move (49, 40), Move (37, 39), Move (26, 40), Move (14, 39), Move (5, 40),
   Release (5, 41), Tick, Press (60, 54), Release (61, 55), Press (12, 56),
   Release (13, 57), Tick, Tick, Tick, Tick, Tick, Press (45, 24),
   Release (46, 25), Press (12, 55), Release (13, 56), Tick, Tick, Tick,
   Press (33, 41), Move (40, 41), Move (48, 40), Release (50, 40), Tick, Tick]

(* The panel, the widget that took the last press, and the damage. *)
type ui = {thermostat : thermostat, root : widget,
           captured : widget option ref, damaged : rect list ref}

(* Tells the widget that took the press about the finger at a point. *)
fun drag (Widget {bounds, kind}, x) =
  case kind of
    Slider {set, ...} => set (xToLevel (inset (!bounds, 2), x))
  | _ => ()

fun setPressed (damaged, Widget {bounds, kind}, new) =
  case kind of
    Button {pressed, ...} =>
      (pressed := new;
       damage (damaged, !bounds))
  | _ => ()

fun respond ({thermostat, root, captured, damaged} : ui, event) =
  case event of
    Tick => tick thermostat
  | Press (x, y) =>
      (captured := find (root, x, y);
       Option.app (fn widget => (setPressed (damaged, widget, true);
                                 drag (widget, x))) (!captured))
  | Move (x, _) => Option.app (fn widget => drag (widget, x)) (!captured)
  | Release (x, y) =>
      (Option.app (fn widget as Widget {bounds, kind} =>
         (setPressed (damaged, widget, false);
          case kind of
            Button {action, ...} =>
              if contains (!bounds, x, y) then action () else ()
          | _ => ())) (!captured);
       captured := NONE)

(* Brings the framebuffer up to date with what the widgets have to show. *)
fun render ({root, damaged, ...} : ui, pixels) =
  (if refresh (damaged, root) then place (damaged, root, screen) else ();
   List.app (fn rect =>
     (fill (pixels, rect, rect, black);
      draw (pixels, rect, root))) (!damaged);
   damaged := [])

fun checksum pixels =
  Array.foldl (fn (byte, sum) => (sum * 31 + U8.toInt byte) mod 65521) 0 pixels

fun benchmark () =
  let
    val thermostat = {on = ref true, target = ref 21, room = ref 18,
                      fan = ref 30}
    val ui = {thermostat = thermostat, root = panel thermostat,
              captured = ref NONE, damaged = ref []}
    val pixels = newFramebuffer ()
  in
    render (ui, pixels);
    List.app (fn event => (respond (ui, event); render (ui, pixels))) events;
    checksum pixels
  end

val check = 40137

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
