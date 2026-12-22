(* Knuth-Bendix completion, ported from the SML/NJ benchmark suite's
   programs/knuth-bendix, after a program by Gerard Huet in CAML.

   COPYRIGHT (c) 2024 The Fellowship of SML/NJ (https://smlnj.org)
   All rights reserved.

   Copyright (c) 2024, Standard ML of New Jersey

   Redistribution and use in source and binary forms, with or without
   modification, are permitted provided that the following conditions are met:

   1. Redistributions of source code must retain the above copyright notice, this
      list of conditions and the following disclaimer.

   2. Redistributions in binary form must reproduce the above copyright notice,
      this list of conditions and the following disclaimer in the documentation
      and/or other materials provided with the distribution.

   3. Neither the name of the copyright holder nor the names of its
      contributors may be used to endorse or promote products derived from
      this software without specific prior written permission.

   THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
   AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
   IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
   DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
   FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
   DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
   SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
   CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
   OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
   OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

   main () runs the benchmark [iterations] times and returns 7819, the check
   value, or the first result that differs from it. One iteration completes
   seven axioms of geometry and takes a checksum of the rules found. *)

val iterations = 1

fun it_list f =
  let
    fun it_rec a [] = a
      | it_rec a (b :: l) = it_rec (f a b) l
  in it_rec end

(* it_list over two lists with an f that can fail; NONE when it does or the
   lengths differ. *)
fun it_list2 f =
  let
    fun it_rec a [] [] = SOME a
      | it_rec a (a1 :: l1) (a2 :: l2) =
          (case f a (a1, a2) of
             SOME a => it_rec a l1 l2
           | NONE => NONE)
      | it_rec _ _ _ = NONE
  in it_rec end

fun exists p =
  let
    fun exists_rec [] = false
      | exists_rec (a :: l) = p a orelse exists_rec l
  in exists_rec end

fun for_all p =
  let
    fun for_all_rec [] = true
      | for_all_rec (a :: l) = p a andalso for_all_rec l
  in for_all_rec end

(* The first result of f that is no failure. *)
fun try_find f =
  let
    fun try_find_rec [] = NONE
      | try_find_rec (a :: l) =
          (case f a of
             SOME b => SOME b
           | NONE => try_find_rec l)
  in try_find_rec end

fun partition p =
  let
    fun part_rec [] = ([], [])
      | part_rec (a :: l) =
          let val (pos, neg) = part_rec l
          in if p a then (a :: pos, neg) else (pos, a :: neg) end
  in part_rec end

fun mem (a : int) l = exists (fn b => a = b) l

fun union l1 =
  let
    fun union_rec [] = l1
      | union_rec (a :: l) =
          if mem a l1 then union_rec l else a :: union_rec l
  in union_rec end

fun assoc (a : int) =
  let
    fun assoc_rec [] = NONE
      | assoc_rec ((b, d) :: l) = if a = b then SOME d else assoc_rec l
  in assoc_rec end

(****************** Term manipulations *****************)

datatype oper = U | Times | I | B | C | A

datatype term =
    Var of int
  | Term of oper * term list

fun same (Var m, Var n) = m = n
  | same (Term (op1, sons1), Term (op2, sons2)) =
      op1 = op2 andalso ListPair.allEq same (sons1, sons2)
  | same (Var _, Term _) = false
  | same (Term _, Var _) = false

fun vars (Var n) = [n]
  | vars (Term (_, l)) = vars_of_list l
and vars_of_list [] = []
  | vars_of_list (t :: r) = union (vars t) (vars_of_list r)

fun substitute subst =
  let
    fun subst_rec (Term (oper, sons)) = Term (oper, List.map subst_rec sons)
      | subst_rec (t as Var n) = Option.getOpt (assoc n subst, t)
  in subst_rec end

(* change f l n is l with f applied to its element n, counted from 1.  The
   positions come from walks over the same term, so they are in the list. *)
fun change f =
  let
    fun change_rec (h :: t) n =
          if n = 1 then f h :: t else h :: change_rec t (n - 1)
      | change_rec [] _ = General.unreachable ()
  in change_rec end

(* replace m u n is m with n at the position u. *)
fun replace m u n =
  let
    fun reprec (_, []) = n
      | reprec (Term (oper, sons), k :: u) =
          Term (oper, change (fn p => reprec (p, u)) sons k)
      | reprec (Var _, _ :: _) = General.unreachable ()
  in reprec (m, u) end

(* The substitution that makes term1 term2, or NONE. *)
fun matching term1 term2 =
  let
    fun match_rec subst (Var v, m) =
          (case assoc v subst of
             SOME t => if same (m, t) then SOME subst else NONE
           | NONE => SOME ((v, m) :: subst))
      | match_rec subst (Term (op1, sons1), Term (op2, sons2)) =
          if op1 = op2 then it_list2 match_rec subst sons1 sons2 else NONE
      | match_rec _ (Term _, Var _) = NONE
  in match_rec [] (term1, term2) end

(* A naive unification algorithm. *)

fun compsubst subst1 subst2 =
  List.map (fn (v, t) => (v, substitute subst1 t)) subst2 @ subst1

fun occurs n =
  let
    fun occur_rec (Var m) = m = n
      | occur_rec (Term (_, sons)) = exists occur_rec sons
  in occur_rec end

fun unify (term1 as Var n1, term2) =
      if same (term1, term2) then SOME []
      else if occurs n1 term2 then NONE
      else SOME [(n1, term2)]
  | unify (term1, Var n2) =
      if occurs n2 term1 then NONE else SOME [(n2, term1)]
  | unify (Term (op1, sons1), Term (op2, sons2)) =
      if op1 = op2 then
        it_list2 (fn s => fn (t1, t2) =>
            Option.map (fn s1 => compsubst s1 s)
              (unify (substitute s t1, substitute s t2)))
          [] sons1 sons2
      else NONE

(****************** Equation manipulations *************)

(* A rule: its number, how many variables it has, and its two sides. *)
type rule = int * (int * (term * term))

(* Standardizes an equation so its variables are 1, 2, ... *)
fun mk_rule m n =
  let
    val all_vars = union (vars m) (vars n)
    val (k, subst) =
      it_list (fn (i, sigma) => fn v => (i + 1, (v, Var i) :: sigma))
        (1, []) all_vars
  in (k - 1, (substitute subst m, substitute subst n)) end

(****************** Rewriting **************************)

(* Top-level rewriting.  Let l = r be an equation and m a term that l
   matches with the substitution sigma: the image of m is sigma r. *)
fun reduce l m r =
  Option.map (fn sigma => substitute sigma r) (matching l m)

(* Whether l matches a term or one inside it. *)
fun reducible l =
  let
    fun redrec m =
      Option.isSome (matching l m)
      orelse (case m of
                Term (_, sons) => exists redrec sons
              | Var _ => false)
  in redrec end

fun mreduce (rules : rule list) m =
  try_find (fn (_, (_, (l, r))) => reduce l m r) rules

(* One step of rewriting in leftmost-outermost strategy, with multiple
   rules; NONE when there is no redex. *)
fun mrewrite1 rules =
  let
    fun rewrec m =
      case mreduce rules m of
        SOME m' => SOME m'
      | NONE =>
          case m of
            Term (f, sons) =>
              Option.map (fn sons => Term (f, sons)) (tryrec sons)
          | Var _ => NONE
    and tryrec [] = NONE
      | tryrec (son :: rest) =
          case rewrec son of
            SOME son' => SOME (son' :: rest)
          | NONE => Option.map (fn rest => son :: rest) (tryrec rest)
  in rewrec end

(* Repeats mrewrite1 to a normal form. *)
fun mrewrite_all rules m =
  case mrewrite1 rules m of
    SOME m' => mrewrite_all rules m'
  | NONE => m

(************************ Recursive Path Ordering ****************************)

datatype ordering = Greater | Equal | NotGE

fun ge_ord order pair = order pair <> NotGE
fun gt_ord order pair = order pair = Greater

(* Lexicographic extension of order to the terms m and n. *)
fun lex_ext order (m, sons1, n, sons2) =
  let
    fun lexrec ([], []) = Equal
      | lexrec ([], _) = NotGE
      | lexrec (_, []) = Greater
      | lexrec (x1 :: l1, x2 :: l2) =
          case order (x1, x2) of
            Greater =>
              if for_all (fn n' => gt_ord order (m, n')) l2 then Greater
              else NotGE
          | Equal => lexrec (l1, l2)
          | NotGE =>
              if exists (fn m' => ge_ord order (m', n)) l1 then Greater
              else NotGE
  in lexrec (sons1, sons2) end

fun rpo op_order ext =
  let
    fun rporec (m, n) =
      if same (m, n) then Equal
      else
        case (m, n) of
          (Var _, _) => NotGE
        | (Term _, Var v) => if occurs v m then Greater else NotGE
        | (Term (op1, sons1), Term (op2, sons2)) =>
            case op_order op1 op2 of
              Greater =>
                if for_all (fn n' => gt_ord rporec (m, n')) sons2 then Greater
                else NotGE
            | Equal => ext rporec (m, sons1, n, sons2)
            | NotGE =>
                if exists (fn m' => ge_ord rporec (m', n)) sons1 then Greater
                else NotGE
  in rporec end

(****************** Critical pairs *********************)

(* The positions that find gives for each of a term's sons, seen from the
   term. *)
fun super_sons find sons =
  let
    fun collate (pairs, n) son =
      (pairs @ List.map (fn (u, sigma) => (n :: u, sigma)) (find son), n + 1)
    val (pairs, _) = it_list collate ([], 1) sons
  in pairs end

(* All (u, sigma) such that the term at the position u, no variable, unifies
   with m, with the principal unifier sigma. *)
fun super m =
  let
    fun suprec (Var _) = []
      | suprec (n as Term (_, sons)) =
          let val insides = super_sons suprec sons in
            case unify (m, n) of
              SOME sigma => ([], sigma) :: insides
            | NONE => insides
          end
  in suprec end

(* The same without the position of the whole term. *)
fun super_strict m (Term (_, sons)) = super_sons (super m) sons
  | super_strict _ (Var _) = []

fun mk_pair (r1, l2, r2) (u, sigma) =
  (substitute sigma (replace l2 u r1), substitute sigma r2)

(* Critical pairs of l1 = r1 with l2 = r2. *)
fun critical_pairs (l1, r1) (l2, r2) =
  List.map (mk_pair (r1, l2, r2)) (super l1 l2)

(* Strict critical pairs of l1 = r1 with l2 = r2. *)
fun strict_critical_pairs (l1, r1) (l2, r2) =
  List.map (mk_pair (r1, l2, r2)) (super_strict l1 l2)

(* All critical pairs of eq1 with eq2. *)
fun mutual_critical_pairs eq1 eq2 =
  strict_critical_pairs eq1 eq2 @ critical_pairs eq2 eq1

(* Renaming of variables. *)
fun rename n (t1, t2) =
  let
    fun ren_rec (Var k) = Var (k + n)
      | ren_rec (Term (oper, sons)) = Term (oper, List.map ren_rec sons)
  in (ren_rec t1, ren_rec t2) end

(************************ Completion ******************************)

fun pair_of ((_, (_, pair)) : rule) = pair

(* The improved Knuth-Bendix completion procedure: the completed rules, or
   NONE when an equation can be oriented in neither direction.  n is the
   last rule's number, and k and l the rules whose critical pairs are being
   done. *)
fun kb_completion greater =
  let
    fun kbrec n (rules : rule list) =
      let
        val normal_form = mrewrite_all rules
        fun process failures (k, l) [] =
              if k < l then next_criticals failures (k + 1, l)
              else if l < n then next_criticals failures (1, l + 1)
              else (case failures of [] => SOME rules | _ :: _ => NONE)
          | process failures (k, l) ((m, n') :: eqs) =
              let
                val m = normal_form m
                val n' = normal_form n'
                fun enter_rule (left, right) =
                  let
                    val new_rule = (n + 1, mk_rule left right)
                    val (redl, irredl) =
                      partition (fn rule => reducible left (#1 (pair_of rule)))
                        rules
                    fun right_reduce (k, (_, (l, r))) =
                      (k, mk_rule l (mrewrite_all (new_rule :: rules) r))
                    val irreds = List.map right_reduce irredl
                  in
                    kbrec (n + 1) (new_rule :: irreds) [] (k, l)
                      (eqs @ List.map pair_of redl @ failures)
                  end
              in
                if same (m, n') then process failures (k, l) eqs
                else if greater (m, n') then enter_rule (m, n')
                else if greater (n', m) then enter_rule (n', m)
                else process ((m, n') :: failures) (k, l) eqs
              end
        (* A rule that is not found has been deleted. *)
        and next_criticals failures (k, l) =
              case assoc l rules of
                NONE => next_criticals failures (1, l + 1)
              | SOME (v, el) =>
                  if k = l then
                    process failures (k, l)
                      (strict_critical_pairs el (rename v el))
                  else
                    case assoc k rules of
                      NONE => next_criticals failures (k + 1, l)
                    | SOME (_, ek) =>
                        process failures (k, l)
                          (mutual_critical_pairs el (rename v ek))
      in process end
  in kbrec end

fun times (x, y) = Term (Times, [x, y])
fun inverse x = Term (I, [x])
val u = Term (U, [])
val a = Term (A, [])
val b = Term (B, [])
val c = Term (C, [])

val geom_rules =
  [(times (u, Var 1), Var 1),
   (times (inverse (Var 1), Var 1), u),
   (times (times (Var 1, Var 2), Var 3), times (Var 1, times (Var 2, Var 3))),
   (times (a, b), times (b, a)),
   (times (c, c), u),
   (times (c, times (a, inverse c)), inverse a),
   (times (c, times (b, inverse c)), b)]

fun group_rank oper =
  case oper of U => 0 | Times => 1 | I => 2 | B => 3 | C => 4 | A => 5

fun group_precedence op1 op2 =
  let
    val r1 = group_rank op1
    val r2 = group_rank op2
  in if r1 = r2 then Equal else if r1 > r2 then Greater else NotGE end

fun greater pair = gt_ord (rpo group_precedence lex_ext) pair

fun mix (sum, x) = (sum * 31 + x) mod 65521

fun mix_term (Var n, sum) = mix (sum, 100 + n)
  | mix_term (Term (oper, sons), sum) =
      List.foldl mix_term (mix (sum, group_rank oper)) sons

(* A checksum of the rules, the last one entered first. *)
fun checksum (rules : rule list) =
  List.foldl (fn ((k, (_, (m, n))), sum) =>
      mix_term (n, mix_term (m, mix (sum, k))))
    0 rules

fun benchmark () =
  case kb_completion greater 0 [] [] (0, 0) geom_rules of
    SOME rules => checksum rules
  | NONE => ~1

val check = 7819

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
