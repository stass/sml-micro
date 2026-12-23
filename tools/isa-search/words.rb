# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

module IsaSearch
  # What an instruction does, in words for the reader of a report, with the
  # letters of the slots of its operands A and B in place of %{a} and %{b}.
  # An opcode that is not here is told by its mnemonic and its slots.
  WORDS = {
    'LI' => 'load a constant into %{a}',
    'LIH' => 'load a constant into the high half of %{a}',
    'MOV' => 'copy %{b} to %{a}',
    'ADD' => 'add %{b} to %{a}, wrapping',
    'SUB' => 'subtract %{b} from %{a}, wrapping',
    'MUL' => 'multiply %{a} by %{b}, wrapping',
    'ADDO' => 'add %{b} to %{a}, checked',
    'SUBO' => 'subtract %{b} from %{a}, checked',
    'MULO' => 'multiply %{a} by %{b}, checked',
    'ADDOI' => 'set %{a} to %{b} plus a constant, checked',
    'AND' => 'and %{b} into %{a}',
    'OR' => 'or %{b} into %{a}',
    'XOR' => 'exclusive-or %{b} into %{a}',
    'SHL' => 'shift %{a} left by a constant',
    'SHR' => 'shift %{a} right by a constant, zeros in',
    'SAR' => 'shift %{a} right by a constant, signs in',
    'SHLV' => 'shift %{a} left by %{b}',
    'SHRV' => 'shift %{a} right by %{b}, zeros in',
    'SARV' => 'shift %{a} right by %{b}, signs in',
    'ZEXT' => 'clear the high bits of %{a}',
    'SEXT' => 'sign-extend the low bits of %{a}',
    'FITS' => 'check that %{a} fits a signed width',
    'FITU' => 'check that %{a} fits an unsigned width',
    'EQ' => 'set %{a} to whether %{a} equals %{b}',
    'LT' => 'set %{a} to whether %{a} is below %{b}',
    'LTU' => 'set %{a} to whether %{a} is below %{b}, unsigned',
    'JNZ' => 'branch if %{a} is not zero',
    'JEQ' => 'branch if %{a} equals %{b}',
    'JLT' => 'branch if %{a} is below %{b}',
    'JEQI' => 'branch if %{a} equals a constant',
    'JLTI' => 'branch if %{a} is below a constant',
    'JMP' => 'jump',
    'CALL' => 'call a function, its frame record at %{a}',
    'CALLC' => 'call a closure, its frame record and the closure at %{a}',
    'TAILCALL' => 'tail-call a function with %{a}',
    'TAILCALLC' => 'tail-call a closure with %{a}',
    'RET' => 'return %{a}',
    'TAG' => 'load the tag of the object %{b} into %{a}',
    'LDF' => 'load a field of the object %{b} into %{a}',
    'STF' => 'store %{a} in a field of the object %{b}',
    'LEN' => 'load the length of the array %{b} into %{a}',
    'LDE' => 'load into %{a} the element of the array and index in %{b}',
    'STE' => 'store %{a} to the element of the array and index in %{b}',
    'LDEW' => 'load into %{a} the one-word element of the array and index in %{b}',
    'STEW' => 'store %{a} to the one-word element of the array and index in %{b}',
    'ALLOC' => 'allocate an object from the slots at %{b}, its reference in %{a}',
    'FADD64' => 'add the 64-bit float %{b} to %{a}',
    'FSUB64' => 'subtract the 64-bit float %{b} from %{a}',
    'FMUL64' => 'multiply the 64-bit float %{a} by %{b}'
  }.freeze
end
