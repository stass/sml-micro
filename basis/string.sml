(* String: SML's STRING signature over `string`, which is UTF-8, and the
   conversions to and from `bytes`.  A character is a byte, as `char` is,
   and a position and a size count bytes.  Where SML raises `Subscript`
   the functions fault with `Bounds`.

   Every text is UTF-8, so `str` faults so too for a character above 127,
   `implode` and `map` for characters that are no UTF-8 together, and
   `substring`, `extract`, `tokens` and `fields` where a text they cut starts
   or ends inside a character's bytes, an empty one too.

   `append` is `^`: one new text, each byte of the two copied once.
   `concat`, `concatWith` and `implode` make one new text too, of all the
   texts or characters of a list; `substring`, `extract`, `str` and each
   text of `tokens` and `fields` are views, which copy nothing.

   Left out: the escape-text functions (`toString`, `fromString`, `scan` and
   their C forms). *)

structure String = struct
  type string = string
  type char = char

  val toBytes = Primitive.stringToBytes
  fun append (s, t) = Primitive.stringAppend (s, t)
  fun concat texts =
    Primitive.stringOfBytes
      (Primitive.bytesConcatHeap (Primitive.stringsToBytes texts))

  (* `concatWith s texts`: the texts in list order, `s` between each two. *)
  fun concatWith s texts =
    Primitive.stringOfBytes
      (Primitive.bytesConcatWith (toBytes s, Primitive.stringsToBytes texts))

  val maxSize = Primitive.bytesLimit ()
  fun size s = Primitive.bytesLength (toBytes s)
  fun sub (s, i) = Char.fromU8 (Primitive.bytesReadU8 (toBytes s, i))

  fun compare (s, t) = Bytes.compare (toBytes s, toBytes t)

  local
    (* Whether the byte at `i` continues a character, so that a text cut
       there would end or start inside it. *)
    fun continues (b, i) =
      i < Primitive.bytesLength b
      andalso U8.andb (Primitive.bytesReadU8 (b, i), 0wxC0) = 0wx80
  in
    fun substring (s, i, n) =
      let
        val b = toBytes s
        val cut = Primitive.bytesSlice (b, i, n)
      in
        if continues (b, i) orelse continues (b, i + n) then
          Primitive.boundsFault ()
        else Primitive.stringOfBytes cut
      end
  end

  local
    fun ascii word = U32.andb (word, 0wx80808080) = 0w0

    (* Whether the bytes of `b` from `i` to its size `n` are UTF-8.  Four
       bytes of ASCII are passed at once, tried only where `i` is a
       multiple of four, so no byte is read more than twice.  The first
       byte of a character gives the count of the bytes that continue it
       and the range of the first of them, which leaves out the overlong
       forms, the surrogates and what is above U+10FFFF; every later one
       is from 0x80 to 0xBF. *)
    fun characters (b, i, n) =
      if i mod 4 = 0 andalso n - i >= 4
         andalso ascii (Primitive.bytesReadU32 (b, i)) then
        characters (b, i + 4, n)
      else if i = n then true
      else
        let val first = Primitive.bytesReadU8 (b, i) in
          if first < 0wx80 then characters (b, i + 1, n)
          else if first < 0wxC2 then false
          else if first < 0wxE0 then continued (b, i + 1, n, 1, 0wx80, 0wxBF)
          else if first < 0wxF0 then
            continued (b, i + 1, n, 2,
              if first = 0wxE0 then 0wxA0 else 0wx80,
              if first = 0wxED then 0wx9F else 0wxBF)
          else if first < 0wxF5 then
            continued (b, i + 1, n, 3,
              if first = 0wxF0 then 0wx90 else 0wx80,
              if first = 0wxF4 then 0wx8F else 0wxBF)
          else false
        end

    and continued (b, i, n, count, low, high) =
      if count = 0 then characters (b, i, n)
      else if i = n then false
      else
        let val byte = Primitive.bytesReadU8 (b, i) in
          if low <= byte andalso byte <= high then
            continued (b, i + 1, n, count - 1, 0wx80, 0wxBF)
          else false
        end
  in
    fun fromBytes b =
      if characters (b, 0, Primitive.bytesLength b) then
        SOME (Primitive.stringOfBytes b)
      else NONE
  end

  local
    (* Every character of one byte, each at its ordinal. *)
    val ascii =
      "\000\001\002\003\004\005\006\007\008\009\010\011\012\013\014\015\
      \\016\017\018\019\020\021\022\023\024\025\026\027\028\029\030\031\
      \ !\"#$%&'()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_\
      \`abcdefghijklmnopqrstuvwxyz{|}~\127"
  in
    (* `str c`: a view of the one character, which allocates nothing. *)
    fun str c = substring (ascii, Char.ord c, 1)
  end

  fun implode chars =
    case fromBytes (Primitive.bytesFromChars chars) of
      SOME s => s
    | NONE => Primitive.boundsFault ()

  (* A cell for each character, made from the last to the first. *)
  fun explode s =
    let
      fun down (0, l) = l
        | down (i, l) = down (i - 1, sub (s, i - 1) :: l)
    in
      down (size s, [])
    end

  local
    (* The results of `f` on the characters of `s`, applied from the first
       to the last.  Its callers apply the function they take and do not pass
       it on, so a function a program gives them can become code. *)
    fun results f s =
      let
        val n = size s
        fun from (i, l) = if i = n then List.rev l else from (i + 1, f (sub (s, i)) :: l)
      in
        from (0, [])
      end
  in
    fun map f s = implode (results (fn c => f c) s)
    fun translate f s = concat (results (fn c => f c) s)
  end

  (* `extract (s, i, SOME n)` is `substring (s, i, n)`, and `NONE` takes
     the text from `i` to its end. *)
  fun extract (s, i, NONE) =
        substring (s, i, if i < 0 then 0 else size s - i)
    | extract (s, i, SOME n) = substring (s, i, n)

  (* `fields isSeparator s`: the texts between the separators, in order, one
     more than they; `tokens` leaves the empty ones out. *)
  local
    fun split keepEmpty isSeparator s =
      let
        val n = size s
        fun cut (start, i, l) =
          if keepEmpty orelse start < i then substring (s, start, i - start) :: l
          else l
        fun from (start, i, l) =
          if i = n then List.rev (cut (start, i, l))
          else if isSeparator (sub (s, i)) then from (i + 1, i + 1, cut (start, i, l))
          else from (start, i + 1, l)
      in
        from (0, 0, [])
      end
  in
    fun tokens isSeparator s = split false (fn c => isSeparator c) s
    fun fields isSeparator s = split true (fn c => isSeparator c) s
  end

  local
    (* Whether the bytes of `t` from `i`, as many as `s` has, are those of
       `s`; they are inside `t`. *)
    fun standsAt (s, t, i) =
      Bytes.equal (toBytes s, Primitive.bytesSlice (toBytes t, i, size s))
  in
    fun isPrefix s t = size s <= size t andalso standsAt (s, t, 0)
    fun isSuffix s t = size s <= size t andalso standsAt (s, t, size t - size s)

    (* Each place is tried in turn, so the work can reach the product of the
       sizes. *)
    fun isSubstring s t =
      let
        val last = size t - size s
        fun from i = i <= last andalso (standsAt (s, t, i) orelse from (i + 1))
      in
        from 0
      end
  end

  fun collate f (s, t) =
    Bytes.collate (fn (x, y) => f (Char.fromU8 x, Char.fromU8 y)) (toBytes s, toBytes t)
end

local
  (* The bodies of the operators at `string`.  Texts of two sizes are told
     apart unread, and a text is known to equal itself by its place.  The
     place is asked after the size, so only texts of one size pay for it. *)
  fun stringEqual (s, t) =
    String.size s = String.size t
    andalso (Primitive.stringSamePlace (s, t) orelse String.compare (s, t) = EQUAL)
  fun stringUnequal (s, t) = not (stringEqual (s, t))
  fun stringLess (s, t) = String.compare (s, t) = LESS
  fun stringAtMost (s, t) = String.compare (s, t) <> GREATER
  fun stringGreater (s, t) = String.compare (s, t) = GREATER
  fun stringAtLeast (s, t) = String.compare (s, t) <> LESS
in
end

val size = String.size
val substring = String.substring
val str = String.str
val concat = String.concat
val implode = String.implode
val explode = String.explode
