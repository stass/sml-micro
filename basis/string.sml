(* String: operations of SML's STRING signature over `string`, which is
   UTF-8, and the conversions to and from `bytes`.  A position and a size
   count bytes, as SML's count its characters; the functions that build
   nothing give a view of the text they are given.  Where SML raises
   `Subscript`, `sub` and `substring` fault with `Bounds`, and `substring`
   does so too for an end inside a character's bytes, whose result would
   not be UTF-8.

   `append` is `^`: one new text, each byte of the two copied once, and
   `concat` is that of every text of a list.

   Left out: every other function of STRING that builds a text (`concatWith`,
   `str`, `implode`, `map`, `translate`, `tokens`, `fields`), and `explode`,
   `extract`, the tests of a part (`isPrefix`, `isSubstring`, `isSuffix`),
   `collate`, `maxSize` and the escape-text functions. *)

structure String = struct
  type string = string
  type char = char

  val toBytes = Primitive.stringToBytes
  fun append (s, t) = Primitive.stringAppend (s, t)
  fun concat texts =
    Primitive.stringOfBytes
      (Primitive.bytesConcatHeap (Primitive.stringsToBytes texts))

  fun size s = Primitive.bytesLength (toBytes s)
  fun sub (s, i) = Char.fromU8 (Primitive.bytesReadU8 (toBytes s, i))

  local
    (* `a` and `b` are equal before `i`, and both have the bytes before
       `shorter`.  Four bytes read as one number, the first the most
       significant, compare as the bytes do. *)
    fun bytewise (a, b, i, shorter) =
      if i = shorter then
        Int.compare (Primitive.bytesLength a, Primitive.bytesLength b)
      else
        let
          val x = Primitive.bytesReadU8 (a, i)
          val y = Primitive.bytesReadU8 (b, i)
        in
          if x = y then bytewise (a, b, i + 1, shorter)
          else if x < y then LESS
          else GREATER
        end

    fun wordwise (a, b, i, shorter) =
      if shorter - i < 4 then bytewise (a, b, i, shorter)
      else
        let
          val x = Primitive.bytesReadU32 (a, i)
          val y = Primitive.bytesReadU32 (b, i)
        in
          if x = y then wordwise (a, b, i + 4, shorter)
          else if x < y then LESS
          else GREATER
        end
  in
    fun compare (s, t) =
      wordwise (toBytes s, toBytes t, 0, Int.min (size s, size t))
  end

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
end

local
  (* The bodies of the operators at `string`.  Texts of two sizes are told
     apart unread. *)
  fun stringEqual (s, t) =
    String.size s = String.size t andalso String.compare (s, t) = EQUAL
  fun stringUnequal (s, t) = not (stringEqual (s, t))
  fun stringLess (s, t) = String.compare (s, t) = LESS
  fun stringAtMost (s, t) = String.compare (s, t) <> GREATER
  fun stringGreater (s, t) = String.compare (s, t) = GREATER
  fun stringAtLeast (s, t) = String.compare (s, t) <> LESS
in
end

val size = String.size
val substring = String.substring
