type 'name t =
  | Literal of Exact.t
  | Name of 'name
  | Operation of {
      operator : Ast.size_operator;
      left : 'name t;
      right : 'name t;
    }

let rec of_ast (size : Ast.size) =
  match size.desc with
  | Size_literal { negative; magnitude } ->
      let n = Exact.of_unsigned_int64 magnitude in
      Literal (if negative then Exact.negate n else n)
  | Size_name name -> Name name
  | Size_operation { operator; left; right } ->
      Operation { operator; left = of_ast left; right = of_ast right }

let rec map f = function
  | Literal n -> Literal n
  | Name name -> Name (f name)
  | Operation { operator; left; right } ->
      Operation { operator; left = map f left; right = map f right }

let rec names = function
  | Literal _ -> []
  | Name name -> [ name ]
  | Operation { left; right; _ } -> names left @ names right

type failure = Overflow | Divide_by_zero | Literal_beyond_int

let failure_of : Integer_arithmetic.fault -> failure = function
  | Overflow -> Overflow
  | Divide_by_zero -> Divide_by_zero

let operation : Ast.size_operator -> Infix.arithmetic = function
  | Size_add -> Add
  | Size_sub -> Subtract
  | Size_mul -> Multiply
  | Size_div -> Floor_divide
  | Size_mod -> Floor_modulo

let rec value name = function
  | Literal n ->
      if Integer_arithmetic.fits I32 n then Ok n else Error Literal_beyond_int
  | Name n ->
      let v = name n in
      if Integer_arithmetic.fits I32 v then Ok v else Error Overflow
  | Operation { operator; left; right } ->
      Result.bind (value name left) (fun a ->
          Result.bind (value name right) (fun b ->
              Integer_arithmetic.arithmetic I32 (operation operator) a b
              |> Result.map_error failure_of))
