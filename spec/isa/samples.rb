# frozen_string_literal: true

require "strata"
require_relative "float_vectors"

# The programs of spec/isa that decoders are tested on: the program cases,
# and the refused programs, each a valid case with one edit, or two where
# the program shows two rules broken at one instruction or the first edit
# alone is admitted (an app's role). test_isa.rb asserts every refused
# program's complete refusal rows and its first refusal; tools/gen/
# vectors.rb writes every program, with the verdict its model derives, as a
# vector of the runtime's admission test.
module IsaSamples
  DIR = __dir__
  RULES = File.join(DIR, "isa.dl")
  CODE_UNIT = File.join(DIR, "code_unit.dl")
  OBJECT = File.join(DIR, "..", "layout", "object.dl")

  # The cases that state programs, each a file of cases/ except
  # float_vectors, which FloatVectors lays out (database). The other cases
  # add rows to the opcode table.
  PROGRAM_CASES = %w[
    add_constant added_field allocation alu branch_operands build calls checked classes closure_calls compare_branch division division_edges edges elements enter_first faults field_runs fields freeze golden indexed_addends
    jump_forward_after_jmp jump_own_length leave_unopened
    float_frame float_vectors immediates pair_edges pair_frame pairs refusals region_marks_full regions ret reversal shifts two wide_frame
    stated_elements widths window word_elements yield zero_view
  ].freeze

  # The cases whose programs name message descriptors: the runtime judges them
  # with a schema section, so their vectors are a list of their own.
  DESCRIPTOR_CASES = %w[messages deadlines timers replies].freeze

  # The cases whose programs have needs: the runtime judges them against the
  # kinds of the case, so their vectors are a list of their own too.
  DEVICE_CASES = %w[devices].freeze

  # The refused forms of a program of the case messages, whose functions are
  # numbered as in the case: the edits, by what each breaks.
  MESSAGE_SAMPLES = {
    send_message_past_frame: [[:recode, 0, "60 02 05 00 00"]],
    send_nine_past_frame: [[:recode, 0, "60 02 04 01 00"]],
    send_address_past_frame: [[:recode, 0, "60 04 04 00 00"]],
    send_no_slot_names_one: [[:recode, 11, "60 00 01 02 00"]],
    send_descriptor_unknown: [[:recode, 0, "60 02 04 05 00"]],
    service_past_frame: [[:recode, 5, "61 05 00 03 00"]],
    self_past_frame: [[:recode, 16, "64 04"]],
    whereis_past_frame: [[:recode, 18, "65 03 00"]],
    receive_origin_past_frame: [[:recode, 0, "62 01 00 00", 1]],
    receive_region_origin_past_frame: [[:recode, 4, "63 01 00 00", 1]],
    receive_descriptor_unknown: [[:recode, 0, "62 00 FF FF", 1]],
    receive_nine_past_frame: [[:recode, 0, "62 F5 01 00", 2]],
    receive_no_slot_past_frame: [[:recode, 0, "62 FE 02 00", 2]],
    receive_reservation_short: [[:recode, 0, "34 11 00", 3]]
  }.freeze

  # The refused forms of a program of the case deadlines, as those above.
  DEADLINE_SAMPLES = {
    due_instant_past_frame: [[:recode, 0, "67 05 04"]],
    due_duration_past_frame: [[:recode, 0, "67 04 05"]],
    receive_by_outcome_past_frame: [[:recode, 3, "66 02 00 00"]],
    receive_by_nine_past_frame: [[:recode, 0, "66 F4 01 00", 1]],
    receive_by_no_slot_past_frame: [[:recode, 4, "66 FD 02 00", 1]],
    sleep_instant_past_frame: [[:recode, 8, "6D FF", 1]],
    receive_by_descriptor_unknown: [[:recode, 3, "66 01 04 00"]],
    receive_by_reservation_short: [[:recode, 0, "34 11 00", 2]]
  }.freeze

  # The refused forms of a program of the case timers, as those above.
  TIMER_SAMPLES = {
    timer_request_past_frame: [[:recode, 0, "68 FE 00 02 00", 1]],
    timer_message_past_frame: [[:recode, 0, "68 03 05 03 00"]],
    timer_no_slot_names_one: [[:recode, 0, "68 FD 01 02 00", 1]],
    timer_descriptor_unknown: [[:recode, 0, "68 03 05 09 00"]],
    cancel_past_frame: [[:recode, 5, "69 06"]],
    watch_device_past_frame: [[:recode, 0, "6E 06 05 00 00", 2]],
    watch_message_past_frame: [[:recode, 0, "6E 03 05 03 00", 2]],
    watch_descriptor_unknown: [[:recode, 0, "6E 03 05 09 00", 2]]
  }.freeze

  # The refused forms of a program of the case replies, as those above.
  REPLY_SAMPLES = {
    expect_past_frame: [[:recode, 0, "6B 03"]],
    reply_address_past_frame: [[:recode, 0, "6C FE 00 02 00", 1]],
    reply_message_past_frame: [[:recode, 2, "6C 02 05 03 00"]],
    reply_no_slot_names_one: [[:recode, 0, "6C FD 01 02 00", 1]],
    reply_descriptor_unknown: [[:recode, 2, "6C 02 05 09 00"]]
  }.freeze

  # The refused forms of a program of the case devices, as those above.
  DEVICE_SAMPLES = {
    device_argument_past_frame: [[:recode, 0, "6A 06 00 00 00 00"]],
    device_arguments_past_frame: [[:recode, 6, "6A 04 05 01 00 00"]],
    device_results_past_frame: [[:recode, 12, "6A 05 01 01 00 01"]],
    device_word_past_frame: [[:recode, 6, "6A 03 06 01 00 00"]],
    device_no_slot_names_one: [[:recode, 18, "6A 01 01 01 00 02"]],
    device_need_unknown: [[:recode, 6, "6A 03 05 04 00 00"]],
    device_need_unknown_by_high_byte: [[:recode, 6, "6A 03 05 01 01 00"]],
    device_operation_unknown: [[:recode, 6, "6A 03 05 01 00 06"]],
    device_operation_of_other_form: [[:recode, 6, "6A 03 05 01 00 03"]],
    device_operation_of_another_kind: [[:recode, 6, "6A 03 05 00 00 01"]],
    device_cut: [[:cut, 23]],
    device_last: [[:cut, 24]]
  }.freeze

  # The refused forms of a program of the case devices that makes scoped calls, as those
  # above.
  SCOPED_CALL_SAMPLES = {
    scope_past_frame: [[:recode, 17, "25 03 00 03 00 04"]],
    scope_device_past_frame: [[:recode, 0, "25 02 07 01 00 03"]],
    scope_need_unknown: [[:recode, 0, "25 02 00 04 00 03"]],
    scope_operation_unknown: [[:recode, 0, "25 02 00 01 00 06"]],
    scope_of_a_call: [[:recode, 0, "25 02 00 01 00 01"]],
    call_of_a_take: [[:recode, 30, "6A 01 00 03 00 03"]],
    call_of_a_fill: [[:recode, 30, "6A 01 00 03 00 05"]],
    scope_result_past_frame: [[:recode, 25, "26 06 03 00 04"]],
    close_of_a_call: [[:recode, 8, "26 02 01 00 01"]],
    close_of_another_form: [[:recode, 8, "26 02 01 00 04"]],
    scope_of_a_fill_alone: [[:recode, 0, "25 02 00 01 00 05"]],
    close_of_a_fill_alone: [[:recode, 8, "26 02 01 00 05"]],
    close_of_another_need: [[:recode, 8, "26 02 03 00 03"]],
    close_at_another_slot: [[:recode, 8, "26 01 01 00 03"]],
    callback_at_another_slot: [[:recode, 6, "23 01"]],
    scope_without_callback: [[:recode, 6, "0A 0A"]],
    scope_not_closed: [[:recode, 25, "00 00 00 00 00"]],
    close_alone: [[:recode, 0, "00 00 00 00 00 00"]],
    branch_to_callback: [[:recode, 13, "05 02 F9 FF"]],
    branch_to_closing: [[:recode, 13, "05 02 FB FF"]],
    scope_opened_last: [[:cut, 23]],
    scope_called_last: [[:cut, 25]],
    scope_closed_last: [[:cut, 30]]
  }.freeze

  # The refused forms of a program of the case branch_operands, one program
  # for each row that branches: the row, by the rule and the operand that each form
  # breaks. In each program the row stands at 0, a JLTI r0,255,+5 at 5, an
  # ADDOI at 10 and a HALT at 15, in a frame of two slots. A row is its opcode
  # and its B operand, a slot or a constant.
  BRANCH_SAMPLES = { jeq: %w[B0 01], jlt: %w[B1 01], jeqi: %w[B2 0F], jlti: %w[B3 0F] }.flat_map do |row, (op, b)|
    { cut_in_branch: [[:cut, 4]],
      branch_last: [[:recode, 0, "#{op} 00 #{b} 00 00"], [:cut, 5]],
      a_past_frame: [[:recode, 0, "#{op} 02 #{b} 0A 00"]],
      into_operands: [[:recode, 0, "#{op} 00 #{b} 06 00"]],
      into_unit: [[:recode, 0, "#{op} 00 #{b} 0D 00"]],
      **(%i[jeq jlt].include?(row) ? { b_past_frame: [[:recode, 0, "#{op} 00 02 0A 00"]] } : {}) }
      .map { |form, steps| [:"#{row}_#{form}", ["branch_operands", :"admit_#{row}", steps]] }
  end.to_h.freeze

  # A refused program by name: [case file, program, steps]. A step puts other
  # bytes in place of the code fact, one instruction, at a byte of a function
  # ([:recode, at, "bytes in hex"] in function 0, or [:recode, at, bytes, fn]),
  # ends function 0 before a byte ([:cut, at]), changes function 0's last slot
  # ([:reslot, last_slot]) or the program's role ([:rerole, role]), or states
  # more facts ([:text, facts]).
  SAMPLES = {
    **BRANCH_SAMPLES,
    # The addition of a constant in the first of those programs: a result and a
    # source past the frame, the code ending before the constant and after it;
    # and the first
    # number of the family that no row has.
    addoi_a_past_frame: ["branch_operands", :admit_jeq, [[:recode, 10, "B4 02 00 FF FF"]]],
    addoi_b_past_frame: ["branch_operands", :admit_jeq, [[:recode, 10, "B4 01 02 FF FF"]]],
    addoi_cut: ["branch_operands", :admit_jeq, [[:cut, 13]]],
    addoi_last: ["branch_operands", :admit_jeq, [[:cut, 15]]],
    compare_branch_undefined: ["branch_operands", :admit_jeq, [[:recode, 15, "B5"]]],
    # Each operand of the builder rows past its bound: BUILDR's string is
    # neither bytes nor bits; BUILD counts in a slot past the frame; PUT
    # writes 33 bits of one slot and PUT64 65 of a pair; PUT64's pair and
    # SEAL's view each end one slot past the frame.
    build_no_string: ["build", :build, [[:recode, 4, "51 00 02"]]],
    build_count_past_frame: ["build", :build, [[:recode, 0, "50 04 00", 1]]],
    build_put_33_bits: ["build", :build, [[:recode, 0, "52 00 20", 1]]],
    build_put_65_bits: ["build", :build, [[:recode, 0, "53 02 40", 1]]],
    build_pair_past_frame: ["build", :build, [[:recode, 0, "53 03 3F", 1]]],
    build_view_past_frame: ["build", :build, [[:recode, 6, "54 02", 1]]],
    # The writer's pair one slot past the frame, for each row that names one;
    # the count of BUILDW past it; and its edge, into the middle of an
    # instruction and past the function.
    build_writer_past_frame: ["build", :build, [[:recode, 0, "57 01 04 0C 00", 4]]],
    build_truncate_past_frame: ["build", :build, [[:recode, 12, "58 00 04", 4]]],
    build_append_past_frame: ["build", :build, [[:recode, 0, "57 05 03 0C 00", 4]]],
    build_refusal_inside: ["build", :build, [[:recode, 0, "57 01 03 01 00", 4]]],
    build_refusal_outside: ["build", :build, [[:recode, 0, "57 01 03 12 00", 4]]],
    # The view of PUTV and the count of PUTZ each one slot past the frame.
    build_copy_past_frame: ["build", :build, [[:recode, 0, "55 04", 3]]],
    build_zeros_past_frame: ["build", :build, [[:recode, 2, "56 06", 3]]],
    # Cut after byte 20, inside the JNZ: truncated before its trailing unit.
    golden_cut_20: ["golden", :golden, [[:cut, 20]]],
    # Without its HALT the golden program falls through after JNZ.
    golden_cut_22: ["golden", :golden, [[:cut, 22]]],
    # JNZ at 18: delta -9 lands on 9, inside LI r2,1.
    golden_into_li: ["golden", :golden, [[:recode, 18, "05 00 F7 FF"]]],
    # Delta +6 gives 24, just past the last instruction, which is no start.
    golden_past_end: ["golden", :golden, [[:recode, 18, "05 00 06 00"]]],
    golden_app: ["golden", :golden, [[:rerole, :app]]],
    # LI r2 and SUB r0,r2 name slot 2 in a frame whose last slot is 1.
    golden_last_slot_1: ["golden", :golden, [[:reslot, 1]]],
    # 0x2F is in the range of the calls but not in the table (in place of
    # NOP).
    alu_undefined: ["alu", :alu, [[:recode, 27, "2F"]]],
    # SHR r1,32 in place of SHR r1,31.
    immediates_shr_32: ["immediates", :immediates, [[:recode, 10, "0E 01 20"]]],
    # Each immediate one above the top of its range, and SEXT and ZEXT from 0 bits, below the
    # bottom of theirs.
    # Each byte reversal by 1 byte, below the bottom of its range, and by one
    # byte more than its A holds, above the top.
    reversal_rev_1: ["reversal", :reversal, [[:recode, 31, "DE 00 01"]]],
    reversal_rev_5: ["reversal", :reversal, [[:recode, 31, "DE 00 05"]]],
    reversal_rev64_1: ["reversal", :reversal, [[:recode, 40, "DF 03 01"]]],
    reversal_rev64_9: ["reversal", :reversal, [[:recode, 40, "DF 03 09"]]],
    shifts_shl_32: ["shifts", :shifts, [[:recode, 17, "1B 02 20"]]],
    shifts_sar_32: ["shifts", :shifts, [[:recode, 29, "1C 04 20"]]],
    widths_sext_32: ["widths", :widths, [[:recode, 22, "C2 02 20"]]],
    widths_zext_32: ["widths", :widths, [[:recode, 69, "C3 07 20"]]],
    widths_fits_32: ["widths", :widths, [[:recode, 39, "C4 04 20", 1]]],
    widths_fitu_32: ["widths", :widths, [[:recode, 61, "C5 06 20", 1]]],
    widths_sext_0: ["widths", :widths, [[:recode, 4, "C2 00 00"]]],
    widths_zext_0: ["widths", :widths, [[:recode, 58, "C3 06 00"]]],
    # FAULT 0 and FAULT 12 name no language fault, below and above the numbers
    # 1 to 11 of spec/isa's faults, and FAULT 19 in place of the FAULT 3.
    faults_fault_0: ["faults", :faults, [[:recode, 4, "70 00"]]],
    faults_fault_12: ["faults", :faults, [[:recode, 4, "70 0C"]]],
    faults_fault_19: ["faults", :faults, [[:recode, 4, "70 13"]]],
    # The 64-bit immediates one above the top of their range, 63: SHL64 r10,64
    # in pair_shift_cross and FITU64 r12,64 in pair_fits.
    pairs_shl64_64: ["pairs", :pairs, [[:recode, 53, "D3 0A 40", 2]]],
    pairs_fitu64_64: ["pairs", :pairs, [[:recode, 77, "DD 0C 40", 6]]],
    # A pair leaves the frame. In pair_frame, whose last slot is 255, ADD64
    # r255,r252 (a pair that starts at 255), LTU64 r255,r254 (a comparison
    # whose A is the last slot: it writes one slot and reads two), LTU64
    # r252,r255 (B's pair) and FITU64 r255,33 (a fit's pair). In pairs, ADDO64
    # r0,r2 in a frame whose last slot is 2, and FITS64 r0,32 in one whose
    # last slot is 0.
    pair_frame_add_255: ["pair_frame", :pair_frame, [[:recode, 12, "C7 FF FC"]]],
    pair_frame_compare_255: ["pair_frame", :pair_frame, [[:recode, 15, "DB FF FE"]]],
    pair_frame_b_255: ["pair_frame", :pair_frame, [[:recode, 15, "DB FC FF"]]],
    pair_frame_fit_255: ["pair_frame", :pair_frame, [[:recode, 18, "DD FF 21"]]],
    pairs_b_in_last_slot: ["pairs", :pairs, [[:reslot, 2, 8]]],
    pairs_fit_in_last_slot: ["pairs", :pairs, [[:reslot, 0, 28]]],
    float_frame_add_255: ["float_frame", :float_frame, [[:recode, 0, "88 FF FC"]]],
    float_frame_b_255: ["float_frame", :float_frame, [[:recode, 0, "88 FE FF"]]],
    float_frame_compare_255: ["float_frame", :float_frame, [[:recode, 3, "8E FF FE"]]],
    float_frame_sqrt_255: ["float_frame", :float_frame, [[:recode, 6, "8C FF FC"]]],
    float_frame_widen_255: ["float_frame", :float_frame, [[:recode, 12, "93 FF FF"]]],
    float_frame_narrow_255: ["float_frame", :float_frame, [[:recode, 15, "94 FF FF"]]],
    float_frame_to_pair_255: ["float_frame", :float_frame, [[:recode, 18, "A3 FF FF"]]],
    float_frame_from_pair_255: ["float_frame", :float_frame, [[:recode, 21, "9E FF FF"]]],
    float_frame_integral_255: ["float_frame", :float_frame, [[:recode, 24, "AF FF FC"]]],
    float_frame_integral_b_255: ["float_frame", :float_frame, [[:recode, 24, "AF FE FF"]]],
    # On the program ret: RET r15,14 in function 2, whose last slot is 15, a
    # count one above its top whose span from A would also leave the frame
    # (only the count is judged); RET r16,16 in function 3; RET
    # r4,13 in function 2, whose thirteenth word is slot 16; RET r1,0, whose A
    # names no slot.
    ret_count_14: ["ret", :ret, [[:recode, 4, "22 0F 0E", 2]]],
    ret_count_16: ["ret", :ret, [[:recode, 4, "22 10 10", 3]]],
    ret_span_past_frame: ["ret", :ret, [[:recode, 4, "22 04 0D", 2]]],
    ret_a_without_count: ["ret", :ret, [[:recode, 0, "22 01 00", 1]]],
    # A CALL and a TAILCALL whose function ID names no function (9 and 0xFFFF;
    # calls has nine); a CALL whose record slot is past the frame and whose ID
    # is past the functions, refused by slot_out_of_frame first; function 0
    # cut after its CALL, which then falls off the end; TAILCALL r2,14 (its
    # count above 13) and TAILCALL r2,0 (A names no slot).
    calls_call_id_9: ["calls", :calls, [[:recode, 8, "20 02 09 00"]]],
    calls_tail_id_ffff: ["calls", :calls, [[:recode, 8, "21 02 02 FF FF", 3]]],
    calls_slot_and_id: ["calls", :calls, [[:recode, 8, "20 08 09 00"]]],
    calls_call_last: ["calls", :calls, [[:cut, 12]]],
    calls_tail_count_14: ["calls", :calls, [[:recode, 8, "21 02 0E 01 00", 3]]],
    calls_tail_a_without_count: ["calls", :calls, [[:recode, 8, "21 02 00 01 00", 3]]],
    # Every refusal of a function comes before every refusal of a class. RET
    # 1,0 in function 0 of classes.
    classes_code_refused: ["classes", :classes, [[:recode, 0, "22 01 00"]]],
    # SHR r2,32 in a frame whose last slot is 1.
    immediates_shr_32_slot_2: ["immediates", :immediates, [[:recode, 10, "0E 02 20"]]],
    # Starts are one sequential pass, not cut at terminators: as an app the
    # program is admitted, and an unreachable HALT after its JMP is decoded
    # and refused.
    jmps_app: ["jump_forward_after_jmp", :jmps, [[:rerole, :app]]],
    jmps_app_halt: ["jump_forward_after_jmp", :jmps,
                    [[:rerole, :app], [:text, "code(prog: :jmps, fn: 0, at: 6, size: 2, value: 0x0700)."]]],
    # Function 1's JMP lands on PC 4, a start of function 0 only.
    two_into_function_0: ["two", :two, [[:recode, 3, "06 FB FF", 1]]],
    # Function 0 ending in HALT: function 1 is refused.
    g3_halt: ["refusals", :g3, [[:text, "code(prog: :g3, fn: 0, at: 1, size: 2, value: 0x0700)."]]],
    # HALT r16 in a frame of 16 slots, in an app: slot_out_of_frame and
    # test_only_in_app.
    halt_r16_15_app: ["refusals", :halt_r16_15, [[:rerole, :app]]],
    # ENTER r1 in a frame whose last slot is 0: the slot its limit is read
    # from lies outside the frame.
    enter_r1: ["enter_first", :enter_first, [[:recode, 0, "09 01"]]],
    # The golden program without its HALT and with the JNZ delta -9: at PC 18
    # branch_target_not_start and runs_off_end.
    golden_cut_22_into_li: ["golden", :golden, [[:recode, 18, "05 00 F7 FF"], [:cut, 22]]],
    # The object family. STF names the constructor shape 4: a kind no store
    # accepts.
    fields_store_constructor: ["fields", :fields, [[:recode, 9, "32 00 01 04 00 00"]]],
    # LDF and STF name the loan descriptor, a built-in shape of no kind.
    fields_load_loan_descriptor: ["fields", :fields, [[:recode, 3, "31 00 01 02 00 01"]]],
    fields_store_loan_descriptor: ["fields", :fields, [[:recode, 9, "32 00 01 02 00 00"]]],
    # LDF names the array shape 7: a field row accepts no element kind.
    fields_load_array: ["fields", :fields, [[:recode, 3, "31 00 01 07 00 01"]]],
    # LEN names the byte string, and shape 10, past the table.
    fields_length_byte_string: ["fields", :fields, [[:recode, 15, "33 00 01 00 00"]]],
    fields_length_past_table: ["fields", :fields, [[:recode, 15, "33 00 01 0A 00"]]],
    # LDF of word 2 of the constructor of two words.
    fields_load_past_payload: ["fields", :fields, [[:recode, 3, "31 00 01 04 00 02"]]],
    # LDF of word 255: the index plus one word is 2^8, which an 8-bit sum
    # wraps to 0, inside every payload.
    fields_load_index_255: ["fields", :fields, [[:recode, 3, "31 00 01 04 00 FF"]]],
    # STF at word 1 of the cell of one word, and at word 0 of the cell of none.
    fields_store_index_1: ["fields", :fields, [[:recode, 9, "32 00 01 05 00 01"]]],
    fields_store_empty_cell: ["fields", :fields, [[:recode, 9, "32 00 01 06 00 00"]]],
    # The code ends after LDF's shape ID, before its word index.
    fields_cut_in_field: ["fields", :fields, [[:cut, 8]]],
    allocation_array: ["allocation", :allocation, [[:recode, 3, "35 00 01 07 00"]]],
    allocation_payload_past_frame: ["allocation", :allocation, [[:recode, 3, "35 00 03 04 00"]]],
    allocation_short_reserve: ["allocation", :allocation, [[:recode, 0, "34 05 00"]]],
    allocation_unreserved: ["allocation", :allocation, [[:recode, 0, "34 00 00"]]],
    allocation_zero_payload_b: ["allocation", :allocation, [[:recode, 13, "35 00 01 06 00"]]],
    computed_allocation_bitmap: ["allocation", :computed_allocation, [[:recode, 0, "36 00 00 05 00"]]],
    computed_allocation_past_frame: ["allocation", :computed_allocation, [[:recode, 0, "36 00 01 04 00"]]],
    region_allocation_bitmap: ["allocation", :region_allocation, [[:recode, 3, "37 00 00 05 00"]]],
    region_allocation_past_frame: ["allocation", :region_allocation, [[:recode, 3, "37 00 01 04 00"]]],
    region_creation_array: ["allocation", :region_creation, [[:recode, 3, "3B 02 03 04 00"]]],
    region_creation_past_frame: ["allocation", :region_creation, [[:recode, 3, "3B 02 04 05 00"]]],
    region_creation_checked_bitmap: ["allocation", :region_creation, [[:recode, 8, "3C 00 00 05 00"]]],
    computed_allocation_packed_past_frame: ["allocation", :computed_allocation, [[:recode, 10, "36 03 03 07 00"]]],
    # An element row naming the bit string shape, a cell, and a store naming
    # the vector; an element one slot past the frame, an index past it, a
    # nonzero A for an element of no slot, and a value past the frame at a
    # slot above 15.
    elements_bit_string: ["elements", :elements, [[:recode, 0, "38 03 04 01 00 05"]]],
    elements_cell: ["elements", :elements, [[:recode, 0, "38 03 04 08 00 05"]]],
    elements_cell_index_past_frame: ["elements", :elements, [[:recode, 0, "38 03 04 08 00 06"]]],
    elements_store_vector: ["elements", :elements, [[:recode, 6, "39 03 04 05 00 05"]]],
    elements_value_past_frame: ["elements", :elements, [[:recode, 0, "38 04 04 04 00 05"]]],
    elements_reference_past_frame: ["elements", :elements, [[:recode, 0, "38 03 06 04 00 05"]]],
    elements_index_past_frame: ["elements", :elements, [[:recode, 0, "38 03 04 04 00 06"]]],
    elements_zero_slot_a: ["elements", :elements, [[:recode, 30, "38 01 04 07 00 05"]]],
    word_elements_packed: ["word_elements", :word_elements, [[:recode, 0, "3D 03 00 06 00 05"]]],
    word_elements_packed_vector: ["word_elements", :word_elements, [[:recode, 0, "3D 03 00 07 00 05"]]],
    word_elements_pair: ["word_elements", :word_elements, [[:recode, 0, "3D 03 00 08 00 05"]]],
    word_elements_cell: ["word_elements", :word_elements, [[:recode, 0, "3D 03 00 09 00 05"]]],
    word_elements_store_vector: ["word_elements", :word_elements, [[:recode, 12, "3E 03 00 05 00 05"]]],
    word_elements_store_packed: ["word_elements", :word_elements, [[:recode, 12, "3E 03 00 06 00 05"]]],
    word_elements_index_past_frame: ["word_elements", :word_elements, [[:recode, 0, "3D 03 00 04 00 06"]]],
    word_elements_store_index_past_frame: ["word_elements", :word_elements, [[:recode, 12, "3E 03 00 04 00 06"]]],
    word_elements_value_past_frame: ["word_elements", :word_elements, [[:recode, 0, "3D 06 00 04 00 05"]]],
    # The code ends between the shape of the last store and its index.
    word_elements_cut_before_index: ["word_elements", :word_elements, [[:cut, 17]]],
    # The rows of two and three fields: a run that leaves its shape's payload,
    # slots past the frame, and a shape of a kind the row does not accept.
    field_runs_load_pair_past_payload: ["field_runs", :field_runs, [[:recode, 0, "E4 04 00 04 00 02"]]],
    field_runs_load_pair_index_255: ["field_runs", :field_runs, [[:recode, 0, "E4 04 00 04 00 FF"]]],
    field_runs_load_triple_past_payload: ["field_runs", :field_runs, [[:recode, 6, "E6 03 00 05 00 01"]]],
    field_runs_load_triple_of_two: ["field_runs", :field_runs, [[:recode, 6, "E6 03 00 07 00 00"]]],
    field_runs_load_pair_past_frame: ["field_runs", :field_runs, [[:recode, 0, "E4 05 00 04 00 01"]]],
    field_runs_load_triple_past_frame: ["field_runs", :field_runs, [[:recode, 6, "E6 04 00 05 00 00"]]],
    field_runs_load_pair_array: ["field_runs", :field_runs, [[:recode, 0, "E4 04 00 08 00 00"]]],
    field_runs_load_triple_loan: ["field_runs", :field_runs, [[:recode, 6, "E6 03 00 02 00 00"]]],
    field_runs_store_pair_past_payload: ["field_runs", :field_runs, [[:recode, 12, "E5 04 00 07 00 01"]]],
    field_runs_store_triple_past_payload: ["field_runs", :field_runs, [[:recode, 18, "E7 03 00 05 00 01"]]],
    field_runs_store_pair_past_frame: ["field_runs", :field_runs, [[:recode, 12, "E5 05 00 07 00 00"]]],
    field_runs_store_triple_past_frame: ["field_runs", :field_runs, [[:recode, 18, "E7 04 00 05 00 00"]]],
    field_runs_store_pair_constructor: ["field_runs", :field_runs, [[:recode, 12, "E5 04 00 04 00 00"]]],
    field_runs_store_triple_closure: ["field_runs", :field_runs, [[:recode, 18, "E7 03 00 06 00 00"]]],
    # An index and a constant: a shape of another element or of a kind that no
    # store takes, slots past the frame, and the code's end before the constant.
    indexed_addends_of_bytes: ["indexed_addends", :indexed_addends, [[:recode, 0, "E8 05 00 06 00 03 00"]]],
    indexed_addends_signed_of_words: ["indexed_addends", :indexed_addends, [[:recode, 7, "E9 01 01 07 00 05 FF"]]],
    indexed_addends_store_vector: ["indexed_addends", :indexed_addends, [[:recode, 14, "EA 04 00 05 00 03 7F"]]],
    indexed_addends_index_past_frame: ["indexed_addends", :indexed_addends, [[:recode, 0, "E8 05 00 04 00 06 00"]]],
    indexed_addends_result_past_frame: ["indexed_addends", :indexed_addends, [[:recode, 7, "E9 06 01 05 00 05 FF"]]],
    indexed_addends_byte_index_past_frame: ["indexed_addends", :indexed_addends, [[:recode, 21, "EB 05 02 06 80"]]],
    indexed_addends_byte_owner_past_frame: ["indexed_addends", :indexed_addends, [[:recode, 21, "EB 05 06 05 80"]]],
    indexed_addends_cut_before_constant: ["indexed_addends", :indexed_addends, [[:cut, 20]]],
    # The constant added to a field: a word past its shape's payload, a slot past
    # the frame, a shape of a kind that no store takes, and the code's end before
    # the constant.
    added_field_past_payload: ["added_field", :added_field, [[:recode, 7, "3F 02 03 05 00 01 FF"]]],
    added_field_index_255: ["added_field", :added_field, [[:recode, 0, "3F 03 00 04 00 FF 01"]]],
    added_field_sum_past_frame: ["added_field", :added_field, [[:recode, 0, "3F 04 00 04 00 02 01"]]],
    added_field_reference_past_frame: ["added_field", :added_field, [[:recode, 0, "3F 03 04 04 00 02 01"]]],
    added_field_constructor: ["added_field", :added_field, [[:recode, 0, "3F 03 00 06 00 02 01"]]],
    added_field_closure: ["added_field", :added_field, [[:recode, 0, "3F 03 00 07 00 02 01"]]],
    added_field_cut_before_constant: ["added_field", :added_field, [[:cut, 27]]],
    # The rows of two-word and byte elements naming a shape of another element,
    # and slots past the frame.
    stated_elements_pair_word: ["stated_elements", :stated_elements, [[:recode, 0, "E0 04 00 08 00 03"]]],
    stated_elements_pair_wide: ["stated_elements", :stated_elements, [[:recode, 0, "E0 04 00 09 00 03"]]],
    stated_elements_pair_packed: ["stated_elements", :stated_elements, [[:recode, 0, "E0 04 00 06 00 03"]]],
    stated_elements_pair_cell: ["stated_elements", :stated_elements, [[:recode, 0, "E0 04 00 0B 00 03"]]],
    stated_elements_pair_past_frame: ["stated_elements", :stated_elements, [[:recode, 0, "E0 05 00 04 00 03"]]],
    stated_elements_pair_index_past_frame: ["stated_elements", :stated_elements, [[:recode, 0, "E0 04 00 04 00 06"]]],
    stated_elements_store_pair_vector: ["stated_elements", :stated_elements, [[:recode, 12, "E1 04 00 05 00 03"]]],
    stated_elements_store_pair_word: ["stated_elements", :stated_elements, [[:recode, 12, "E1 04 00 08 00 03"]]],
    stated_elements_store_pair_past_frame: ["stated_elements", :stated_elements, [[:recode, 12, "E1 05 00 04 00 03"]]],
    stated_elements_byte_word: ["stated_elements", :stated_elements, [[:recode, 18, "E2 05 02 08 00 05"]]],
    stated_elements_byte_half: ["stated_elements", :stated_elements, [[:recode, 18, "E2 05 02 0A 00 05"]]],
    stated_elements_byte_pair_vector: ["stated_elements", :stated_elements, [[:recode, 24, "E2 03 02 05 00 05"]]],
    stated_elements_byte_past_frame: ["stated_elements", :stated_elements, [[:recode, 18, "E2 06 02 06 00 05"]]],
    stated_elements_store_byte_vector: ["stated_elements", :stated_elements, [[:recode, 30, "E3 05 02 07 00 03"]]],
    stated_elements_store_byte_word: ["stated_elements", :stated_elements, [[:recode, 30, "E3 05 02 08 00 03"]]],
    stated_elements_store_byte_index_past_frame: ["stated_elements", :stated_elements, [[:recode, 30, "E3 05 02 06 00 06"]]],
    # A freeze naming a closure, the array itself and the bit string shape;
    # its reference one slot past the frame, at a slot below 16
    # and above.
    freeze_closure: ["freeze", :freeze, [[:recode, 0, "3A 02 06 00"]]],
    freeze_array: ["freeze", :freeze, [[:recode, 0, "3A 02 04 00"]]],
    freeze_bit_string: ["freeze", :freeze, [[:recode, 0, "3A 02 01 00"]]],
    freeze_past_frame: ["freeze", :freeze, [[:recode, 0, "3A 03 05 00"]]],
    # The closure calls: a CALLC whose closure slot is past the frame; a CALLC that ends its function; a TAILCALLC with
    # B 0, and with B 0 and A nonzero, which breaks two rules and is reported
    # by unused_field_nonzero; B 14; a span past the frame; a
    # CALLC whose closure slot is 18.
    **MESSAGE_SAMPLES.to_h { |name, edits| [name, ["messages", :messages, edits]] },
    **DEADLINE_SAMPLES.to_h { |name, edits| [name, ["deadlines", :deadlines, edits]] },
    **TIMER_SAMPLES.to_h { |name, edits| [name, ["timers", :timers, edits]] },
    **REPLY_SAMPLES.to_h { |name, edits| [name, ["replies", :replies, edits]] },
    **DEVICE_SAMPLES.to_h { |name, edits| [name, ["devices", :devices, edits]] },
    **SCOPED_CALL_SAMPLES.to_h { |name, edits| [name, ["devices", :scoped_calls, edits]] },
    closure_calls_call_past_frame: ["closure_calls", :closure_calls, [[:recode, 0, "23 02"]]],
    closure_calls_call_last: ["closure_calls", :closure_calls, [[:cut, 2]]],
    closure_calls_tail_count_0: ["closure_calls", :closure_calls, [[:recode, 0, "24 00 00", 1]]],
    closure_calls_tail_count_0_a: ["closure_calls", :closure_calls, [[:recode, 0, "24 01 00", 1]]],
    closure_calls_tail_count_14: ["closure_calls", :closure_calls, [[:recode, 0, "24 01 0E", 1]]],
    closure_calls_tail_past_frame: ["closure_calls", :closure_calls, [[:recode, 0, "24 02 02", 1]]],
  }.freeze

  module_function

  def program = @program ||= Strata.program(files: [CODE_UNIT, OBJECT, RULES])

  # The database of the named cases: each a file of cases/, except
  # float_vectors, whose text FloatVectors lays out from the vectors file
  # and the opcode table of rules.
  def database(*names, rules: program)
    generated = "float_vectors"
    files = (names - [generated]).map { File.join(DIR, "cases", "#{_1}.dl") }
    text = names.include?(generated) ? [FloatVectors.case_text(rules.database.check!)] : []
    rules.database(files:, text:, name: generated)
  end

  # The database of a refused program, and its program's id.
  def sample(name, rules: program)
    file, prog, steps = SAMPLES.fetch(name)
    [steps.reduce(database(file, rules:)) { |db, step| apply(db, prog, *step) }, prog]
  end

  def apply(database, prog, edit, *args)
    case edit
    when :recode then recode(database, prog, *args)
    when :cut then cut(database, prog, *args)
    when :reslot then reslot(database, prog, *args)
    when :rerole then rerole(database, prog, *args)
    when :text then database.with(text: args.fetch(0))
    else raise ArgumentError, "no edit #{edit.inspect}"
    end
  end

  def recode(database, prog, at, bytes, fn = 0)
    old = database.fetch(:code, prog: prog, fn: fn, at: at)
    digits = bytes.split.join
    database.replace(old, old.with(size: digits.size / 2, value: digits.hex))
  end

  # Function 0 without its bytes from `at` on: the facts from there, and the
  # rest of one that spans it.
  def cut(database, prog, at)
    code = database.rows(:code, prog: prog, fn: 0)
    spanning = code.find { _1.at < at && at < _1.at + _1.size }
    cut = database.without(*code.select { _1.at >= at })
    return cut unless spanning

    past = spanning.at + spanning.size - at
    cut.replace(spanning, spanning.with(size: spanning.size - past, value: spanning.value >> (8 * past)))
  end

  def reslot(database, prog, last_slot, fn = 0)
    old = database.fetch(:function, prog: prog, id: fn)
    database.replace(old, old.with(last_slot: last_slot))
  end

  def rerole(database, prog, role)
    old = database.fetch(:program, id: prog)
    database.replace(old, old.with(role: role))
  end
end
