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
    add_constant allocation alu branch_operands build calls checked classes closure_calls compare_branch division division_edges edges elements enter_first faults fields freeze golden
    jump_forward_after_jmp leave_unopened
    float_frame float_vectors immediates pair_edges pair_frame pairs refusals region_marks_full regions ret reversal shifts two wide_frame wide_ok
    widths window word_elements yield zero_view
  ].freeze

  # The cases whose programs name message descriptors: the runtime judges them
  # with a schema section, so their vectors are a list of their own.
  DESCRIPTOR_CASES = %w[messages deadlines timers].freeze

  # The cases whose programs have needs: the runtime judges them against the
  # kinds of the case, so their vectors are a list of their own too.
  DEVICE_CASES = %w[devices].freeze

  # The refused forms of a program of the case messages, whose functions are
  # numbered as in the case: the edits, by what each breaks.
  MESSAGE_SAMPLES = {
    send_message_past_frame: [[:recode, 0, 0x6025]],
    send_nine_past_frame: [[:recode, 1, 1]],
    send_address_past_frame: [[:recode, 0, 0x6044]],
    send_no_slot_names_one: [[:recode, 5, 0x6001]],
    send_descriptor_unknown: [[:recode, 1, 5]],
    service_past_frame: [[:recode, 2, 0x6150]],
    self_past_frame: [[:recode, 7, 0x6440]],
    whereis_past_frame: [[:recode, 8, 0x6530]],
    receive_origin_past_frame: [[:recode, 0, 0x6210, 1]],
    receive_region_origin_past_frame: [[:recode, 2, 0x6310, 1]],
    receive_b_nonzero: [[:recode, 0, 0x6201, 1]],
    receive_descriptor_unknown: [[:recode, 1, 0xFFFF, 1]],
    receive_nine_past_frame: [[:recode, 1, 0x6250, 2]],
    receive_no_slot_past_frame: [[:recode, 1, 0x62E0, 2], [:recode, 2, 2, 2]],
    receive_reservation_short: [[:recode, 1, 17, 3]]
  }.freeze

  # The refused forms of a program of the case deadlines, as those above.
  DEADLINE_SAMPLES = {
    due_instant_past_frame: [[:recode, 0, 0x6754]],
    due_duration_past_frame: [[:recode, 0, 0x6745]],
    receive_by_outcome_past_frame: [[:recode, 1, 0x6620]],
    receive_by_nine_past_frame: [[:recode, 1, 0x6640, 1]],
    receive_by_no_slot_past_frame: [[:recode, 4, 0x66D0, 1]],
    receive_by_b_nonzero: [[:recode, 1, 0x6611]],
    receive_by_descriptor_unknown: [[:recode, 2, 4]],
    receive_by_reservation_short: [[:recode, 1, 17, 2]]
  }.freeze

  # The refused forms of a program of the case timers, as those above.
  TIMER_SAMPLES = {
    timer_request_past_frame: [[:recode, 1, 0x68E0, 1]],
    timer_message_past_frame: [[:recode, 1, 3]],
    timer_no_slot_names_one: [[:recode, 1, 0x68D1, 1]],
    timer_descriptor_unknown: [[:recode, 1, 9]],
    cancel_past_frame: [[:recode, 2, 0x6960]],
    cancel_b_nonzero: [[:recode, 2, 0x6951]]
  }.freeze

  # The refused forms of a program of the case devices, as those above.
  DEVICE_SAMPLES = {
    device_argument_past_frame: [[:recode, 0, 0x6A60]],
    device_arguments_past_frame: [[:recode, 3, 0x6A45]],
    device_results_past_frame: [[:recode, 6, 0x6A51]],
    device_word_past_frame: [[:recode, 3, 0x6A36]],
    device_no_slot_names_one: [[:recode, 9, 0x6A11]],
    device_need_unknown: [[:recode, 4, 3]],
    device_operation_unknown: [[:recode, 5, 3]],
    device_operation_of_another_kind: [[:recode, 4, 0], [:recode, 5, 1]],
    device_cut: [[:cut, 11, 12]],
    device_last: [[:cut, 12]]
  }.freeze

  # The refused forms of a program of the case branch_operands, one program
  # for each row that branches: the row, by the rule and the operand that each form
  # breaks. In each program the row stands at 0 with its delta at 1, a JLTI
  # r0,255 with its prefix at 2, an ADDOI at 5 and a HALT at 7, in a frame of
  # two slots.
  BRANCH_SAMPLES = { jeq: 0xB001, jlt: 0xB101, jeqi: 0xB20F, jlti: 0xB30F }.flat_map do |row, word|
    { cut_in_branch: [[:cut, *1..7]],
      branch_last: [[:cut, *2..7], [:recode, 1, 0xFFFE]],
      a_past_frame: [[:recode, 0, word + 0x20]],
      after_prefix: [[:recode, 1, 1]],
      into_instruction: [[:recode, 1, 4]],
      **(%i[jeq jlt].include?(row) ? { b_past_frame: [[:recode, 0, word + 1]] } : {}) }
      .map { |form, steps| [:"#{row}_#{form}", ["branch_operands", :"admit_#{row}", steps]] }
  end.to_h.freeze

  # A refused program by name: [case file, program, steps]. A step gives a
  # unit another value ([:recode, at, value] in function 0, or [:recode,
  # at, value, fn]), cuts units from the end of function 0 ([:cut, at,
  # ...]), changes function 0's last slot ([:reslot, last_slot]) or the
  # program's role ([:rerole, role]), or states more facts ([:text, facts]).
  SAMPLES = {
    **BRANCH_SAMPLES,
    # The addition of a constant in the first of those programs: a result and a
    # source past the frame, the code ending before the constant and after it;
    # a prefix that carries nothing on a compared constant of 15; and the first
    # number of the family that no row has.
    addoi_a_past_frame: ["branch_operands", :admit_jeq, [[:recode, 5, 0xB420]]],
    addoi_b_past_frame: ["branch_operands", :admit_jeq, [[:recode, 5, 0xB412]]],
    addoi_cut: ["branch_operands", :admit_jeq, [[:cut, 6, 7]]],
    addoi_last: ["branch_operands", :admit_jeq, [[:cut, 7]]],
    jlti_zero_prefix: ["branch_operands", :admit_jeq, [[:recode, 2, 0xFF00]]],
    compare_branch_undefined: ["branch_operands", :admit_jeq, [[:recode, 7, 0xB500]]],
    # Each operand of the builder rows past its bound: BUILDR's string is
    # neither bytes nor bits; BUILD counts in a slot past the frame; PUT
    # writes 33 bits of one slot and PUT64 65 of a pair; PUT64's pair and
    # SEAL's view each end one slot past the frame; SEAL has a B.
    build_no_string: ["build", :build, [[:recode, 2, 0x5102]]],
    build_count_past_frame: ["build", :build, [[:recode, 0, 0x5040, 1]]],
    build_put_33_bits: ["build", :build, [[:recode, 0, 0xFF02, 1], [:recode, 1, 0x5200, 1]]],
    build_put_65_bits: ["build", :build, [[:recode, 0, 0xFF04, 1], [:recode, 1, 0x5320, 1]]],
    build_pair_past_frame: ["build", :build, [[:recode, 1, 0x533F, 1]]],
    build_view_past_frame: ["build", :build, [[:recode, 3, 0x5420, 1]]],
    build_seal_with_b: ["build", :build, [[:recode, 1, 0x5401, 2]]],
    # The writer's pair one slot past the frame, for each row that names one;
    # the count of BUILDW past it; and its edge, into the second unit of an
    # instruction and past the function.
    build_writer_past_frame: ["build", :build, [[:recode, 0, 0x5714, 4]]],
    build_truncate_past_frame: ["build", :build, [[:recode, 5, 0x5804, 4]]],
    build_append_past_frame: ["build", :build, [[:recode, 0, 0x5753, 4]]],
    build_refusal_inside: ["build", :build, [[:recode, 1, 0xFFFF, 4]]],
    build_refusal_outside: ["build", :build, [[:recode, 1, 0x0007, 4]]],
    # The view of PUTV and the count of PUTZ each one slot past the frame, and
    # each row with a B.
    build_copy_past_frame: ["build", :build, [[:recode, 0, 0x5540, 3]]],
    build_zeros_past_frame: ["build", :build, [[:recode, 1, 0x5660, 3]]],
    build_copy_with_b: ["build", :build, [[:recode, 0, 0x5521, 3]]],
    build_zeros_with_b: ["build", :build, [[:recode, 1, 0x5651, 3]]],
    # Cut after unit 8, inside the JNZ: truncated before its trailing unit.
    golden_cut_8: ["golden", :golden, [[:cut, 9, 10]]],
    # Without its HALT the golden program falls through after JNZ.
    golden_cut_9: ["golden", :golden, [[:cut, 10]]],
    # JNZ at 8 ends at 10; delta -5 lands on 5, inside LI r2,1.
    golden_into_li: ["golden", :golden, [[:recode, 9, 0xFFFB]]],
    # Delta +1 gives 11, just past the last instruction, which is no start.
    golden_past_end: ["golden", :golden, [[:recode, 9, 0x0001]]],
    golden_app: ["golden", :golden, [[:rerole, :app]]],
    # LI r2 and SUB r0,r2 name slot 2 in a frame whose last slot is 1.
    golden_last_slot_1: ["golden", :golden, [[:reslot, 1]]],
    # The two bytes of unit 0 swapped: 0100 read as 0001, a NOP whose B is 1.
    golden_unit_0_swapped: ["golden", :golden, [[:recode, 0, 0x0001]]],
    # 0x2F is in the range of the calls but not in the table (in place of
    # NOP).
    alu_undefined: ["alu", :alu, [[:recode, 11, 0x2F00]]],
    # NOP uses neither field: B = 1, then A = 1.
    alu_nop_b: ["alu", :alu, [[:recode, 11, 0x0001]]],
    alu_nop_a: ["alu", :alu, [[:recode, 11, 0x0010]]],
    # SHR r1,32 in place of SHR r1,31: the prefix's B nibble 2.
    immediates_shr_32: ["immediates", :immediates, [[:recode, 4, 0xFF02], [:recode, 5, 0x0E10]]],
    # Each immediate one above the top of its range (31 becomes 32: the prefix
    # nibble 2 and the field 0), and SEXT and ZEXT from 0 bits, below the
    # bottom of theirs.
    # Each byte reversal by 1 byte, below the bottom of its range, and by one
    # byte more than its A holds, above the top.
    reversal_rev_1: ["reversal", :reversal, [[:recode, 13, 0xDE01]]],
    reversal_rev_5: ["reversal", :reversal, [[:recode, 13, 0xDE05]]],
    reversal_rev64_1: ["reversal", :reversal, [[:recode, 16, 0xDF31]]],
    reversal_rev64_9: ["reversal", :reversal, [[:recode, 16, 0xDF39]]],
    shifts_shl_32: ["shifts", :shifts, [[:recode, 7, 0xFF02], [:recode, 8, 0x1B20]]],
    shifts_sar_32: ["shifts", :shifts, [[:recode, 13, 0xFF02], [:recode, 14, 0x1C40]]],
    widths_sext_32: ["widths", :widths, [[:recode, 10, 0xFF02], [:recode, 11, 0xC220]]],
    widths_zext_32: ["widths", :widths, [[:recode, 33, 0xFF02], [:recode, 34, 0xC370]]],
    widths_fits_32: ["widths", :widths, [[:recode, 17, 0xFF02, 1], [:recode, 18, 0xC440, 1]]],
    widths_fitu_32: ["widths", :widths, [[:recode, 29, 0xFF02, 1], [:recode, 30, 0xC560, 1]]],
    widths_sext_0: ["widths", :widths, [[:recode, 2, 0xC200]]],
    widths_zext_0: ["widths", :widths, [[:recode, 28, 0xC360]]],
    # FAULT 0 and FAULT 11 name no language fault, below and above the numbers
    # 1 to 10 of spec/isa's faults, and FAULT 19 under WIDE in place of the
    # FAULT 3 and the RET; FAULT with a nonzero A, which it does not use.
    faults_fault_0: ["faults", :faults, [[:recode, 2, 0x7000]]],
    faults_fault_12: ["faults", :faults, [[:recode, 2, 0x700C]]],
    faults_fault_wide_19: ["faults", :faults, [[:recode, 2, 0xFF01], [:recode, 3, 0x7003]]],
    faults_fault_a: ["faults", :faults, [[:recode, 0, 0x7011, 1]]],
    # The 64-bit immediates one above the top of their range, 63: SHL64 r10,64
    # in pair_shift_cross and FITU64 r12,64 in pair_fits.
    pairs_shl64_64: ["pairs", :pairs, [[:recode, 21, 0xFF04, 2], [:recode, 22, 0xD3A0, 2]]],
    pairs_fitu64_64: ["pairs", :pairs, [[:recode, 40, 0xFF04, 6], [:recode, 41, 0xDDC0, 6]]],
    # A pair leaves the frame. In pair_frame, whose last slot is 255, ADD64
    # r255,r252 (a pair that starts at 255), LTU64 r255,r254 (a comparison
    # whose A is the last slot: it writes one slot and reads two), LTU64
    # r252,r255 (B's pair) and FITU64 r255,33 (a fit's pair). In pairs, ADDO64
    # r0,r2 in a frame whose last slot is 2, and FITS64 r0,32 in one whose
    # last slot is 0.
    pair_frame_add_255: ["pair_frame", :pair_frame, [[:recode, 10, 0xC7FC]]],
    pair_frame_compare_255: ["pair_frame", :pair_frame, [[:recode, 12, 0xDBFE]]],
    pair_frame_b_255: ["pair_frame", :pair_frame, [[:recode, 12, 0xDBCF]]],
    pair_frame_fit_255: ["pair_frame", :pair_frame, [[:recode, 14, 0xDDF1]]],
    pairs_b_in_last_slot: ["pairs", :pairs, [[:reslot, 2, 8]]],
    pairs_fit_in_last_slot: ["pairs", :pairs, [[:reslot, 0, 28]]],
    float_frame_add_255: ["float_frame", :float_frame, [[:recode, 1, 0x88FC]]],
    float_frame_b_255: ["float_frame", :float_frame, [[:recode, 1, 0x88EF]]],
    float_frame_compare_255: ["float_frame", :float_frame, [[:recode, 3, 0x8EFE]]],
    float_frame_sqrt_255: ["float_frame", :float_frame, [[:recode, 5, 0x8CFC]]],
    float_frame_widen_255: ["float_frame", :float_frame, [[:recode, 9, 0x93FF]]],
    float_frame_narrow_255: ["float_frame", :float_frame, [[:recode, 11, 0x94FF]]],
    float_frame_to_pair_255: ["float_frame", :float_frame, [[:recode, 13, 0xA3FF]]],
    float_frame_from_pair_255: ["float_frame", :float_frame, [[:recode, 15, 0x9EFF]]],
    float_frame_integral_255: ["float_frame", :float_frame, [[:recode, 17, 0xAFFC]]],
    float_frame_integral_b_255: ["float_frame", :float_frame, [[:recode, 17, 0xAFEF]]],
    # On the program ret: RET r15,14 in function 2, whose last slot is 15, a
    # count one above its top whose span from A would also leave the frame
    # (only the count is judged); RET r16,16 under WIDE in function 3; RET
    # r4,13 in function 2, whose thirteenth word is slot 16; RET r1,0, whose A
    # names no slot.
    ret_count_14: ["ret", :ret, [[:recode, 2, 0x22FE, 2]]],
    ret_count_16_wide: ["ret", :ret, [[:recode, 3, 0xFF11, 3], [:recode, 4, 0x2200, 3]]],
    ret_span_past_frame: ["ret", :ret, [[:recode, 2, 0x224D, 2]]],
    ret_a_without_count: ["ret", :ret, [[:recode, 0, 0x2210, 1]]],
    # A CALL and a TAILCALL whose function ID names no function (9 and 0xFFFF;
    # calls has nine); a CALL whose record slot is past the frame and whose ID
    # is past the functions, refused by slot_out_of_frame first; function 0
    # cut after its CALL, which then falls off the end; TAILCALL r2,14 (its
    # count above 13) and TAILCALL r2,0 (A names no slot).
    calls_call_id_9: ["calls", :calls, [[:recode, 5, 9]]],
    calls_tail_id_ffff: ["calls", :calls, [[:recode, 5, 0xFFFF, 3]]],
    calls_slot_and_id: ["calls", :calls, [[:recode, 4, 0x2080], [:recode, 5, 9]]],
    calls_call_last: ["calls", :calls, [[:cut, 6]]],
    calls_tail_count_14: ["calls", :calls, [[:recode, 4, 0x212E, 3]]],
    calls_tail_a_without_count: ["calls", :calls, [[:recode, 4, 0x2120, 3]]],
    # Every refusal of a function comes before every refusal of a class. RET
    # 1,0 in function 0 of classes.
    classes_code_refused: ["classes", :classes, [[:recode, 0, 0x2210]]],
    # SHR r2,32 in a frame whose last slot is 1.
    immediates_shr_32_slot_2: ["immediates", :immediates, [[:recode, 4, 0xFF02], [:recode, 5, 0x0E20]]],
    # The prefixed ADD names slot 36 and the frame ends at 35.
    wide_last_slot_35: ["wide_ok", :wide, [[:reslot, 35]]],
    # JNZ at 2 ends at 4; delta +2 lands on 6, the word after the prefix.
    wide_after_prefix: ["wide_ok", :wide, [[:recode, 3, 0x0002]]],
    # Delta +4 lands on 8, the end of the function and of the code section.
    wide_past_code: ["wide_ok", :wide, [[:recode, 3, 0x0004]]],
    # A second prefix in place of the prefixed ADD: the byte FF is no
    # opcode, reported at the PC of the first prefix.
    wide_prefix_prefix: ["wide_ok", :wide, [[:recode, 6, 0xFF34]]],
    wide_zero_prefix: ["wide_ok", :wide, [[:recode, 5, 0xFF00]]],
    # The code ends at the prefix.
    wide_cut_at_prefix: ["wide_ok", :wide, [[:cut, 6, 7]]],
    wide_app: ["wide_ok", :wide, [[:rerole, :app]]],
    # Starts are one sequential pass, not cut at terminators: as an app the
    # program is admitted, and an unreachable HALT after its JMP is decoded
    # and refused.
    jmps_app: ["jump_forward_after_jmp", :jmps, [[:rerole, :app]]],
    jmps_app_halt: ["jump_forward_after_jmp", :jmps,
                    [[:rerole, :app], [:text, "code(prog: :jmps, fn: 0, at: 4, value: 0x0700)."]]],
    # Function 1's JMP lands on PC 2, a start of function 0 only.
    two_into_function_0: ["two", :two, [[:recode, 2, 0xFFFC, 1]]],
    # Function 0 ending in HALT: function 1 is refused.
    g3_halt: ["refusals", :g3, [[:text, "code(prog: :g3, fn: 0, at: 1, value: 0x0700)."]]],
    # Two rules at one PC, the lower rank reported. HALT r5 with B = 1 in a
    # frame whose last slot is 1: unused_field_nonzero and slot_out_of_frame.
    add_halt_r5_b1: ["refusals", :add_halt, [[:recode, 1, 0x0751]]],
    # HALT r0 with B = 1 in an app: unused_field_nonzero and test_only_in_app.
    add_halt_b1_app: ["refusals", :add_halt, [[:recode, 1, 0x0701], [:rerole, :app]]],
    # HALT r16 in a frame of 16 slots, in an app: slot_out_of_frame and
    # test_only_in_app.
    halt_r16_15_app: ["refusals", :halt_r16_15, [[:rerole, :app]]],
    # ENTER r1 in a frame whose last slot is 0: the slot its limit is read
    # from lies outside the frame.
    enter_r1: ["enter_first", :enter_first, [[:recode, 0, 0x0910]]],
    # The golden program without its HALT and with the JNZ delta -5: at PC 8
    # branch_target_not_start and runs_off_end.
    golden_cut_9_into_li: ["golden", :golden, [[:cut, 10], [:recode, 9, 0xFFFB]]],
    # The object family. STF names the constructor shape 4: a kind no store
    # accepts.
    fields_store_constructor: ["fields", :fields, [[:recode, 5, 0x0004]]],
    # LDF and STF name the loan descriptor, a built-in shape of no kind.
    fields_load_loan_descriptor: ["fields", :fields, [[:recode, 2, 0x0002]]],
    fields_store_loan_descriptor: ["fields", :fields, [[:recode, 5, 0x0002]]],
    # LDF names the array shape 7: a field row accepts no element kind.
    fields_load_array: ["fields", :fields, [[:recode, 2, 0x0007]]],
    # LEN names the byte string, and shape 10, past the table.
    fields_length_byte_string: ["fields", :fields, [[:recode, 8, 0x0000]]],
    fields_length_past_table: ["fields", :fields, [[:recode, 8, 0x000A]]],
    # LDF of word 2 of the constructor of two words, without and with WIDE.
    fields_load_past_payload: ["fields", :fields, [[:recode, 3, 0x0002]]],
    fields_wide_load_past_payload: ["fields", :fields, [[:recode, 17, 0x0002]]],
    # LDF of word 0xFFFF: the index plus one word is 2^16, which a 16-bit
    # sum wraps to 0, inside every payload.
    fields_load_index_ffff: ["fields", :fields, [[:recode, 3, 0xFFFF]]],
    # STF at word 1 of the cell of one word, and at word 0 of the cell of none.
    fields_store_index_1: ["fields", :fields, [[:recode, 6, 0x0001]]],
    fields_store_empty_cell: ["fields", :fields, [[:recode, 5, 0x0006]]],
    # The code ends after LDF's shape ID, before its word index.
    fields_cut_in_field: ["fields", :fields, [[:cut, *3..18]]],
    allocation_array: ["allocation", :allocation, [[:recode, 3, 0x0007]]],
    allocation_payload_past_frame: ["allocation", :allocation, [[:recode, 2, 0x3503]]],
    allocation_short_reserve: ["allocation", :allocation, [[:recode, 1, 0x0005]]],
    allocation_unreserved: ["allocation", :allocation, [[:recode, 1, 0x0000]]],
    allocation_zero_payload_b: ["allocation", :allocation, [[:recode, 6, 0x3501]]],
    computed_allocation_bitmap: ["allocation", :computed_allocation, [[:recode, 1, 0x0005]]],
    computed_allocation_past_frame: ["allocation", :computed_allocation, [[:recode, 0, 0x3601]]],
    computed_allocation_wide_past_frame: ["allocation", :computed_allocation, [[:recode, 1, 0x3602, 1]]],
    region_allocation_bitmap: ["allocation", :region_allocation, [[:recode, 3, 0x0005]]],
    region_allocation_past_frame: ["allocation", :region_allocation, [[:recode, 2, 0x3701]]],
    region_allocation_wide_past_frame: ["allocation", :region_allocation, [[:recode, 1, 0x3702, 1]]],
    region_creation_array: ["allocation", :region_creation, [[:recode, 3, 0x0004]]],
    region_creation_past_frame: ["allocation", :region_creation, [[:recode, 2, 0x3B24]]],
    region_creation_checked_bitmap: ["allocation", :region_creation, [[:recode, 5, 0x0005]]],
    computed_allocation_packed_past_frame: ["allocation", :computed_allocation, [[:recode, 4, 0x3633]]],
    # An element row naming the bit string shape, a cell, and a store naming
    # the vector; an element one slot past the frame, an index past it, a
    # nonzero A for an element of no slot, and a value past the frame under
    # the prefix.
    elements_bit_string: ["elements", :elements, [[:recode, 1, 0x0001]]],
    elements_cell: ["elements", :elements, [[:recode, 1, 0x0008]]],
    elements_store_vector: ["elements", :elements, [[:recode, 4, 0x0005]]],
    elements_value_past_frame: ["elements", :elements, [[:recode, 0, 0x3844]]],
    elements_reference_past_frame: ["elements", :elements, [[:recode, 0, 0x3836]]],
    elements_index_past_frame: ["elements", :elements, [[:recode, 2, 0x0006]]],
    elements_zero_slot_a: ["elements", :elements, [[:recode, 15, 0x3814]]],
    elements_wide_past_frame: ["elements", :elements, [[:recode, 1, 0x3822, 1]]],
    word_elements_packed: ["word_elements", :word_elements, [[:recode, 1, 0x0006]]],
    word_elements_packed_vector: ["word_elements", :word_elements, [[:recode, 1, 0x0007]]],
    word_elements_pair: ["word_elements", :word_elements, [[:recode, 1, 0x0008]]],
    word_elements_cell: ["word_elements", :word_elements, [[:recode, 1, 0x0009]]],
    word_elements_store_vector: ["word_elements", :word_elements, [[:recode, 7, 0x0005]]],
    word_elements_store_packed: ["word_elements", :word_elements, [[:recode, 7, 0x0006]]],
    word_elements_index_past_frame: ["word_elements", :word_elements, [[:recode, 2, 0x0006]]],
    word_elements_store_index_past_frame: ["word_elements", :word_elements, [[:recode, 8, 0x0106]]],
    word_elements_value_past_frame: ["word_elements", :word_elements, [[:recode, 0, 0x3D60]]],
    # The code ends between the shape of the last store and its index.
    word_elements_cut_before_index: ["word_elements", :word_elements, [[:cut, 8, 9]]],
    # A freeze naming a closure, the array itself and the bit string shape;
    # its reference one slot past the frame, with and without the prefix;
    # a nonzero B, which it does not use.
    freeze_closure: ["freeze", :freeze, [[:recode, 1, 0x0006]]],
    freeze_array: ["freeze", :freeze, [[:recode, 1, 0x0004]]],
    freeze_bit_string: ["freeze", :freeze, [[:recode, 1, 0x0001]]],
    freeze_past_frame: ["freeze", :freeze, [[:recode, 0, 0x3A30]]],
    freeze_wide_past_frame: ["freeze", :freeze, [[:recode, 1, 0x3A20, 1]]],
    freeze_b_nonzero: ["freeze", :freeze, [[:recode, 0, 0x3A22]]],
    # The closure calls: a CALLC whose closure slot is past the frame, and
    # with a nonzero B; a CALLC that ends its function; a TAILCALLC with
    # B 0, and with B 0 and A nonzero, which breaks two rules and is reported
    # by unused_field_nonzero; B 14; a span past the frame; under the
    # prefix, a CALLC whose closure slot is 18.
    **MESSAGE_SAMPLES.to_h { |name, edits| [name, ["messages", :messages, edits]] },
    **DEADLINE_SAMPLES.to_h { |name, edits| [name, ["deadlines", :deadlines, edits]] },
    **TIMER_SAMPLES.to_h { |name, edits| [name, ["timers", :timers, edits]] },
    **DEVICE_SAMPLES.to_h { |name, edits| [name, ["devices", :devices, edits]] },
    closure_calls_call_past_frame: ["closure_calls", :closure_calls, [[:recode, 0, 0x2320]]],
    closure_calls_call_b_nonzero: ["closure_calls", :closure_calls, [[:recode, 0, 0x2311]]],
    closure_calls_call_last: ["closure_calls", :closure_calls, [[:cut, 1]]],
    closure_calls_tail_count_0: ["closure_calls", :closure_calls, [[:recode, 0, 0x2400, 1]]],
    closure_calls_tail_count_0_a: ["closure_calls", :closure_calls, [[:recode, 0, 0x2410, 1]]],
    closure_calls_tail_count_14: ["closure_calls", :closure_calls, [[:recode, 0, 0x241E, 1]]],
    closure_calls_tail_past_frame: ["closure_calls", :closure_calls, [[:recode, 0, 0x2422, 1]]],
    closure_calls_wide_call_past_frame: ["closure_calls", :closure_calls, [[:recode, 1, 0x2310, 2]]]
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

  def recode(database, prog, at, value, fn = 0)
    old = database.fetch(:code, prog: prog, fn: fn, at: at)
    database.replace(old, old.with(value: value))
  end

  def cut(database, prog, *ats) = database.without(*ats.map { database.fetch(:code, prog: prog, fn: 0, at: _1) })

  def reslot(database, prog, last_slot, fn = 0)
    old = database.fetch(:function, prog: prog, id: fn)
    database.replace(old, old.with(last_slot: last_slot))
  end

  def rerole(database, prog, role)
    old = database.fetch(:program, id: prog)
    database.replace(old, old.with(role: role))
  end
end
