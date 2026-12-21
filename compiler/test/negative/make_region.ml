(* expect-error: an expression was expected of type Core_name.authority *)
(* A pass given the program's supply of names that could make a region
   from it could open a region block of its own around code and place its
   allocations there. *)

let region (names : Core_name.supply) span = Core_name.region names (Block "r") span
