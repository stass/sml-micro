/*
 * Boyer's tautology checker, ported from the SML/NJ benchmark suite's
 * programs/boyer, after the Gabriel Lisp benchmarks.
 *
 * COPYRIGHT (c) 2024 The Fellowship of SML/NJ (https://smlnj.org)
 * All rights reserved.
 *
 * Copyright (c) 2024, Standard ML of New Jersey
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions are met:
 *
 * 1. Redistributions of source code must retain the above copyright notice, this
 * list of conditions and the following disclaimer.
 *
 * 2. Redistributions in binary form must reproduce the above copyright notice,
 * this list of conditions and the following disclaimer in the documentation
 * and/or other materials provided with the distribution.
 *
 * 3. Neither the name of the copyright holder nor the names of its
 * contributors may be used to endorse or promote products derived from
 * this software without specific prior written permission.
 *
 * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
 * AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
 * IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
 * DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
 * FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
 * DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
 * SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
 * CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
 * OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
 * OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 *
 * Usage: boyer [ITERATIONS]. Checks one proposition ITERATIONS times (default
 * 1), prints the check value 27745, or the first result that differs from it,
 * and exits 0 only when every run gave the check value: the number of symbols
 * and variables of the rewritten proposition.
 */

#include <errno.h>
#include <limits.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>

enum { CHECK = 27745 };

/* The function symbols, which the original names by strings. */
typedef enum {
	F_ADD1, F_AND, F_APPEND, F_ASSIGNEDP, F_ASSIGNMENT, F_ASSUME_FALSE,
	F_ASSUME_TRUE, F_BIG_PLUS, F_BOOLEAN, F_CAR, F_CDR, F_CODEGEN,
	F_COMPILE, F_CONS, F_COUNT_LIST, F_COUNTPS_, F_COUNTPS_LOOP, F_DELETE,
	F_DIFFERENCE, F_DIVIDES, F_DSORT, F_EQP, F_EQUAL, F_EVEN1, F_EXEC,
	F_EXP, F_F, F_FACT_, F_FACT_LOOP, F_FALSE, F_FALSIFY, F_FALSIFY1,
	F_FIX, F_FLATTEN, F_GCD, F_GE, F_GET, F_GOTHER, F_GREATEST_FACTOR,
	F_GT, F_IF, F_IFF, F_IMPLIES, F_INTERSECT, F_LAST, F_LE, F_LENGTH,
	F_LISTP, F_LT, F_MC_FLATTEN, F_MEANING, F_MEMBER, F_NIL, F_NLISTP,
	F_NORMALIZE, F_NOT, F_NTH, F_NUMBERP, F_ODD, F_ONE, F_OPTIMIZE, F_OR,
	F_PLUS, F_PLUS_FRINGE, F_PLUS_TREE, F_POWER_EVAL, F_POWER_REP, F_PRIME,
	F_PRIME1, F_PRIME_LIST, F_QUOTIENT, F_REMAINDER, F_REVERSE, F_REVERSE_,
	F_REVERSE_LOOP, F_SAMEFRINGE, F_SET, F_SIGMA, F_SIX, F_SORT2,
	F_SORT_LP, F_SUB1, F_TAUTOLOGY_CHECKER, F_TAUTOLOGYP, F_TIMES,
	F_TIMES_LIST, F_TRUE, F_TWO, F_VALUE, F_ZERO, F_ZEROP,
} symbol_t;

/*
 * A term as it is written: a symbol applied to the terms of args, which ends
 * in NULL, or a variable, whose args is NULL.
 */
typedef struct pattern {
	const struct pattern *const *args;
	int id;		/* the symbol or the variable */
} pattern_t;

#define V(v) &(const pattern_t){ NULL, v }
#define P(...) \
	&(const pattern_t){ (const pattern_t *const[]){ \
	    ARGS(__VA_ARGS__) NULL }, FIRST(__VA_ARGS__, 0) }
#define FIRST(symbol, ...) symbol
#define ARGS(symbol, ...) __VA_OPT__(__VA_ARGS__, )

/* The rewrite rules, each a term and what replaces it. */
static const struct {
	const pattern_t *left, *right;
} rules[] = {
	{ P(F_COMPILE, V(5)),
	  P(F_REVERSE, P(F_CODEGEN, P(F_OPTIMIZE, V(5)), P(F_NIL))) },
	{ P(F_EQP, V(23), V(24)),
	  P(F_EQUAL, P(F_FIX, V(23)), P(F_FIX, V(24))) },
	{ P(F_GT, V(23), V(24)),
	  P(F_LT, V(24), V(23)) },
	{ P(F_LE, V(23), V(24)),
	  P(F_GE, V(24), V(23)) },
	{ P(F_GE, V(23), V(24)),
	  P(F_LE, V(24), V(23)) },
	{ P(F_BOOLEAN, V(23)),
	  P(F_OR,
	    P(F_EQUAL, V(23), P(F_TRUE)),
	    P(F_EQUAL, V(23), P(F_FALSE))) },
	{ P(F_IFF, V(23), V(24)),
	  P(F_AND, P(F_IMPLIES, V(23), V(24)), P(F_IMPLIES, V(24), V(23))) },
	{ P(F_EVEN1, V(23)),
	  P(F_IF, P(F_ZEROP, V(23)), P(F_TRUE), P(F_ODD, P(F_SUB1, V(23)))) },
	{ P(F_COUNTPS_, V(11), V(15)),
	  P(F_COUNTPS_LOOP, V(11), V(15), P(F_ZERO)) },
	{ P(F_FACT_, V(8)),
	  P(F_FACT_LOOP, V(8), P(F_ONE)) },
	{ P(F_REVERSE_, V(23)),
	  P(F_REVERSE_LOOP, V(23), P(F_NIL)) },
	{ P(F_DIVIDES, V(23), V(24)),
	  P(F_ZEROP, P(F_REMAINDER, V(24), V(23))) },
	{ P(F_ASSUME_TRUE, V(21), V(0)),
	  P(F_CONS, P(F_CONS, V(21), P(F_TRUE)), V(0)) },
	{ P(F_ASSUME_FALSE, V(21), V(0)),
	  P(F_CONS, P(F_CONS, V(21), P(F_FALSE)), V(0)) },
	{ P(F_TAUTOLOGY_CHECKER, V(23)),
	  P(F_TAUTOLOGYP, P(F_NORMALIZE, V(23)), P(F_NIL)) },
	{ P(F_FALSIFY, V(23)),
	  P(F_FALSIFY1, P(F_NORMALIZE, V(23)), P(F_NIL)) },
	{ P(F_PRIME, V(23)),
	  P(F_AND,
	    P(F_NOT, P(F_ZEROP, V(23))),
	    P(F_NOT, P(F_EQUAL, V(23), P(F_ADD1, P(F_ZERO)))),
	    P(F_PRIME1, V(23), P(F_SUB1, V(23)))) },
	{ P(F_AND, V(15), V(16)),
	  P(F_IF, V(15), P(F_IF, V(16), P(F_TRUE), P(F_FALSE)), P(F_FALSE)) },
	{ P(F_OR, V(15), V(16)),
	  P(F_IF,
	    V(15),
	    P(F_TRUE),
	    P(F_IF, V(16), P(F_TRUE), P(F_FALSE)),
	    P(F_FALSE)) },
	{ P(F_NOT, V(15)),
	  P(F_IF, V(15), P(F_FALSE), P(F_TRUE)) },
	{ P(F_IMPLIES, V(15), V(16)),
	  P(F_IF, V(15), P(F_IF, V(16), P(F_TRUE), P(F_FALSE)), P(F_TRUE)) },
	{ P(F_FIX, V(23)),
	  P(F_IF, P(F_NUMBERP, V(23)), V(23), P(F_ZERO)) },
	{ P(F_IF, P(F_IF, V(0), V(1), V(2)), V(3), V(4)),
	  P(F_IF,
	    V(0),
	    P(F_IF, V(1), V(3), V(4)),
	    P(F_IF, V(2), V(3), V(4))) },
	{ P(F_ZEROP, V(23)),
	  P(F_OR,
	    P(F_EQUAL, V(23), P(F_ZERO)),
	    P(F_NOT, P(F_NUMBERP, V(23)))) },
	{ P(F_PLUS, P(F_PLUS, V(23), V(24)), V(25)),
	  P(F_PLUS, V(23), P(F_PLUS, V(24), V(25))) },
	{ P(F_EQUAL, P(F_PLUS, V(0), V(1)), P(F_ZERO)),
	  P(F_AND, P(F_ZEROP, V(0)), P(F_ZEROP, V(1))) },
	{ P(F_DIFFERENCE, V(23), V(23)),
	  P(F_ZERO) },
	{ P(F_EQUAL, P(F_PLUS, V(0), V(1)), P(F_PLUS, V(0), V(2))),
	  P(F_EQUAL, P(F_FIX, V(1)), P(F_FIX, V(2))) },
	{ P(F_EQUAL, P(F_ZERO), P(F_DIFFERENCE, V(23), V(24))),
	  P(F_NOT, P(F_GT, V(24), V(23))) },
	{ P(F_EQUAL, V(23), P(F_DIFFERENCE, V(23), V(24))),
	  P(F_AND,
	    P(F_NUMBERP, V(23)),
	    P(F_OR, P(F_EQUAL, V(23), P(F_ZERO)), P(F_ZEROP, V(24)))) },
	{ P(F_MEANING, P(F_PLUS_TREE, P(F_APPEND, V(23), V(24))), V(0)),
	  P(F_PLUS,
	    P(F_MEANING, P(F_PLUS_TREE, V(23)), V(0)),
	    P(F_MEANING, P(F_PLUS_TREE, V(24)), V(0))) },
	{ P(F_MEANING, P(F_PLUS_TREE, P(F_PLUS_FRINGE, V(23))), V(0)),
	  P(F_FIX, P(F_MEANING, V(23), V(0))) },
	{ P(F_APPEND, P(F_APPEND, V(23), V(24)), V(25)),
	  P(F_APPEND, V(23), P(F_APPEND, V(24), V(25))) },
	{ P(F_REVERSE, P(F_APPEND, V(0), V(1))),
	  P(F_APPEND, P(F_REVERSE, V(1)), P(F_REVERSE, V(0))) },
	{ P(F_TIMES, V(23), P(F_PLUS, V(24), V(25))),
	  P(F_PLUS, P(F_TIMES, V(23), V(24)), P(F_TIMES, V(23), V(25))) },
	{ P(F_TIMES, P(F_TIMES, V(23), V(24)), V(25)),
	  P(F_TIMES, V(23), P(F_TIMES, V(24), V(25))) },
	{ P(F_EQUAL, P(F_TIMES, V(23), V(24)), P(F_ZERO)),
	  P(F_OR, P(F_ZEROP, V(23)), P(F_ZEROP, V(24))) },
	{ P(F_EXEC, P(F_APPEND, V(23), V(24)), V(15), V(4)),
	  P(F_EXEC, V(24), P(F_EXEC, V(23), V(15), V(4)), V(4)) },
	{ P(F_MC_FLATTEN, V(23), V(24)),
	  P(F_APPEND, P(F_FLATTEN, V(23)), V(24)) },
	{ P(F_MEMBER, V(23), P(F_APPEND, V(0), V(1))),
	  P(F_OR, P(F_MEMBER, V(23), V(0)), P(F_MEMBER, V(23), V(1))) },
	{ P(F_MEMBER, V(23), P(F_REVERSE, V(24))),
	  P(F_MEMBER, V(23), V(24)) },
	{ P(F_LENGTH, P(F_REVERSE, V(23))),
	  P(F_LENGTH, V(23)) },
	{ P(F_MEMBER, V(0), P(F_INTERSECT, V(1), V(2))),
	  P(F_AND, P(F_MEMBER, V(0), V(1)), P(F_MEMBER, V(0), V(2))) },
	{ P(F_NTH, P(F_ZERO), V(8)),
	  P(F_ZERO) },
	{ P(F_EXP, V(8), P(F_PLUS, V(9), V(10))),
	  P(F_TIMES, P(F_EXP, V(8), V(9)), P(F_EXP, V(8), V(10))) },
	{ P(F_EXP, V(8), P(F_TIMES, V(9), V(10))),
	  P(F_EXP, P(F_EXP, V(8), V(9)), V(10)) },
	{ P(F_REVERSE_LOOP, V(23), V(24)),
	  P(F_APPEND, P(F_REVERSE, V(23)), V(24)) },
	{ P(F_REVERSE_LOOP, V(23), P(F_NIL)),
	  P(F_REVERSE, V(23)) },
	{ P(F_COUNT_LIST, V(25), P(F_SORT_LP, V(23), V(24))),
	  P(F_PLUS,
	    P(F_COUNT_LIST, V(25), V(23)),
	    P(F_COUNT_LIST, V(25), V(24))) },
	{ P(F_EQUAL, P(F_APPEND, V(0), V(1)), P(F_APPEND, V(0), V(2))),
	  P(F_EQUAL, V(1), V(2)) },
	{ P(F_PLUS,
	    P(F_REMAINDER, V(23), V(24)),
	    P(F_TIMES, V(24), P(F_QUOTIENT, V(23), V(24)))),
	  P(F_FIX, V(23)) },
	{ P(F_POWER_EVAL, P(F_BIG_PLUS, V(11), V(8), V(1)), V(1)),
	  P(F_PLUS, P(F_POWER_EVAL, V(11), V(1)), V(8)) },
	{ P(F_POWER_EVAL, P(F_BIG_PLUS, V(23), V(24), V(8), V(1)), V(1)),
	  P(F_PLUS,
	    V(8),
	    P(F_PLUS,
	      P(F_POWER_EVAL, V(23), V(1)),
	      P(F_POWER_EVAL, V(24), V(1)))) },
	{ P(F_REMAINDER, V(24), P(F_ONE)),
	  P(F_ZERO) },
	{ P(F_LT, P(F_REMAINDER, V(23), V(24)), V(24)),
	  P(F_NOT, P(F_ZEROP, V(24))) },
	{ P(F_REMAINDER, V(23), V(23)),
	  P(F_ZERO) },
	{ P(F_LT, P(F_QUOTIENT, V(8), V(9)), V(8)),
	  P(F_AND,
	    P(F_NOT, P(F_ZEROP, V(8))),
	    P(F_OR, P(F_ZEROP, V(9)), P(F_NOT, P(F_EQUAL, V(9), P(F_ONE))))) },
	{ P(F_LT, P(F_REMAINDER, V(23), V(24)), V(23)),
	  P(F_AND,
	    P(F_NOT, P(F_ZEROP, V(24))),
	    P(F_NOT, P(F_ZEROP, V(23))),
	    P(F_NOT, P(F_LT, V(23), V(24)))) },
	{ P(F_POWER_EVAL, P(F_POWER_REP, V(8), V(1)), V(1)),
	  P(F_FIX, V(8)) },
	{ P(F_POWER_EVAL,
	    P(F_BIG_PLUS,
	      P(F_POWER_REP, V(8), V(1)),
	      P(F_POWER_REP, V(9), V(1)),
	      P(F_ZERO),
	      V(1)),
	    V(1)),
	  P(F_PLUS, V(8), V(9)) },
	{ P(F_GCD, V(23), V(24)),
	  P(F_GCD, V(24), V(23)) },
	{ P(F_NTH, P(F_APPEND, V(0), V(1)), V(8)),
	  P(F_APPEND,
	    P(F_NTH, V(0), V(8)),
	    P(F_NTH, V(1), P(F_DIFFERENCE, V(8), P(F_LENGTH, V(0))))) },
	{ P(F_DIFFERENCE, P(F_PLUS, V(23), V(24)), V(23)),
	  P(F_FIX, V(24)) },
	{ P(F_DIFFERENCE, P(F_PLUS, V(24), V(23)), V(23)),
	  P(F_FIX, V(24)) },
	{ P(F_DIFFERENCE, P(F_PLUS, V(23), V(24)), P(F_PLUS, V(23), V(25))),
	  P(F_DIFFERENCE, V(24), V(25)) },
	{ P(F_TIMES, V(23), P(F_DIFFERENCE, V(2), V(22))),
	  P(F_DIFFERENCE, P(F_TIMES, V(2), V(23)), P(F_TIMES, V(22), V(23))) },
	{ P(F_REMAINDER, P(F_TIMES, V(23), V(25)), V(25)),
	  P(F_ZERO) },
	{ P(F_DIFFERENCE, P(F_PLUS, V(1), P(F_PLUS, V(0), V(2))), V(0)),
	  P(F_PLUS, V(1), V(2)) },
	{ P(F_DIFFERENCE, P(F_ADD1, P(F_PLUS, V(24), V(25))), V(25)),
	  P(F_ADD1, V(24)) },
	{ P(F_LT, P(F_PLUS, V(23), V(24)), P(F_PLUS, V(23), V(25))),
	  P(F_LT, V(24), V(25)) },
	{ P(F_LT, P(F_TIMES, V(23), V(25)), P(F_TIMES, V(24), V(25))),
	  P(F_AND, P(F_NOT, P(F_ZEROP, V(25))), P(F_LT, V(23), V(24))) },
	{ P(F_LT, V(24), P(F_PLUS, V(23), V(24))),
	  P(F_NOT, P(F_ZEROP, V(23))) },
	{ P(F_GCD, P(F_TIMES, V(23), V(25)), P(F_TIMES, V(24), V(25))),
	  P(F_TIMES, V(25), P(F_GCD, V(23), V(24))) },
	{ P(F_VALUE, P(F_NORMALIZE, V(23)), V(0)),
	  P(F_VALUE, V(23), V(0)) },
	{ P(F_EQUAL, P(F_FLATTEN, V(23)), P(F_CONS, V(24), P(F_NIL))),
	  P(F_AND, P(F_NLISTP, V(23)), P(F_EQUAL, V(23), V(24))) },
	{ P(F_LISTP, P(F_GOTHER, V(23))),
	  P(F_LISTP, V(23)) },
	{ P(F_SAMEFRINGE, V(23), V(24)),
	  P(F_EQUAL, P(F_FLATTEN, V(23)), P(F_FLATTEN, V(24))) },
	{ P(F_EQUAL, P(F_GREATEST_FACTOR, V(23), V(24)), P(F_ZERO)),
	  P(F_AND,
	    P(F_OR, P(F_ZEROP, V(24)), P(F_EQUAL, V(24), P(F_ONE))),
	    P(F_EQUAL, V(23), P(F_ZERO))) },
	{ P(F_EQUAL, P(F_GREATEST_FACTOR, V(23), V(24)), P(F_ONE)),
	  P(F_EQUAL, V(23), P(F_ONE)) },
	{ P(F_NUMBERP, P(F_GREATEST_FACTOR, V(23), V(24))),
	  P(F_NOT,
	    P(F_AND,
	      P(F_OR, P(F_ZEROP, V(24)), P(F_EQUAL, V(24), P(F_ONE))),
	      P(F_NOT, P(F_NUMBERP, V(23))))) },
	{ P(F_TIMES_LIST, P(F_APPEND, V(23), V(24))),
	  P(F_TIMES, P(F_TIMES_LIST, V(23)), P(F_TIMES_LIST, V(24))) },
	{ P(F_PRIME_LIST, P(F_APPEND, V(23), V(24))),
	  P(F_AND, P(F_PRIME_LIST, V(23)), P(F_PRIME_LIST, V(24))) },
	{ P(F_EQUAL, V(25), P(F_TIMES, V(22), V(25))),
	  P(F_AND,
	    P(F_NUMBERP, V(25)),
	    P(F_OR,
	      P(F_EQUAL, V(25), P(F_ZERO)),
	      P(F_EQUAL, V(22), P(F_ONE)))) },
	{ P(F_GE, V(23), V(24)),
	  P(F_NOT, P(F_LT, V(23), V(24))) },
	{ P(F_EQUAL, V(23), P(F_TIMES, V(23), V(24))),
	  P(F_OR,
	    P(F_EQUAL, V(23), P(F_ZERO)),
	    P(F_AND, P(F_NUMBERP, V(23)), P(F_EQUAL, V(24), P(F_ONE)))) },
	{ P(F_REMAINDER, P(F_TIMES, V(24), V(23)), V(24)),
	  P(F_ZERO) },
	{ P(F_EQUAL, P(F_TIMES, V(0), V(1)), P(F_ONE)),
	  P(F_AND,
	    P(F_NOT, P(F_EQUAL, V(0), P(F_ZERO))),
	    P(F_NOT, P(F_EQUAL, V(1), P(F_ZERO))),
	    P(F_NUMBERP, V(0)),
	    P(F_NUMBERP, V(1)),
	    P(F_EQUAL, P(F_SUB1, V(0)), P(F_ZERO)),
	    P(F_EQUAL, P(F_SUB1, V(1)), P(F_ZERO))) },
	{ P(F_LT, P(F_LENGTH, P(F_DELETE, V(23), V(11))), P(F_LENGTH, V(11))),
	  P(F_MEMBER, V(23), V(11)) },
	{ P(F_SORT2, P(F_DELETE, V(23), V(11))),
	  P(F_DELETE, V(23), P(F_SORT2, V(11))) },
	{ P(F_DSORT, V(23)),
	  P(F_SORT2, V(23)) },
	{ P(F_LENGTH,
	    P(F_CONS,
	      V(0),
	      P(F_CONS,
	        V(1),
	        P(F_CONS,
	          V(2),
	          P(F_CONS, V(3), P(F_CONS, V(4), P(F_CONS, V(5), V(6)))))))),
	  P(F_PLUS, P(F_SIX), P(F_LENGTH, V(6))) },
	{ P(F_DIFFERENCE, P(F_ADD1, P(F_ADD1, V(23))), P(F_TWO)),
	  P(F_FIX, V(23)) },
	{ P(F_QUOTIENT, P(F_PLUS, V(23), P(F_PLUS, V(23), V(24))), P(F_TWO)),
	  P(F_PLUS, V(23), P(F_QUOTIENT, V(24), P(F_TWO))) },
	{ P(F_SIGMA, P(F_ZERO), V(8)),
	  P(F_QUOTIENT, P(F_TIMES, V(8), P(F_ADD1, V(8))), P(F_TWO)) },
	{ P(F_PLUS, V(23), P(F_ADD1, V(24))),
	  P(F_IF,
	    P(F_NUMBERP, V(24)),
	    P(F_ADD1, P(F_PLUS, V(23), V(24))),
	    P(F_ADD1, V(23))) },
	{ P(F_EQUAL,
	    P(F_DIFFERENCE, V(23), V(24)),
	    P(F_DIFFERENCE, V(25), V(24))),
	  P(F_IF,
	    P(F_LT, V(23), V(24)),
	    P(F_NOT, P(F_LT, V(24), V(25))),
	    P(F_IF,
	      P(F_LT, V(25), V(24)),
	      P(F_NOT, P(F_LT, V(24), V(23))),
	      P(F_EQUAL, P(F_FIX, V(23)), P(F_FIX, V(25))))) },
	{ P(F_MEANING, P(F_PLUS_TREE, P(F_DELETE, V(23), V(24))), V(0)),
	  P(F_IF,
	    P(F_MEMBER, V(23), V(24)),
	    P(F_DIFFERENCE,
	      P(F_MEANING, P(F_PLUS_TREE, V(24)), V(0)),
	      P(F_MEANING, V(23), V(0))),
	    P(F_MEANING, P(F_PLUS_TREE, V(24)), V(0))) },
	{ P(F_TIMES, V(23), P(F_ADD1, V(24))),
	  P(F_IF,
	    P(F_NUMBERP, V(24)),
	    P(F_PLUS, V(23), P(F_TIMES, V(23), V(24)), P(F_FIX, V(23)))) },
	{ P(F_NTH, P(F_NIL), V(8)),
	  P(F_IF, P(F_ZEROP, V(8)), P(F_NIL), P(F_ZERO)) },
	{ P(F_LAST, P(F_APPEND, V(0), V(1))),
	  P(F_IF,
	    P(F_LISTP, V(1)),
	    P(F_LAST, V(1)),
	    P(F_IF,
	      P(F_LISTP, V(0)),
	      P(F_CONS, P(F_CAR, P(F_LAST, V(0))), V(1)),
	      V(1))) },
	{ P(F_EQUAL, P(F_LT, V(23), V(24)), V(25)),
	  P(F_IF,
	    P(F_LT, V(23), V(24)),
	    P(F_EQUAL, P(F_TRUE), V(25)),
	    P(F_EQUAL, P(F_FALSE), V(25))) },
	{ P(F_ASSIGNMENT, V(23), P(F_APPEND, V(0), V(1))),
	  P(F_IF,
	    P(F_ASSIGNEDP, V(23), V(0)),
	    P(F_ASSIGNMENT, V(23), V(0)),
	    P(F_ASSIGNMENT, V(23), V(1))) },
	{ P(F_CAR, P(F_GOTHER, V(23))),
	  P(F_IF,
	    P(F_LISTP, V(23)),
	    P(F_CAR, P(F_FLATTEN, V(23))),
	    P(F_ZERO)) },
	{ P(F_FLATTEN, P(F_CDR, P(F_GOTHER, V(23)))),
	  P(F_IF,
	    P(F_LISTP, V(23)),
	    P(F_CDR, P(F_FLATTEN, V(23))),
	    P(F_CONS, P(F_ZERO), P(F_NIL))) },
	{ P(F_QUOTIENT, P(F_TIMES, V(24), V(23)), V(24)),
	  P(F_IF, P(F_ZEROP, V(24)), P(F_ZERO), P(F_FIX, V(23))) },
	{ P(F_GET, V(9), P(F_SET, V(8), V(21), V(12))),
	  P(F_IF, P(F_EQP, V(9), V(8)), V(21), P(F_GET, V(9), V(12))) },
};

/* The proposition is goal_pattern with these terms for its variables. */
static const struct {
	int variable;
	const pattern_t *term;
} substitution[] = {
	{ 23,
	  P(F_F,
	    P(F_PLUS, P(F_PLUS, V(0), V(1)), P(F_PLUS, V(2), P(F_ZERO)))) },
	{ 24,
	  P(F_F, P(F_TIMES, P(F_TIMES, V(0), V(1)), P(F_PLUS, V(2), V(3)))) },
	{ 25,
	  P(F_F,
	    P(F_REVERSE, P(F_APPEND, P(F_APPEND, V(0), V(1)), P(F_NIL)))) },
	{ 20,
	  P(F_EQUAL, P(F_PLUS, V(0), V(1)), P(F_DIFFERENCE, V(23), V(24))) },
	{ 22,
	  P(F_LT,
	    P(F_REMAINDER, V(0), V(1)),
	    P(F_MEMBER, V(0), P(F_LENGTH, V(1)))) },
};

static const pattern_t *const goal_pattern =
    P(F_IMPLIES,
      P(F_AND,
        P(F_IMPLIES, V(23), V(24)),
        P(F_AND,
          P(F_IMPLIES, V(24), V(25)),
          P(F_AND, P(F_IMPLIES, V(25), V(20)), P(F_IMPLIES, V(20), V(22))))),
      P(F_IMPLIES, V(23), V(22)));

/*
 * Memory that is released together. Terms share their parts, so no term owns
 * another.
 */
typedef struct block {
	struct block *next;
	size_t used;
	_Alignas(max_align_t) unsigned char bytes[16384];
} block_t;

typedef struct {
	block_t *blocks;
} arena_t;

static void *
take(arena_t *arena, size_t size)
{
	block_t *block = arena->blocks;
	void *p;

	size = (size + _Alignof(max_align_t) - 1) & -_Alignof(max_align_t);
	if (block == NULL || sizeof(block->bytes) - block->used < size) {
		block = malloc(sizeof(*block));
		if (block == NULL)
			abort();
		block->next = arena->blocks;
		block->used = 0;
		arena->blocks = block;
	}
	p = block->bytes + block->used;
	block->used += size;
	return p;
}

static void
release(arena_t *arena)
{
	while (arena->blocks != NULL) {
		block_t *next = arena->blocks->next;

		free(arena->blocks);
		arena->blocks = next;
	}
}

typedef struct term term_t;

/* A rule to rewrite by; the next is one given before it. */
typedef struct rule {
	const term_t *left, *right;
	const struct rule *next;
} rule_t;

/* A symbol, with the rules for the terms that start with it. */
typedef struct head {
	symbol_t name;
	const rule_t *rules;
	struct head *next;
} head_t;

/* A term to work on: a variable where head is NULL. */
struct term {
	head_t *head;
	int variable;
	int count;
	const term_t *args[];
};

/* The terms bound to variables. */
typedef struct binding {
	int variable;
	const term_t *term;
	const struct binding *next;
} binding_t;

static term_t *
new_term(arena_t *arena, head_t *head, int count)
{
	term_t *term = take(arena, sizeof(*term) +
	    (size_t)count * sizeof(term->args[0]));

	term->head = head;
	term->variable = 0;
	term->count = count;
	return term;
}

/* The record of the symbol name, made and added to heads if it is new. */
static head_t *
get(arena_t *arena, head_t **heads, symbol_t name)
{
	head_t *head = *heads;

	for (; head != NULL; head = head->next) {
		if (head->name == name)
			return head;
	}
	head = take(arena, sizeof(*head));
	*head = (head_t){ .name = name, .next = *heads };
	*heads = head;
	return head;
}

static const term_t *
to_term(arena_t *arena, head_t **heads, const pattern_t *p)
{
	term_t *term;
	int count = 0;

	if (p->args == NULL) {
		term = new_term(arena, NULL, 0);
		term->variable = p->id;
		return term;
	}
	while (p->args[count] != NULL)
		count++;
	term = new_term(arena, get(arena, heads, (symbol_t)p->id), count);
	for (int i = 0; i < count; i++)
		term->args[i] = to_term(arena, heads, p->args[i]);
	return term;
}

static bool
same_term(const term_t *t, const term_t *u)
{
	if (t->head == NULL || u->head == NULL)
		return t->head == u->head && t->variable == u->variable;
	if (t->head->name != u->head->name || t->count != u->count)
		return false;
	for (int i = 0; i < t->count; i++) {
		if (!same_term(t->args[i], u->args[i]))
			return false;
	}
	return true;
}

/* The term bound to variable, or NULL. */
static const term_t *
get_binding(int variable, const binding_t *subst)
{
	for (; subst != NULL; subst = subst->next) {
		if (subst->variable == variable)
			return subst->term;
	}
	return NULL;
}

static const term_t *
apply_subst(arena_t *arena, const binding_t *subst, const term_t *term)
{
	term_t *result;

	if (term->head == NULL) {
		const term_t *bound = get_binding(term->variable, subst);

		return bound != NULL ? bound : term;
	}
	result = new_term(arena, term->head, term->count);
	for (int i = 0; i < term->count; i++)
		result->args[i] = apply_subst(arena, subst, term->args[i]);
	return result;
}

/*
 * Adds to subst the bindings that make pattern equal to term; false when
 * there are none.
 */
static bool
unify(arena_t *arena, const term_t *term, const term_t *pattern,
    const binding_t **subst)
{
	if (pattern->head == NULL) {
		const term_t *bound = get_binding(pattern->variable, *subst);
		binding_t *binding;

		if (bound != NULL)
			return same_term(bound, term);
		binding = take(arena, sizeof(*binding));
		*binding = (binding_t){ pattern->variable, term, *subst };
		*subst = binding;
		return true;
	}
	if (term->head == NULL || term->head->name != pattern->head->name ||
	    term->count != pattern->count)
		return false;
	for (int i = 0; i < term->count; i++) {
		if (!unify(arena, term->args[i], pattern->args[i], subst))
			return false;
	}
	return true;
}

/*
 * Rewrites the arguments of a term and then the term, by the first rule for
 * its symbol that applies, until no rule applies.
 */
static const term_t *
rewrite(arena_t *arena, const term_t *term)
{
	term_t *result;

	if (term->head == NULL)
		return term;
	result = new_term(arena, term->head, term->count);
	for (int i = 0; i < term->count; i++)
		result->args[i] = rewrite(arena, term->args[i]);
	for (const rule_t *r = term->head->rules; r != NULL; r = r->next) {
		const binding_t *subst = NULL;

		if (unify(arena, result, r->left, &subst))
			return rewrite(arena,
			    apply_subst(arena, subst, r->right));
	}
	return result;
}

/* Terms taken to be true, or to be false. */
typedef struct assumed {
	const term_t *term;
	const struct assumed *next;
} assumed_t;

/* Whether term is the constant name or one of terms. */
static bool
holds(const term_t *term, symbol_t name, const assumed_t *terms)
{
	if (term->head != NULL && term->head->name == name)
		return true;
	for (; terms != NULL; terms = terms->next) {
		if (same_term(term, terms->term))
			return true;
	}
	return false;
}

/* Whether a term is true under the assumptions. */
static bool
is_tautology(const term_t *term, const assumed_t *trues,
    const assumed_t *falses)
{
	const term_t *test, *yes, *no;

	if (holds(term, F_TRUE, trues))
		return true;
	if (holds(term, F_FALSE, falses))
		return false;
	if (term->head == NULL || term->count != 3 || term->head->name != F_IF)
		return false;
	test = term->args[0];
	yes = term->args[1];
	no = term->args[2];
	if (holds(test, F_TRUE, trues))
		return is_tautology(yes, trues, falses);
	if (holds(test, F_FALSE, falses))
		return is_tautology(no, trues, falses);
	return is_tautology(yes, &(assumed_t){ test, trues }, falses) &&
	    is_tautology(no, trues, &(assumed_t){ test, falses });
}

static int
term_size(const term_t *term)
{
	int size = 1;

	for (int i = 0; i < term->count; i++)
		size += term_size(term->args[i]);
	return size;
}

/* The size of the rewritten proposition, or -1 when it is no tautology. */
static int
benchmark(const term_t *goal, const binding_t *subst)
{
	arena_t arena = { NULL };
	const term_t *term = rewrite(&arena, apply_subst(&arena, subst, goal));
	int result = is_tautology(term, NULL, NULL) ? term_size(term) : -1;

	release(&arena);
	return result;
}

/* Makes the rules, once for all runs, as in the original. */
static void
add_rules(arena_t *arena, head_t **heads)
{
	for (size_t i = 0; i < sizeof(rules) / sizeof(rules[0]); i++) {
		const term_t *left = to_term(arena, heads, rules[i].left);
		rule_t *rule = take(arena, sizeof(*rule));

		*rule = (rule_t){
			.left = left, .next = left->head->rules,
			.right = to_term(arena, heads, rules[i].right),
		};
		left->head->rules = rule;
	}
}

/* The bindings of substitution, in its order. */
static const binding_t *
make_substitution(arena_t *arena, head_t **heads)
{
	const binding_t *subst = NULL;

	for (size_t i = sizeof(substitution) / sizeof(substitution[0]); i > 0;
	    i--) {
		binding_t *binding = take(arena, sizeof(*binding));

		*binding = (binding_t){
			.variable = substitution[i - 1].variable, .next = subst,
			.term = to_term(arena, heads, substitution[i - 1].term),
		};
		subst = binding;
	}
	return subst;
}

/*
 * The iteration count: the one argument, a decimal from 1 to INT_MAX, or
 * 1 without one; 0 for anything else, which main refuses.
 */
static int
count_argument(int argc, char *argv[])
{
	char *end;
	long n;

	if (argc == 1)
		return 1;
	if (argc != 2)
		return 0;
	errno = 0;
	n = strtol(argv[1], &end, 10);
	if (errno != 0 || end == argv[1] || *end != '\0' || n < 1 ||
	    n > INT_MAX)
		return 0;
	return (int)n;
}

int
main(int argc, char *argv[])
{
	int iterations = count_argument(argc, argv);
	int result = CHECK;
	arena_t arena = { NULL };
	head_t *heads = NULL;
	const binding_t *subst;
	const term_t *goal;

	if (iterations == 0) {
		fprintf(stderr, "usage: boyer [ITERATIONS]\n");
		return 2;
	}
	add_rules(&arena, &heads);
	subst = make_substitution(&arena, &heads);
	goal = to_term(&arena, &heads, goal_pattern);
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark(goal, subst);
	release(&arena);
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
