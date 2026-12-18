(* Datatypes boxed by width or by mixed kinds (steps 3 and 6), with the
   leaves the compiler has: a reference is stood for by [obj], a boxed
   datatype without a nullary constructor, so one non-nullable reference
   word, as a ref is.  The spec/layout cases empty_pair, lexeme,
   value_error, data_retry, float_payload (its boxed datatypes),
   span_point, nested_tag (Both), option_boxed, option_flat and
   bitmap_words (two bitmap words); and an image singleton, Cleared, the
   later of two nullary constructors of a boxed datatype. *)

datatype obj = Obj of u32 * u32 * u32 * u32
datatype emptyPair = Empty | Pair of obj * u32
datatype lexeme = Eof | Comma | Word of obj * u32 * u32
datatype valueError = Value of obj | Error of u32
datatype data = Data of obj * u32 * u32 | Retry of obj * u32 * u32
datatype fix = Fix of real * real | Lost of f32
datatype mark = Mark of u32 * real * obj * u32 * u32 | Unmarked
datatype span = Span of u64 * u64 | Point of u32
datatype both = Both of u32 option * u32 option
datatype either = Left of u32 | Right of u32 * u32
type w8 = u32 * u32 * u32 * u32 * u32 * u32 * u32 * u32
datatype cleared = Marked of u32 * real * obj * u32 * u32 | Blank | Cleared
datatype big = Big of obj * (w8 * w8 * w8 * w8) * obj * u32 * obj

fun any () = any ()
fun u1 (x : emptyPair) = 1
fun u2 (x : lexeme) = 1
fun u3 (x : valueError) = 1
fun u4 (x : data) = 1
fun u5 (x : fix) = 1
fun u6 (x : mark) = 1
fun u7 (x : span) = 1
fun u8 (x : both) = 1
fun u9 (x : valueError option option) = 1
fun u10 (x : either option) = 1
fun u11 (x : data option) = 1
fun u12 (x : big) = 1
fun u13 (x : cleared) = 1

fun main () =
  u1 (any ()) + u2 (any ()) + u3 (any ()) + u4 (any ()) + u5 (any ())
  + u6 (any ()) + u7 (any ()) + u8 (any ()) + u9 (any ()) + u10 (any ())
  + u11 (any ()) + u12 (any ()) + u13 (any ())
