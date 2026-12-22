(* twenty-four, ported from the SML/NJ benchmark suite's
   programs/twenty-four.

   COPYRIGHT (c) 2026 The Fellowship of SML/NJ (https://smlnj.org)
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

   main () runs the benchmark [iterations] times and returns 44, the check
   value, or the first result that differs from it. One iteration counts the
   expressions over the cards 4, 7, 8 and 8 that make 24. *)

val iterations = 1

datatype expr =
    Const of int
  | Sum of expr * expr
  | Diff of expr * expr
  | Prod of expr * expr
  | Quot of expr * expr

fun eval (Const c) = Real.fromInt c
  | eval (Sum (e1, e2)) = eval e1 + eval e2
  | eval (Diff (e1, e2)) = eval e1 - eval e2
  | eval (Prod (e1, e2)) = eval e1 * eval e2
  | eval (Quot (e1, e2)) = eval e1 / eval e2  (* div 0 will be inf *)

fun splitAt (xs, n) =
  let
    fun split (0, suffix, rPrefix) = (List.rev rPrefix, suffix)
      | split (_, [], _) = General.unreachable ()  (* n is below the length *)
      | split (i, x :: xs, rPrefix) = split (i - 1, xs, x :: rPrefix)
  in split (n, xs, []) end

(* Every (backtracking) function from here on takes two continuations:
     succ : result * (unit -> 'a) -> 'a
     fail : unit -> 'a
   A function calls succ (result, resume) to return a value and a callback
   to resume computation.  It calls fail () when there is no more
   computation to be done.  As a result, all calls of backtracking
   functions are tail calls. *)

(* Splits a list to a pair of two non-empty lists. *)
fun partition xs succ fail =
  let
    val len = List.length xs
    fun p n succ fail =
      if n < len then succ (splitAt (xs, n), fn () => p (n + 1) succ fail)
      else fail ()
  in p 1 succ fail end

(* Combines two expressions using all four operators. *)
fun combineExps (exp1, exp2) succ fail =
  succ (Sum (exp1, exp2), fn () =>
  succ (Diff (exp1, exp2), fn () =>
  succ (Prod (exp1, exp2), fn () =>
  succ (Quot (exp1, exp2), fail))))

(* Generates all possible expression trees from a list of expressions. *)
fun allTrees [] _ _ = General.unreachable ()  (* a hand has cards *)
  | allTrees [x] succ fail = succ (x, fail)
  | allTrees xs succ fail =
      partition xs
        (fn ((left, right), resume) =>
           allTrees left (fn (leftTree, resume) =>
             allTrees right (fn (rightTree, resume) =>
               combineExps (leftTree, rightTree) succ resume)
             resume)
           resume)
        fail

(* Checks if an expression evaluates to 24. *)
fun checkExp exp succ fail =
  if Real.== (eval exp, 24.0) then succ (exp, fail) else fail ()

(* Inserts v into all positions in lst. *)
fun insert v [] succ fail = succ ([v], fail)
  | insert v (lst as (x :: xs)) succ fail =
      succ (v :: lst, fn () =>
        insert v xs (fn (res, resume) => succ (x :: res, resume)) fail)

(* Generates all permutations of a list. *)
fun permutations [] succ fail = succ ([], fail)
  | permutations (x :: xs) succ fail =
      permutations xs (fn (res, resume) => insert x res succ resume) fail

fun solve nums succ fail =
  permutations (List.map Const nums)
    (fn (perm, resume) =>
       allTrees perm (fn (exp, resume) => checkExp exp succ resume) resume)
    fail

fun countSolutions hand =
  solve hand (fn (_, resume) => 1 + resume ()) (fn () => 0)

fun benchmark () = countSolutions [4, 7, 8, 8]

val check = 44

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
