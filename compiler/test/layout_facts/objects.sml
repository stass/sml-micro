(* Refs, arrays and vectors (Object layout, Vectors), named without being
   operated on: the spec/layout cases arrays_vectors and refs_closures
   (its refs), with the leaves the compiler has.  Each array and vector
   element kind: packed at 8 bits (u8, i8, char) and 16 bits (u16, i16),
   a run of one scalar (bool), two (real), a flat product (u32 * real), a
   reference (u32 ref), no slot (unit) and a product of a u8 and a
   datatype that occupies no slot (two leaves, so a run, not packed).  A vector's array is a shape of
   the program though it names only the vector (i16 vector, the vector of
   u8 arrays); a ref holds one value of its contents (unit, real, a
   product, a boxed datatype); an object type in a constructor's payload
   and one inside another's element are shapes too. *)

datatype obj = Obj of u32 * u32 * u32 * u32
datatype holder = Holder of u16 array * u32 | Empty
datatype token = Token

fun any () = any ()
fun u1 (x : u8 array, y : u8 vector, z : i8 array, c : char array) = 1
fun u2 (x : u16 array, y : i16 vector) = 1
fun u3 (x : bool array, y : real array) = 1
fun u4 (x : (u32 * real) array, y : (u32 * real) vector) = 1
fun u5 (x : u32 ref array, y : u32 ref vector) = 1
fun u6 (x : unit array, y : unit vector) = 1
fun u7 (x : unit ref, y : real ref, z : (u32 * real * bool) ref, w : obj ref) = 1
fun u8 (x : holder, y : u8 array vector) = 1
fun u9 (x : (u8 * token) array) = 1

fun main () =
  u1 (any ()) + u2 (any ()) + u3 (any ()) + u4 (any ()) + u5 (any ())
  + u6 (any ()) + u7 (any ()) + u8 (any ()) + u9 (any ())
