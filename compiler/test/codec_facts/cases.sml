(* The message types of spec/codec's cases: each function takes a message of
   the type of the descriptor of its name. *)

datatype inner = I of u8 | J of u8 * u8
datatype q = Q0 | Q1 of u16 * u32 * u32 * u32
datatype boxes_message = P of inner * q * u8
fun boxes (_ : boxes_message) = ()

datatype mode_value = Idle | Run of u8 * u16 * u32
datatype state = On | Off
datatype m = M of mode_value * state * u32 vector option
fun mode (_ : m * state) = ()

datatype outer = A of inner | B of u8 * u16
datatype nested_message = N of outer * u8
fun nested (_ : nested_message) = ()

fun nine
    (_ : { a : u32, b : u32, c : u32, d : u32, e : u32, f : u32, g : u32,
           h : u32, i : u32 }) = ()

datatype reply_message = Data of u32 vector | Missing
fun reply (_ : reply_message) = ()

datatype lexeme = Eof | Comma | Word of bytes * u32
datatype packet = Empty | Pair of bytes * u32
fun lexes (_ : lexeme * packet option) = ()

fun one (_ : u32) = ()
fun none (_ : unit) = ()

fun pair (_ : u32 * i16) = ()
fun floats (_ : f32 * real) = ()
datatype pick_message = PA of u8 | PB of u16 * u8 | PC
fun pick (_ : pick_message) = ()
fun blob (_ : bytes) = ()
fun shorts (_ : u16 vector) = ()
fun units (_ : unit vector) = ()
fun opts (_ : u8 option vector) = ()

datatype mixed_message =
    Parts of u8 option vector * bytes
  | Fixed of u8 * u8 * u8 * u8 * u8 * u8 * u8
fun mixed (_ : mixed_message) = ()

datatype w = W of u8
fun wraps (_ : w vector) = ()

datatype node = Near of u32 * u32 * u32 * u32 | Far of bytes * u32
fun twice (_ : { from : node, to : node }) = ()
fun node (_ : node) = ()

fun note (_ : string) = ()
datatype label_message = Named of string | Unnamed
fun label (_ : label_message) = ()

fun main () =
  let
    val first = (boxes, mode, nested, nine, reply, lexes, one, none)
    val second = (pair, floats, pick, blob, shorts, units, opts, mixed, wraps)
    val third = (twice, node, note, label)
  in
    ()
  end
