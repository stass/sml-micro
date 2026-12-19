(* Core_tree: walks of a decision tree's guard blocks. *)

let case_tree (case : Core_ir.case) =
  match case with Value_case { tree; _ } | Constructor_case { tree; _ } -> tree

let rec guards (tree : Core_ir.tree) =
  match tree with
  | Jump _ -> []
  | Switch { subject = _; cases; default } ->
      List.concat_map (fun case -> guards (case_tree case)) cases
      @ Option.fold ~none:[] ~some:guards default
  | Guard { guard; pass; fail } -> (guard :: guards pass) @ guards fail

let rec map_guards f (tree : Core_ir.tree) : Core_ir.tree =
  match tree with
  | Jump _ -> tree
  | Switch { subject; cases; default } ->
      let case (case : Core_ir.case) : Core_ir.case =
        match case with
        | Value_case { value; tree } ->
            Value_case { value; tree = map_guards f tree }
        | Constructor_case { constructor; fields; tree } ->
            Constructor_case { constructor; fields; tree = map_guards f tree }
      in
      Switch
        {
          subject;
          cases = List.map case cases;
          default = Option.map (map_guards f) default;
        }
  | Guard { guard; pass; fail } ->
      Guard
        { guard = f guard; pass = map_guards f pass; fail = map_guards f fail }
