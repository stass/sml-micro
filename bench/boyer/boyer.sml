(* Boyer's tautology checker, ported from the SML/NJ benchmark suite's
   programs/boyer, after the Gabriel Lisp benchmarks.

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

   main () checks one proposition [iterations] times and returns 27745, the
   number of symbols and variables of the rewritten proposition, when every
   run found it a tautology of that size, or the first result that differs
   from it. *)

val iterations = 1

(* The function symbols, which the original names by strings. *)
val f_add1 = 0
val f_and = 1
val f_append = 2
val f_assignedp = 3
val f_assignment = 4
val f_assume_false = 5
val f_assume_true = 6
val f_big_plus = 7
val f_boolean = 8
val f_car = 9
val f_cdr = 10
val f_codegen = 11
val f_compile = 12
val f_cons = 13
val f_count_list = 14
val f_countps_ = 15
val f_countps_loop = 16
val f_delete = 17
val f_difference = 18
val f_divides = 19
val f_dsort = 20
val f_eqp = 21
val f_equal = 22
val f_even1 = 23
val f_exec = 24
val f_exp = 25
val f_f = 26
val f_fact_ = 27
val f_fact_loop = 28
val f_false = 29
val f_falsify = 30
val f_falsify1 = 31
val f_fix = 32
val f_flatten = 33
val f_gcd = 34
val f_ge = 35
val f_get = 36
val f_gother = 37
val f_greatest_factor = 38
val f_gt = 39
val f_if = 40
val f_iff = 41
val f_implies = 42
val f_intersect = 43
val f_last = 44
val f_le = 45
val f_length = 46
val f_listp = 47
val f_lt = 48
val f_mc_flatten = 49
val f_meaning = 50
val f_member = 51
val f_nil = 52
val f_nlistp = 53
val f_normalize = 54
val f_not = 55
val f_nth = 56
val f_numberp = 57
val f_odd = 58
val f_one = 59
val f_optimize = 60
val f_or = 61
val f_plus = 62
val f_plus_fringe = 63
val f_plus_tree = 64
val f_power_eval = 65
val f_power_rep = 66
val f_prime = 67
val f_prime1 = 68
val f_prime_list = 69
val f_quotient = 70
val f_remainder = 71
val f_reverse = 72
val f_reverse_ = 73
val f_reverse_loop = 74
val f_samefringe = 75
val f_set = 76
val f_sigma = 77
val f_six = 78
val f_sort2 = 79
val f_sort_lp = 80
val f_sub1 = 81
val f_tautology_checker = 82
val f_tautologyp = 83
val f_times = 84
val f_times_list = 85
val f_true = 86
val f_two = 87
val f_value = 88
val f_zero = 89
val f_zerop = 90

(* A term as it is written: a variable, or a symbol applied to terms. *)
datatype pattern = V of int | P of int * pattern list

(* The rewrite rules, each a term and what replaces it. *)
val rules =
  [(P (f_compile, [V 5]),
    P (f_reverse, [P (f_codegen, [P (f_optimize, [V 5]), P (f_nil, [])])])),
   (P (f_eqp, [V 23, V 24]),
    P (f_equal, [P (f_fix, [V 23]), P (f_fix, [V 24])])),
   (P (f_gt, [V 23, V 24]),
    P (f_lt, [V 24, V 23])),
   (P (f_le, [V 23, V 24]),
    P (f_ge, [V 24, V 23])),
   (P (f_ge, [V 23, V 24]),
    P (f_le, [V 24, V 23])),
   (P (f_boolean, [V 23]),
    P (f_or,
        [P (f_equal, [V 23, P (f_true, [])]),
         P (f_equal, [V 23, P (f_false, [])])])),
   (P (f_iff, [V 23, V 24]),
    P (f_and, [P (f_implies, [V 23, V 24]), P (f_implies, [V 24, V 23])])),
   (P (f_even1, [V 23]),
    P (f_if,
        [P (f_zerop, [V 23]),
         P (f_true, []),
         P (f_odd, [P (f_sub1, [V 23])])])),
   (P (f_countps_, [V 11, V 15]),
    P (f_countps_loop, [V 11, V 15, P (f_zero, [])])),
   (P (f_fact_, [V 8]),
    P (f_fact_loop, [V 8, P (f_one, [])])),
   (P (f_reverse_, [V 23]),
    P (f_reverse_loop, [V 23, P (f_nil, [])])),
   (P (f_divides, [V 23, V 24]),
    P (f_zerop, [P (f_remainder, [V 24, V 23])])),
   (P (f_assume_true, [V 21, V 0]),
    P (f_cons, [P (f_cons, [V 21, P (f_true, [])]), V 0])),
   (P (f_assume_false, [V 21, V 0]),
    P (f_cons, [P (f_cons, [V 21, P (f_false, [])]), V 0])),
   (P (f_tautology_checker, [V 23]),
    P (f_tautologyp, [P (f_normalize, [V 23]), P (f_nil, [])])),
   (P (f_falsify, [V 23]),
    P (f_falsify1, [P (f_normalize, [V 23]), P (f_nil, [])])),
   (P (f_prime, [V 23]),
    P (f_and,
        [P (f_not, [P (f_zerop, [V 23])]),
         P (f_not, [P (f_equal, [V 23, P (f_add1, [P (f_zero, [])])])]),
         P (f_prime1, [V 23, P (f_sub1, [V 23])])])),
   (P (f_and, [V 15, V 16]),
    P (f_if,
        [V 15,
         P (f_if, [V 16, P (f_true, []), P (f_false, [])]),
         P (f_false, [])])),
   (P (f_or, [V 15, V 16]),
    P (f_if,
        [V 15,
         P (f_true, []),
         P (f_if, [V 16, P (f_true, []), P (f_false, [])]),
         P (f_false, [])])),
   (P (f_not, [V 15]),
    P (f_if, [V 15, P (f_false, []), P (f_true, [])])),
   (P (f_implies, [V 15, V 16]),
    P (f_if,
        [V 15,
         P (f_if, [V 16, P (f_true, []), P (f_false, [])]),
         P (f_true, [])])),
   (P (f_fix, [V 23]),
    P (f_if, [P (f_numberp, [V 23]), V 23, P (f_zero, [])])),
   (P (f_if, [P (f_if, [V 0, V 1, V 2]), V 3, V 4]),
    P (f_if, [V 0, P (f_if, [V 1, V 3, V 4]), P (f_if, [V 2, V 3, V 4])])),
   (P (f_zerop, [V 23]),
    P (f_or,
        [P (f_equal, [V 23, P (f_zero, [])]),
         P (f_not, [P (f_numberp, [V 23])])])),
   (P (f_plus, [P (f_plus, [V 23, V 24]), V 25]),
    P (f_plus, [V 23, P (f_plus, [V 24, V 25])])),
   (P (f_equal, [P (f_plus, [V 0, V 1]), P (f_zero, [])]),
    P (f_and, [P (f_zerop, [V 0]), P (f_zerop, [V 1])])),
   (P (f_difference, [V 23, V 23]),
    P (f_zero, [])),
   (P (f_equal, [P (f_plus, [V 0, V 1]), P (f_plus, [V 0, V 2])]),
    P (f_equal, [P (f_fix, [V 1]), P (f_fix, [V 2])])),
   (P (f_equal, [P (f_zero, []), P (f_difference, [V 23, V 24])]),
    P (f_not, [P (f_gt, [V 24, V 23])])),
   (P (f_equal, [V 23, P (f_difference, [V 23, V 24])]),
    P (f_and,
        [P (f_numberp, [V 23]),
         P (f_or,
             [P (f_equal, [V 23, P (f_zero, [])]),
              P (f_zerop, [V 24])])])),
   (P (f_meaning, [P (f_plus_tree, [P (f_append, [V 23, V 24])]), V 0]),
    P (f_plus,
        [P (f_meaning, [P (f_plus_tree, [V 23]), V 0]),
         P (f_meaning, [P (f_plus_tree, [V 24]), V 0])])),
   (P (f_meaning, [P (f_plus_tree, [P (f_plus_fringe, [V 23])]), V 0]),
    P (f_fix, [P (f_meaning, [V 23, V 0])])),
   (P (f_append, [P (f_append, [V 23, V 24]), V 25]),
    P (f_append, [V 23, P (f_append, [V 24, V 25])])),
   (P (f_reverse, [P (f_append, [V 0, V 1])]),
    P (f_append, [P (f_reverse, [V 1]), P (f_reverse, [V 0])])),
   (P (f_times, [V 23, P (f_plus, [V 24, V 25])]),
    P (f_plus, [P (f_times, [V 23, V 24]), P (f_times, [V 23, V 25])])),
   (P (f_times, [P (f_times, [V 23, V 24]), V 25]),
    P (f_times, [V 23, P (f_times, [V 24, V 25])])),
   (P (f_equal, [P (f_times, [V 23, V 24]), P (f_zero, [])]),
    P (f_or, [P (f_zerop, [V 23]), P (f_zerop, [V 24])])),
   (P (f_exec, [P (f_append, [V 23, V 24]), V 15, V 4]),
    P (f_exec, [V 24, P (f_exec, [V 23, V 15, V 4]), V 4])),
   (P (f_mc_flatten, [V 23, V 24]),
    P (f_append, [P (f_flatten, [V 23]), V 24])),
   (P (f_member, [V 23, P (f_append, [V 0, V 1])]),
    P (f_or, [P (f_member, [V 23, V 0]), P (f_member, [V 23, V 1])])),
   (P (f_member, [V 23, P (f_reverse, [V 24])]),
    P (f_member, [V 23, V 24])),
   (P (f_length, [P (f_reverse, [V 23])]),
    P (f_length, [V 23])),
   (P (f_member, [V 0, P (f_intersect, [V 1, V 2])]),
    P (f_and, [P (f_member, [V 0, V 1]), P (f_member, [V 0, V 2])])),
   (P (f_nth, [P (f_zero, []), V 8]),
    P (f_zero, [])),
   (P (f_exp, [V 8, P (f_plus, [V 9, V 10])]),
    P (f_times, [P (f_exp, [V 8, V 9]), P (f_exp, [V 8, V 10])])),
   (P (f_exp, [V 8, P (f_times, [V 9, V 10])]),
    P (f_exp, [P (f_exp, [V 8, V 9]), V 10])),
   (P (f_reverse_loop, [V 23, V 24]),
    P (f_append, [P (f_reverse, [V 23]), V 24])),
   (P (f_reverse_loop, [V 23, P (f_nil, [])]),
    P (f_reverse, [V 23])),
   (P (f_count_list, [V 25, P (f_sort_lp, [V 23, V 24])]),
    P (f_plus,
        [P (f_count_list, [V 25, V 23]),
         P (f_count_list, [V 25, V 24])])),
   (P (f_equal, [P (f_append, [V 0, V 1]), P (f_append, [V 0, V 2])]),
    P (f_equal, [V 1, V 2])),
   (P (f_plus,
        [P (f_remainder, [V 23, V 24]),
         P (f_times, [V 24, P (f_quotient, [V 23, V 24])])]),
    P (f_fix, [V 23])),
   (P (f_power_eval, [P (f_big_plus, [V 11, V 8, V 1]), V 1]),
    P (f_plus, [P (f_power_eval, [V 11, V 1]), V 8])),
   (P (f_power_eval, [P (f_big_plus, [V 23, V 24, V 8, V 1]), V 1]),
    P (f_plus,
        [V 8,
         P (f_plus,
             [P (f_power_eval, [V 23, V 1]),
              P (f_power_eval, [V 24, V 1])])])),
   (P (f_remainder, [V 24, P (f_one, [])]),
    P (f_zero, [])),
   (P (f_lt, [P (f_remainder, [V 23, V 24]), V 24]),
    P (f_not, [P (f_zerop, [V 24])])),
   (P (f_remainder, [V 23, V 23]),
    P (f_zero, [])),
   (P (f_lt, [P (f_quotient, [V 8, V 9]), V 8]),
    P (f_and,
        [P (f_not, [P (f_zerop, [V 8])]),
         P (f_or,
             [P (f_zerop, [V 9]),
              P (f_not, [P (f_equal, [V 9, P (f_one, [])])])])])),
   (P (f_lt, [P (f_remainder, [V 23, V 24]), V 23]),
    P (f_and,
        [P (f_not, [P (f_zerop, [V 24])]),
         P (f_not, [P (f_zerop, [V 23])]),
         P (f_not, [P (f_lt, [V 23, V 24])])])),
   (P (f_power_eval, [P (f_power_rep, [V 8, V 1]), V 1]),
    P (f_fix, [V 8])),
   (P (f_power_eval,
        [P (f_big_plus,
             [P (f_power_rep, [V 8, V 1]),
              P (f_power_rep, [V 9, V 1]),
              P (f_zero, []),
              V 1]),
         V 1]),
    P (f_plus, [V 8, V 9])),
   (P (f_gcd, [V 23, V 24]),
    P (f_gcd, [V 24, V 23])),
   (P (f_nth, [P (f_append, [V 0, V 1]), V 8]),
    P (f_append,
        [P (f_nth, [V 0, V 8]),
         P (f_nth, [V 1, P (f_difference, [V 8, P (f_length, [V 0])])])])),
   (P (f_difference, [P (f_plus, [V 23, V 24]), V 23]),
    P (f_fix, [V 24])),
   (P (f_difference, [P (f_plus, [V 24, V 23]), V 23]),
    P (f_fix, [V 24])),
   (P (f_difference, [P (f_plus, [V 23, V 24]), P (f_plus, [V 23, V 25])]),
    P (f_difference, [V 24, V 25])),
   (P (f_times, [V 23, P (f_difference, [V 2, V 22])]),
    P (f_difference, [P (f_times, [V 2, V 23]), P (f_times, [V 22, V 23])])),
   (P (f_remainder, [P (f_times, [V 23, V 25]), V 25]),
    P (f_zero, [])),
   (P (f_difference, [P (f_plus, [V 1, P (f_plus, [V 0, V 2])]), V 0]),
    P (f_plus, [V 1, V 2])),
   (P (f_difference, [P (f_add1, [P (f_plus, [V 24, V 25])]), V 25]),
    P (f_add1, [V 24])),
   (P (f_lt, [P (f_plus, [V 23, V 24]), P (f_plus, [V 23, V 25])]),
    P (f_lt, [V 24, V 25])),
   (P (f_lt, [P (f_times, [V 23, V 25]), P (f_times, [V 24, V 25])]),
    P (f_and, [P (f_not, [P (f_zerop, [V 25])]), P (f_lt, [V 23, V 24])])),
   (P (f_lt, [V 24, P (f_plus, [V 23, V 24])]),
    P (f_not, [P (f_zerop, [V 23])])),
   (P (f_gcd, [P (f_times, [V 23, V 25]), P (f_times, [V 24, V 25])]),
    P (f_times, [V 25, P (f_gcd, [V 23, V 24])])),
   (P (f_value, [P (f_normalize, [V 23]), V 0]),
    P (f_value, [V 23, V 0])),
   (P (f_equal, [P (f_flatten, [V 23]), P (f_cons, [V 24, P (f_nil, [])])]),
    P (f_and, [P (f_nlistp, [V 23]), P (f_equal, [V 23, V 24])])),
   (P (f_listp, [P (f_gother, [V 23])]),
    P (f_listp, [V 23])),
   (P (f_samefringe, [V 23, V 24]),
    P (f_equal, [P (f_flatten, [V 23]), P (f_flatten, [V 24])])),
   (P (f_equal, [P (f_greatest_factor, [V 23, V 24]), P (f_zero, [])]),
    P (f_and,
        [P (f_or, [P (f_zerop, [V 24]), P (f_equal, [V 24, P (f_one, [])])]),
         P (f_equal, [V 23, P (f_zero, [])])])),
   (P (f_equal, [P (f_greatest_factor, [V 23, V 24]), P (f_one, [])]),
    P (f_equal, [V 23, P (f_one, [])])),
   (P (f_numberp, [P (f_greatest_factor, [V 23, V 24])]),
    P (f_not,
        [P (f_and,
             [P (f_or,
                  [P (f_zerop, [V 24]),
                   P (f_equal, [V 24, P (f_one, [])])]),
              P (f_not, [P (f_numberp, [V 23])])])])),
   (P (f_times_list, [P (f_append, [V 23, V 24])]),
    P (f_times, [P (f_times_list, [V 23]), P (f_times_list, [V 24])])),
   (P (f_prime_list, [P (f_append, [V 23, V 24])]),
    P (f_and, [P (f_prime_list, [V 23]), P (f_prime_list, [V 24])])),
   (P (f_equal, [V 25, P (f_times, [V 22, V 25])]),
    P (f_and,
        [P (f_numberp, [V 25]),
         P (f_or,
             [P (f_equal, [V 25, P (f_zero, [])]),
              P (f_equal, [V 22, P (f_one, [])])])])),
   (P (f_ge, [V 23, V 24]),
    P (f_not, [P (f_lt, [V 23, V 24])])),
   (P (f_equal, [V 23, P (f_times, [V 23, V 24])]),
    P (f_or,
        [P (f_equal, [V 23, P (f_zero, [])]),
         P (f_and,
             [P (f_numberp, [V 23]),
              P (f_equal, [V 24, P (f_one, [])])])])),
   (P (f_remainder, [P (f_times, [V 24, V 23]), V 24]),
    P (f_zero, [])),
   (P (f_equal, [P (f_times, [V 0, V 1]), P (f_one, [])]),
    P (f_and,
        [P (f_not, [P (f_equal, [V 0, P (f_zero, [])])]),
         P (f_not, [P (f_equal, [V 1, P (f_zero, [])])]),
         P (f_numberp, [V 0]),
         P (f_numberp, [V 1]),
         P (f_equal, [P (f_sub1, [V 0]), P (f_zero, [])]),
         P (f_equal, [P (f_sub1, [V 1]), P (f_zero, [])])])),
   (P (f_lt,
        [P (f_length, [P (f_delete, [V 23, V 11])]),
         P (f_length, [V 11])]),
    P (f_member, [V 23, V 11])),
   (P (f_sort2, [P (f_delete, [V 23, V 11])]),
    P (f_delete, [V 23, P (f_sort2, [V 11])])),
   (P (f_dsort, [V 23]),
    P (f_sort2, [V 23])),
   (P (f_length,
        [P (f_cons,
             [V 0,
              P (f_cons,
                  [V 1,
                   P (f_cons,
                       [V 2,
                        P (f_cons,
                            [V 3,
                             P (f_cons,
                                 [V 4,
                                  P (f_cons, [V 5, V 6])])])])])])]),
    P (f_plus, [P (f_six, []), P (f_length, [V 6])])),
   (P (f_difference, [P (f_add1, [P (f_add1, [V 23])]), P (f_two, [])]),
    P (f_fix, [V 23])),
   (P (f_quotient,
        [P (f_plus, [V 23, P (f_plus, [V 23, V 24])]),
         P (f_two, [])]),
    P (f_plus, [V 23, P (f_quotient, [V 24, P (f_two, [])])])),
   (P (f_sigma, [P (f_zero, []), V 8]),
    P (f_quotient, [P (f_times, [V 8, P (f_add1, [V 8])]), P (f_two, [])])),
   (P (f_plus, [V 23, P (f_add1, [V 24])]),
    P (f_if,
        [P (f_numberp, [V 24]),
         P (f_add1, [P (f_plus, [V 23, V 24])]),
         P (f_add1, [V 23])])),
   (P (f_equal,
        [P (f_difference, [V 23, V 24]),
         P (f_difference, [V 25, V 24])]),
    P (f_if,
        [P (f_lt, [V 23, V 24]),
         P (f_not, [P (f_lt, [V 24, V 25])]),
         P (f_if,
             [P (f_lt, [V 25, V 24]),
              P (f_not, [P (f_lt, [V 24, V 23])]),
              P (f_equal, [P (f_fix, [V 23]), P (f_fix, [V 25])])])])),
   (P (f_meaning, [P (f_plus_tree, [P (f_delete, [V 23, V 24])]), V 0]),
    P (f_if,
        [P (f_member, [V 23, V 24]),
         P (f_difference,
             [P (f_meaning, [P (f_plus_tree, [V 24]), V 0]),
              P (f_meaning, [V 23, V 0])]),
         P (f_meaning, [P (f_plus_tree, [V 24]), V 0])])),
   (P (f_times, [V 23, P (f_add1, [V 24])]),
    P (f_if,
        [P (f_numberp, [V 24]),
         P (f_plus, [V 23, P (f_times, [V 23, V 24]), P (f_fix, [V 23])])])),
   (P (f_nth, [P (f_nil, []), V 8]),
    P (f_if, [P (f_zerop, [V 8]), P (f_nil, []), P (f_zero, [])])),
   (P (f_last, [P (f_append, [V 0, V 1])]),
    P (f_if,
        [P (f_listp, [V 1]),
         P (f_last, [V 1]),
         P (f_if,
             [P (f_listp, [V 0]),
              P (f_cons, [P (f_car, [P (f_last, [V 0])]), V 1]),
              V 1])])),
   (P (f_equal, [P (f_lt, [V 23, V 24]), V 25]),
    P (f_if,
        [P (f_lt, [V 23, V 24]),
         P (f_equal, [P (f_true, []), V 25]),
         P (f_equal, [P (f_false, []), V 25])])),
   (P (f_assignment, [V 23, P (f_append, [V 0, V 1])]),
    P (f_if,
        [P (f_assignedp, [V 23, V 0]),
         P (f_assignment, [V 23, V 0]),
         P (f_assignment, [V 23, V 1])])),
   (P (f_car, [P (f_gother, [V 23])]),
    P (f_if,
        [P (f_listp, [V 23]),
         P (f_car, [P (f_flatten, [V 23])]),
         P (f_zero, [])])),
   (P (f_flatten, [P (f_cdr, [P (f_gother, [V 23])])]),
    P (f_if,
        [P (f_listp, [V 23]),
         P (f_cdr, [P (f_flatten, [V 23])]),
         P (f_cons, [P (f_zero, []), P (f_nil, [])])])),
   (P (f_quotient, [P (f_times, [V 24, V 23]), V 24]),
    P (f_if, [P (f_zerop, [V 24]), P (f_zero, []), P (f_fix, [V 23])])),
   (P (f_get, [V 9, P (f_set, [V 8, V 21, V 12])]),
    P (f_if, [P (f_eqp, [V 9, V 8]), V 21, P (f_get, [V 9, V 12])]))]

(* The proposition is [goal] with these terms for its variables. *)
val substitution =
  [(23, P (f_f,
            [P (f_plus,
                 [P (f_plus, [V 0, V 1]),
                  P (f_plus, [V 2, P (f_zero, [])])])])),
   (24, P (f_f,
            [P (f_times,
                 [P (f_times, [V 0, V 1]),
                  P (f_plus, [V 2, V 3])])])),
   (25, P (f_f,
            [P (f_reverse,
                 [P (f_append,
                      [P (f_append, [V 0, V 1]),
                       P (f_nil, [])])])])),
   (20, P (f_equal,
            [P (f_plus, [V 0, V 1]),
             P (f_difference, [V 23, V 24])])),
   (22, P (f_lt,
            [P (f_remainder, [V 0, V 1]),
             P (f_member, [V 0, P (f_length, [V 1])])]))]

val goal =
  P (f_implies,
      [P (f_and,
           [P (f_implies, [V 23, V 24]),
            P (f_and,
                [P (f_implies, [V 24, V 25]),
                 P (f_and,
                     [P (f_implies, [V 25, V 20]),
                      P (f_implies, [V 20, V 22])])])]),
       P (f_implies, [V 23, V 22])])

(* A term to work on.  A symbol is one record, wherever it stands, with the
   rules for the terms that start with it, the last rule given first. *)
datatype term =
    Var of int
  | Prop of head * term list
withtype head = {name : int, rules : (term * term) list ref}

(* The record of the symbol name, made and added to heads if it is new. *)
fun get (heads, name) =
  let
    fun find [] =
          let val head : head = {name = name, rules = ref []}
          in heads := head :: !heads; head end
      | find ((head : head) :: rest) =
          if #name head = name then head else find rest
  in find (!heads) end

fun toTerm (_, V v) = Var v
  | toTerm (heads, P (name, args)) =
      Prop (get (heads, name), List.map (fn p => toTerm (heads, p)) args)

fun addRule heads (left, right) =
  case toTerm (heads, left) of
    Var _ => ()
  | left as Prop ({rules, ...}, _) =>
      rules := (left, toTerm (heads, right)) :: !rules

fun sameTerm (Var v, Var w) = v = w
  | sameTerm (Prop ({name = f, ...}, args), Prop ({name = g, ...}, others)) =
      f = g andalso sameTerms (args, others)
  | sameTerm _ = false

and sameTerms ([], []) = true
  | sameTerms (x :: xs, y :: ys) = sameTerm (x, y) andalso sameTerms (xs, ys)
  | sameTerms _ = false

fun getBinding (_ : int, []) = NONE
  | getBinding (v, (w, term) :: rest) =
      if v = w then SOME term else getBinding (v, rest)

fun applySubst subst term =
  case term of
    Var v => Option.getOpt (getBinding (v, subst), term)
  | Prop (head, args) => Prop (head, List.map (applySubst subst) args)

(* The bindings, added to subst, that make pattern equal to term; NONE when
   there are none. *)
fun unify (term, Var v, subst) =
      (case getBinding (v, subst) of
         SOME bound => if sameTerm (bound, term) then SOME subst else NONE
       | NONE => SOME ((v, term) :: subst))
  | unify (Var _, Prop _, _) = NONE
  | unify (Prop ({name = f, ...}, args), Prop ({name = g, ...}, patterns),
           subst) =
      if f = g then unifyList (args, patterns, subst) else NONE

and unifyList ([], [], subst) = SOME subst
  | unifyList (term :: terms, pattern :: patterns, subst) =
      (case unify (term, pattern, subst) of
         SOME subst => unifyList (terms, patterns, subst)
       | NONE => NONE)
  | unifyList _ = NONE

(* Rewrites the arguments of a term and then the term, by the first rule for
   its symbol that applies, until no rule applies. *)
fun rewrite (term as Var _) = term
  | rewrite (Prop (head as {rules, ...}, args)) =
      rewriteWith (Prop (head, List.map rewrite args), !rules)

and rewriteWith (term, []) = term
  | rewriteWith (term, (left, right) :: rest) =
      case unify (term, left, []) of
        SOME subst => rewrite (applySubst subst right)
      | NONE => rewriteWith (term, rest)

fun member (term, terms) = List.exists (fn t => sameTerm (term, t)) terms

(* Whether term is the constant name or one of terms. *)
fun holds (term, name, terms) =
  (case term of
     Prop ({name = f, ...}, _) => f = name
   | Var _ => false)
  orelse member (term, terms)

(* Whether a term is true, where the terms of one list are taken to be true
   and those of the other to be false. *)
fun isTautology (term, trueTerms, falseTerms) =
  if holds (term, f_true, trueTerms) then true
  else if holds (term, f_false, falseTerms) then false
  else
    case term of
      Prop ({name, ...}, [test, yes, no]) =>
        name = f_if
        andalso
          (if holds (test, f_true, trueTerms) then
             isTautology (yes, trueTerms, falseTerms)
           else if holds (test, f_false, falseTerms) then
             isTautology (no, trueTerms, falseTerms)
           else
             isTautology (yes, test :: trueTerms, falseTerms)
             andalso isTautology (no, trueTerms, test :: falseTerms))
    | _ => false

fun termSize (Var _) = 1
  | termSize (Prop (_, args)) =
      List.foldl (fn (t, sum) => termSize t + sum) 1 args

(* The size of the rewritten proposition, or ~1 when it is no tautology. *)
fun benchmark (goal, subst) =
  let val term = rewrite (applySubst subst goal)
  in if isTautology (term, [], []) then termSize term else ~1 end

val check = 27745

(* The rules are made once, as in the original. *)
fun main () =
  let
    val heads = ref []
    val () = List.app (addRule heads) rules
    val subst =
      List.map (fn (v, term) => (v, toTerm (heads, term))) substitution
    val goal = toTerm (heads, goal)
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark (goal, subst)
        in if result <> check then result else run (n - 1) end
  in run iterations end
