(* Text_pattern: a string literal as the bit pattern of its bytes. *)

let layout text span : Bit_pattern.t =
  let bytes =
    List.init (Source_text.length text) (fun index ->
        Int64.of_int (Source_text.byte text index))
  in
  let segment magnitude : unit Ast.segment =
    {
      term = { desc = Term_literal (Integer_term { negative = false; magnitude }); span };
      format =
        { desc = Integer_format { signed = false; width = 8; endian = Big_endian }; span };
    }
  in
  let field magnitude : Bit_pattern.field =
    {
      term = Bit_literal { negative = false; magnitude };
      format = Bit_integer { signed = false; width = 8; endian = Big_endian };
      term_span = span;
      format_span = span;
    }
  in
  match
    Bit_layout_check.check
      (Pattern { subject = Some Subject_bytes })
      ~lookup:(fun _ -> None) ~span (List.map segment bytes)
  with
  | Ok schedule -> { fields = List.map field bytes; schedule }
  | Error _ -> Internal_error.at span "the bytes of a text refused as a layout"
