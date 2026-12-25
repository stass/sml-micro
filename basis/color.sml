(* Color: the colors of a color LED, arithmetic alone.  A color is one `u32`:
   red, green and blue from 0 to 255 in its three low bytes, from the high one
   down, and white in the top byte, for an LED that has a white part. *)

local
  (* A part of a color, held to 0 to 255. *)
  fun part n = U32.fromInt (if n < 0 then 0 else if n > 255 then 255 else n)

  (* Two parts at once, in the low byte of each half of `pair`, each times
     `level` of 255 and rounded down.  A product p is at most 255 * 255, where
     p div 255 is (p + 1 + p div 256) div 256, so no half carries into the
     other. *)
  fun scaled (pair, level) =
    let
      val products = pair * level
      val high = U32.andb (U32.shiftRight (products, 0w8), 0wxFF00FF)
    in
      U32.andb (U32.shiftRight (products + 0wx10001 + high, 0w8), 0wxFF00FF)
    end
in
  structure Color = struct
    (* Each number is held to 0 to 255. *)
    fun rgbw (red, green, blue, white) =
      U32.orb (U32.orb (U32.shiftLeft (part white, 0w24), U32.shiftLeft (part red, 0w16)),
        U32.orb (U32.shiftLeft (part green, 0w8), part blue))
    fun rgb (red, green, blue) = rgbw (red, green, blue, 0)

    (* The color at a place of a wheel of 256, from red through green and blue
       back to red.  Place 256 is place 0 again, and ~1 is 255. *)
    fun wheel place =
      let val n = place mod 256 in
        if n < 85 then rgb (255 - 3 * n, 3 * n, 0)
        else if n < 170 then rgb (0, 510 - 3 * n, 3 * n - 255)
        else rgb (3 * n - 510, 0, 765 - 3 * n)
      end

    (* Each part times `level` of 255, rounded down: 255 changes nothing, and 0
       is off.  The level is held to 0 to 255. *)
    fun dim (color, level) =
      let val level = part level in
        U32.orb
          (U32.shiftLeft (scaled (U32.andb (U32.shiftRight (color, 0w8), 0wxFF00FF), level), 0w8),
           scaled (U32.andb (color, 0wxFF00FF), level))
      end
  end
end
