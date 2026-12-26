# frozen_string_literal: true

# Tests of spec/budget. Run from the repository root:
#
#   ruby -I tools/strata/lib spec/budget/test_budget.rb
#
# Every case is checked against its complete list of findings: the three
# valid configurations under cases/, and the broken ones, which this file
# derives from the manifest example case by the edits in BROKEN. The two
# cases taken from the design's RAM illustration are also checked against
# the ledger rows the design prints.

require "minitest/autorun"
require "strata"

class BudgetTest < Minitest::Test
  DIR = __dir__
  RULES = File.join(DIR, "budget.dl")
  POLICY = File.join(DIR, "policy.dl")
  PROGRAM = Strata.program(files: [POLICY, RULES])
  BINDING = File.join(DIR, "binding.dl")

  KIB = 1024

  # The cases that must pass with no findings.
  CLEAN = %w[demo_four_apps single_process manifest_example].freeze

  # The parts on the bus state a string of two to four bytes.
  BUS_STRING = "entry_string(entry: :i2c0, parameter: 0, least: 2, greatest: 4)."
  POLICY_STATES = "stated_string(need: :sensor_thermo, by: :policy, parameter: 0, bytes: 4)."

  # The broken cases. Each is the manifest example with the edit given here,
  # and nothing else of it is written anywhere. An edit is a list of steps:
  #
  #   [:set, relation, key, changes]   the one row with that key, changed
  #   [:drop, relation, key]           the one row with that key, removed
  #   [:add, facts]                    rows stated as facts text
  #
  # A step that selects no row, or changes nothing, raises, so a case cannot
  # pass by missing its row. `findings` is the complete list the check
  # reports, in its order. Some cases take more than one step, where one
  # alone would bring an unrelated finding or cannot make the point.
  BROKEN = {
    # --- Declaration checks: `one per`, `some per`, intervals, references ---

    # The engine configuration states no maximum for the region marks.
    "table_without_maximum" => {
      edit: [[:drop, :engine_config, { name: :region_marks }]],
      findings: [[:missing, :engine_config, { name: :region_marks }]]
    },
    # The board states no reservation for the engine tables.
    "reservation_missing" => {
      edit: [[:drop, :reservation, { kind: :engine_tables }]],
      findings: [[:missing, :reservation, { kind: :engine_tables }]]
    },
    # The host supplies no arena for the dma class.
    "arena_missing" => {
      edit: [[:drop, :arena, { memory: :dma }]],
      findings: [[:missing, :arena, { memory: :dma }]]
    },
    # A weight is 1 to 8.
    "weight_out_of_range" => {
      edit: [[:set, :app, { id: :sensor }, { weight: 9 }]],
      findings: [[:misfit, :app, :weight, :sensor, 9]]
    },
    # An encoded message is at most 256 bytes.
    "message_limit_above_256" => {
      edit: [[:set, :app, { id: :sensor }, { max_message_bytes: 257 }]],
      findings: [[:misfit, :app, :max_message_bytes, :sensor, 257]]
    },
    # App logger is built for import ABI 2; the engine has ABI 1.
    "abi_mismatch" => {
      edit: [[:set, :app, { id: :logger }, { abi: 2 }]],
      findings: [[:dangling, :app, :abi, :logger, 2]]
    },
    # The dma memory class holds no process block.
    "process_in_dma" => {
      edit: [[:set, :process, { id: :logger_main }, { memory: :dma }]],
      findings: [[:dangling, :process, :memory, :logger_main, :dma]]
    },
    # Logger's image needs a kind of device that the firmware's table of
    # kinds lacks.
    "need_kind_unknown" => {
      edit: [[:set, :need, { id: :logger_led }, { kind: "Pwm.output" }]],
      findings: [[:dangling, :need, :kind, :logger_led, "Pwm.output"]]
    },
    # The table lists an output D7 twice.
    "board_entry_twice" => {
      edit: [[:add, 'board_entry(id: :d7_again, name: "D7", kind: "Pin.output", unit: :d8_in, places: 1).']],
      findings: [[:duplicate, :board_entry, { name: "D7", kind: "Pin.output" }]]
    },
    # Host policy binds a need that sensor's image does not have.
    "device_binding_of_no_need" => {
      edit: [[:add, %(device_binding(need: :sensor_buzzer, owner: :field, entry: :led_out, identity: "", item: 2).)]],
      findings: [[:dangling, :device_binding, :need, :sensor_buzzer, :sensor_buzzer]]
    },
    # Host policy binds sensor's thermometer twice, as two members of its
    # list.
    "device_binding_twice" => {
      edit: [[:add, %(device_binding(need: :sensor_thermo, owner: :field, entry: :i2c0, identity: "0x49", item: 2).)]],
      findings: [[:duplicate, :device_binding, { need: :sensor_thermo }]]
    },
    # Host policy binds the route samples to nothing, so app sensor is not
    # admitted.
    "route_unbound" => {
      edit: [[:drop, :binding, { route: :sensor_samples }]],
      findings: [[:missing, :binding, { route: :sensor_samples }]]
    },
    # Host policy binds the route samples twice, to the same service.
    "binding_twice" => {
      edit: [[:add, "binding(route: :sensor_samples, kind: :app, target: :logger_main, item: 2)."]],
      findings: [[:duplicate, :binding, { route: :sensor_samples }]]
    },
    # A binding names a route the image does not have.
    "binding_without_route" => {
      edit: [[:add, "binding(route: :sensor_status, kind: :app, target: :logger_main, item: 2)."]],
      findings: [[:dangling, :binding, :route, :sensor_status, :sensor_status]]
    },
    # The selection has no entry for app logger.
    "entry_missing" => {
      edit: [[:drop, :entry, { app: :logger }]],
      findings: [[:missing, :entry, { app: :logger }]]
    },
    # A number is never zero.
    "number_out_of_range" => {
      edit: [[:set, :entry, { app: :logger }, { number: 0 }]],
      findings: [[:misfit, :entry, :number, :logger, 0]]
    },
    # Two entries with the number 1.
    "number_repeated" => {
      edit: [[:set, :entry, { app: :logger }, { number: 1 }]],
      findings: [[:duplicate, :entry, { number: 1 }]]
    },

    # --- Constraints. Every label is the only finding of the case named ----
    # --- after it. ---------------------------------------------------------

    # The pool blocks and the transfer records need 2,176 bytes of dma, and
    # no app has a share in that arena.
    "arena_overcommitted" => {
      edit: [[:set, :arena, { memory: :dma }, { bytes: 2048 }]],
      findings: [[:arena_overcommitted, { m: :dma, c: 2048, n: 2176 }]]
    },
    # Two optional apps that fit one by one and not together. Both apps are
    # optional; sensor comes first in the host's order and is admitted, so
    # logger, beside it, is left out.
    "optional_apps_fit_in_order" => {
      edit: [[:set, :arena, { memory: :normal }, { bytes: 20_480 }],
             [:set, :entry, { app: :sensor }, { required: :false }],
             [:set, :entry, { app: :logger }, { required: :false }]],
      findings: [[:optional_app_left_out, { a: :logger, m: :normal, u: 15_216, s: 12_768 }]]
    },
    # An error: the parser block of the required
    # app sensor is 8,608 bytes: a heap of 4,096 with a bitmap and a table of
    # 128 bytes each, a mark stack of 256 and start maps of 128 + 32, and the
    # stack, scratch, mailbox, registrations and control of 3,840.
    "required_app_does_not_fit" => {
      edit: [[:set, :arena, { memory: :fast }, { bytes: 8192 }]],
      findings: [[:required_app_does_not_fit, { a: :sensor, n: 1, m: :fast, u: 8608, s: 8192 }]]
    },
    # Both required apps exceed what the normal arena leaves, 100 bytes.
    # The first refusal refuses the call and the load reaches no later
    # entry, so only sensor is reported.
    "required_app_does_not_fit_first" => {
      edit: [[:set, :arena, { memory: :normal }, { bytes: 7812 }]],
      findings: [[:required_app_does_not_fit, { a: :sensor, n: 1, m: :normal, u: 8088, s: 100 }]]
    },
    # A required app bound to an optional app that does not fit. Logger is optional, and beside the
    # engine-wide lines and the required app sensor it does not fit. It is
    # left out, a report, and so is the route of the required sensor that
    # it would receive.
    "optional_app_left_out" => {
      edit: [[:set, :entry, { app: :logger }, { required: :false }],
             [:set, :arena, { memory: :normal }, { bytes: 20_480 }]],
      findings: [[:optional_app_left_out, { a: :logger, m: :normal, u: 15_216, s: 12_768 }],
                 [:required_route_may_close, { r: :sensor_samples, a: :sensor, b: :logger }]]
    },
    # A left-out app's restart history is not reserved. logger_main keeps
    # 16 times (128 bytes) and the arena holds exactly the engine-wide lines
    # and sensor, its own history of 40 bytes included. Logger's history is
    # part of logger's share only, so logger is left out and sensor fits.
    "optional_app_left_out_with_history" => {
      edit: [[:set, :entry, { app: :logger }, { required: :false }],
             [:set, :restart_bound, { process: :logger_main }, { limit: 16 }],
             [:set, :arena, { memory: :normal }, { bytes: 15_800 }]],
      findings: [[:optional_app_left_out, { a: :logger, m: :normal, u: 15_304, s: 8088 }],
                 [:required_route_may_close, { r: :sensor_samples, a: :sensor, b: :logger }]]
    },
    # A parser heap of 1,966,080,000 bytes takes 35/32 of that with its
    # bitmap, table and start map, 2,150,400,000, so with its other lines
    # the block passes 2^31 bytes. The fast arena is widened so that only
    # the limit fires.
    "process_block_too_large" => {
      edit: [[:set, :process, { id: :sensor_parser }, { heap_space_bytes: 1_966_080_000 }],
             [:set, :arena, { memory: :fast }, { bytes: 4_294_967_295 }]],
      findings: [[:process_block_too_large, { p: :sensor_parser, b: 2_150_404_128, l: 2**31 }]]
    },
    # Policy binds the field `clock` where logger has a setting of that name,
    # and the setting `thermo` where sensor has a field of it.
    "device_binding_without_need" => {
      edit: [[:set, :device_kind, { id: "I2c.device" }, { setting: :true }],
             [:set, :need, { id: :logger_clock }, { owner: :app }],
             [:drop, :request, { need: :logger_clock }],
             [:add, %(device_binding(need: :logger_clock, owner: :field, entry: :i2c0, identity: "0x68", item: 1).)]],
      findings: [[:device_binding_without_need, { d: :logger_clock, o: :field, p: :app }]]
    },
    "setting_binding_of_a_field" => {
      edit: [[:set, :device_binding, { need: :sensor_thermo }, { owner: :app }]],
      findings: [[:device_binding_without_need, { d: :sensor_thermo, o: :app, p: :field }]]
    },
    # Logger's setting is of a kind that admits none, bound by its request and
    # by policy.
    "setting_not_admitted" => {
      edit: [[:set, :need, { id: :logger_led }, { owner: :app }]],
      findings: [[:required_app_device_refused, { a: :logger, n: 2, d: :logger_led, x: :setting_not_admitted }]]
    },
    "setting_not_admitted_by_policy" => {
      edit: [[:set, :need, { id: :sensor_thermo }, { owner: :app }],
             [:set, :device_binding, { need: :sensor_thermo }, { owner: :app }]],
      findings: [[:required_app_device_refused, { a: :sensor, n: 1, d: :sensor_thermo, x: :setting_not_admitted }]]
    },

    # --- Policy's bindings of devices, judged before any image is read ------

    # The part on the bus states an identifier of two to four bytes, and
    # policy one of five.
    "bound_value_refused" => {
      edit: [[:add, BUS_STRING], [:add, "stated_string(need: :logger_clock, by: :request, parameter: 0, bytes: 2)."],
             [:add, "stated_string(need: :sensor_thermo, by: :policy, parameter: 0, bytes: 5)."]],
      findings: [[:bound_value_refused, { d: :sensor_thermo, p: 0 }]]
    },

    # Policy gives logger the console's UART, which the firmware has.
    "firmware_unit_bound" => {
      edit: [[:set, :need, { id: :logger_led }, { kind: "Stream.writer" }],
             [:add, %(device_binding(need: :logger_led, owner: :field, entry: :uart0_writer, identity: "", item: 1).)]],
      findings: [[:firmware_unit_bound, { d: :logger_led, e: :uart0_writer, u: :uart0 }]]
    },
    # Policy gives logger the output D2, which is a line of the bus that it
    # gives sensor's thermometer.
    "pin_bound_twice" => {
      edit: [[:add, %(device_binding(need: :logger_led, owner: :field, entry: :d2_out, identity: "", item: 1).)],
             [:drop, :request, { need: :logger_clock }],
             [:add, %(device_binding(need: :logger_clock, owner: :field, entry: :i2c0, identity: "0x68", item: 2).)]],
      findings: [[:pin_bound_twice, { u: :d2_out, v: :i2c0, x: :d2 }]]
    },
    # The output D0 occupies a pin of the firmware's console.
    "pin_bound_twice_firmware" => {
      edit: [[:add, %(device_binding(need: :logger_led, owner: :field, entry: :d0_out, identity: "", item: 1).)]],
      findings: [[:pin_bound_twice, { u: :d0_out, v: :uart0, x: :d0 }]]
    },
    # The bus has two places, and policy gives it to three parts whose
    # addresses differ.
    "places_exceeded" => {
      edit: [[:set, :need, { id: :logger_led }, { kind: "I2c.device" }],
             [:add, <<~FACTS]],
               device_binding(need: :logger_clock, owner: :field, entry: :i2c0, identity: "0x68", item: 1).
               device_binding(need: :logger_led, owner: :field, entry: :i2c0, identity: "0x20", item: 2).
             FACTS
      findings: [[:places_exceeded, { e: :i2c0, p: 2, n: 3 }]]
    },
    # Policy gives two apps the address 0x48 of one bus.
    "identity_bound_twice" => {
      edit: [[:add, %(device_binding(need: :logger_clock, owner: :field, entry: :i2c0, identity: "0x48", item: 1).)]],
      findings: [[:identity_bound_twice, { c: :logger_clock, d: :sensor_thermo, u: :i2c0, v: "0x48" }]]
    },
    # Two entries of one unit, of two kinds that both name an identity, are
    # one device where the values agree.
    "identity_bound_twice_two_kinds" => {
      edit: [[:add, <<~FACTS],
               device_kind(id: "I2c.watched", identity: :true, setting: :false).
               board_entry(id: :i2c0_watched, name: "I2C0", kind: "I2c.watched", unit: :i2c0, places: 1).
               device_binding(need: :logger_clock, owner: :field, entry: :i2c0_watched, identity: "0x48", item: 1).
             FACTS
             [:set, :need, { id: :logger_clock }, { kind: "I2c.watched" }]],
      findings: [[:identity_bound_twice, { c: :logger_clock, d: :sensor_thermo, u: :i2c0, v: "0x48" }]]
    },
    # Policy gives an input to a need of an output.
    "binding_of_another_kind" => {
      edit: [[:add, %(device_binding(need: :logger_led, owner: :field, entry: :d8_in, identity: "", item: 1).)]],
      findings: [[:binding_of_another_kind, { d: :logger_led, e: :d8_in, k: "Pin.output", j: "Pin.input" }]]
    },

    # --- Requests, decided in load order. An error for a required app -------

    # Neither policy nor the image says what logger's LED is.
    "need_unbound" => {
      edit: [[:drop, :request, { need: :logger_led }]],
      findings: [[:required_app_device_refused, { a: :logger, n: 2, d: :logger_led, x: :need_unbound }]]
    },
    # The board prints no D77.
    "request_finds_no_entry" => {
      edit: [[:set, :request, { need: :logger_led }, { name: "D77" }]],
      findings: [[:required_app_device_refused, { a: :logger, n: 2, d: :logger_led, x: :request_finds_no_entry }]]
    },
    # The board has D8 as an input alone.
    "request_finds_no_entry_of_its_kind" => {
      edit: [[:set, :request, { need: :logger_led }, { name: "D8" }]],
      findings: [[:required_app_device_refused, { a: :logger, n: 2, d: :logger_led, x: :request_finds_no_entry }]]
    },
    # The board has the LED, and policy does not let logger name it.
    "required_app_device_refused" => {
      edit: [[:drop, :device_choice, { app: :logger, entry: :led_out }]],
      findings: [[:required_app_device_refused, { a: :logger, n: 2, d: :logger_led, x: :request_finds_no_entry }]]
    },
    # Logger asks for the console's UART, which policy lets it name.
    "requested_value_refused" => {
      edit: [[:add, BUS_STRING], [:add, POLICY_STATES],
             [:add, "stated_string(need: :logger_clock, by: :request, parameter: 0, bytes: 1)."]],
      findings: [[:required_app_device_refused, { a: :logger, n: 2, d: :logger_clock, x: :requested_value_refused }]]
    },
    # What a check refuses is stated of a unit without one.
    "check_refuses_apart" => {
      edit: [[:add, "check_refuses(need: :logger_clock, beside: :sensor_thermo)."]],
      findings: [[:check_refuses_apart, { d: :logger_clock, c: :sensor_thermo }]]
    },
    # The board's check refuses logger's part beside sensor's.
    "unit_check_refused" => {
      edit: [[:add, "checked_unit(unit: :i2c0). check_refuses(need: :logger_clock, beside: :sensor_thermo)."]],
      findings: [[:required_app_device_refused, { a: :logger, n: 2, d: :logger_clock, x: :unit_check_refused }]]
    },
    "firmware_unit_requested" => {
      edit: [[:set, :need, { id: :logger_led }, { kind: "Stream.writer" }],
             [:set, :request, { need: :logger_led }, { name: "UART0" }]],
      findings: [[:required_app_device_refused, { a: :logger, n: 2, d: :logger_led, x: :firmware_unit_requested }]]
    },
    # Logger asks for D2, a line of the bus that policy gives sensor.
    "requested_pin_in_use" => {
      edit: [[:set, :request, { need: :logger_led }, { name: "D2" }]],
      findings: [[:required_app_device_refused, { a: :logger, n: 2, d: :logger_led, x: :requested_pin_in_use }]]
    },
    # Logger asks for a pin of the firmware's console.
    "requested_pin_in_use_firmware" => {
      edit: [[:set, :request, { need: :logger_led }, { name: "D0" }]],
      findings: [[:required_app_device_refused, { a: :logger, n: 2, d: :logger_led, x: :requested_pin_in_use }]]
    },
    # Logger asks for D7 as an input; sensor, loaded first, asked for it as
    # an output.
    "requested_pin_in_use_by_request" => {
      edit: [[:set, :need, { id: :logger_led }, { kind: "Pin.input" }],
             [:set, :request, { need: :logger_led }, { name: "D7" }]],
      findings: [[:required_app_device_refused, { a: :logger, n: 2, d: :logger_led, x: :requested_pin_in_use }]]
    },
    # The bus has one place, which policy gave to sensor. The addresses
    # differ.
    "requested_places_taken" => {
      edit: [[:set, :board_entry, { id: :i2c0 }, { places: 1 }]],
      findings: [[:required_app_device_refused, { a: :logger, n: 2, d: :logger_clock, x: :requested_places_taken }]]
    },
    # Both apps ask for the output D7.
    "requested_places_taken_by_request" => {
      edit: [[:set, :request, { need: :logger_led }, { name: "D7" }]],
      findings: [[:required_app_device_refused, { a: :logger, n: 2, d: :logger_led, x: :requested_places_taken }]]
    },
    # Logger asks for the address that policy gave sensor. The bus has a
    # place left.
    "requested_identity_in_use" => {
      edit: [[:set, :request, { need: :logger_clock }, { identity: "0x48" }]],
      findings: [[:required_app_device_refused, { a: :logger, n: 2, d: :logger_clock, x: :requested_identity_in_use }]]
    },
    # Two needs of logger ask for one address.
    "requested_identity_in_use_by_request" => {
      edit: [[:set, :board_entry, { id: :i2c0 }, { places: 3 }],
             [:set, :need, { id: :logger_led }, { kind: "I2c.device" }],
             [:set, :request, { need: :logger_led }, { name: "I2C0", identity: "0x68" }]],
      findings: [[:required_app_device_refused, { a: :logger, n: 2, d: :logger_led, x: :requested_identity_in_use }]]
    },
    # A report. Both apps are optional, and logger asks for D77.
    "optional_app_device_refused" => {
      edit: [[:set, :entry, { app: :sensor }, { required: :false }],
             [:set, :entry, { app: :logger }, { required: :false }],
             [:set, :request, { need: :logger_led }, { name: "D77" }]],
      findings: [[:optional_app_device_refused, { a: :logger, d: :logger_led, x: :request_finds_no_entry }]]
    },
    # The engine has one app slot and the selection two entries.
    "selection_exceeds_app_slots" => {
      edit: [[:set, :engine_config, { name: :app_slots }, { value: 1 }]],
      findings: [[:selection_exceeds_app_slots, { s: 1, n: 2 }]]
    },
    # The manifest gives the number 2, logger's, to an endpoint.
    "number_names_endpoint" => {
      edit: [[:add, "endpoint(id: :host_exit, number: 2)."]],
      findings: [[:number_names_endpoint, { a: :logger, n: 2, e: :host_exit }]]
    },
    # Logger's policy lists 256 bindings of devices, one past the bound, each
    # of a need of its image.
    "policy_list_past_bound" => {
      edit: [[:add, (1..256).map { |n| <<~FACTS }.join]],
        board_unit(id: :spare_#{n}, firmware: :false).
        board_entry(id: :spare_#{n}, name: "SPARE#{n}", kind: "Pin.output", unit: :spare_#{n}, places: 1).
        need(id: :logger_spare_#{n}, app: :logger, name: :spare_#{n}, owner: :field, index: #{n + 1}, kind: "Pin.output").
        device_binding(need: :logger_spare_#{n}, owner: :field, entry: :spare_#{n}, identity: "", item: #{n}).
      FACTS
      findings: [[:policy_list_past_bound, { a: :logger, l: :grants, n: 256, m: 255 }]]
    },
    # Sensor's policy has a heap ceiling of 2,048 bytes, and its parser's
    # heap is 4,096. The image is refused as it is, never shrunk.
    "figure_above_ceiling" => {
      edit: [[:add, "ceiling(app: :sensor, figure: :heap_space_bytes, value: 2048)."]],
      findings: [[:figure_above_ceiling, { a: :sensor, f: :heap_space_bytes, c: 2048, v: 4096 }]]
    },
    # Logger's manifest leaves its cap out, so it is uncapped, and its
    # policy has a finite cap ceiling.
    "figure_above_ceiling_absent_cap" => {
      edit: [[:drop, :app_cap, { app: :logger }],
             [:add, "ceiling(app: :logger, figure: :cap, value: 2048)."]],
      findings: [[:figure_above_ceiling, { a: :logger, c: 2048 }]]
    },
    "fuel_cap_below_maxstep" => {
      edit: [[:set, :app_cap, { app: :logger }, { fuel_per_period: 8 }]],
      findings: [[:fuel_cap_below_maxstep, { a: :logger, f: 8, s: 16 }]]
    },
    # The host gives 4,096 fuel in a period in one grant. The caps, 5,120,
    # and the turn in flight, 512, exceed it less one fragment of 15.
    "caps_exceed_host_fuel" => {
      edit: [[:set, :host_window, {}, { fuel_per_period: 4096 }]],
      findings: [[:caps_exceed_host_fuel, { c: 5120, q: 512, x: 15, f: 4096 }]]
    },
    # One process started and two slots: both started at admission and
    # spawned.
    "class_started_and_spawned" => {
      edit: [[:set, :process, { id: :logger_main }, { slots: 2 }]],
      findings: [[:class_started_and_spawned, { p: :logger_main, s: 1, n: 2 }]]
    },
    # The worker class is created by spawn (start = 0) and asks to be
    # restarted after a fault. It gets the restart bound a class that
    # restarts needs.
    "spawned_class_restarts" => {
      edit: [[:set, :process, { id: :sensor_worker }, { on_fault: :restart }],
             [:add, "restart_bound(process: :sensor_worker, limit: 5, window_ms: 60000)."]],
      findings: [[:spawned_class_restarts, { p: :sensor_worker, f: :restart }]]
    },
    # The same class asks to be restarted when it returns: the second
    # constraint of the label, which binds no `f`.
    "spawned_class_restarts_on_exit" => {
      edit: [[:set, :process, { id: :sensor_worker }, { on_exit: :restart }],
             [:add, "restart_bound(process: :sensor_worker, limit: 5, window_ms: 60000)."]],
      findings: [[:spawned_class_restarts, { p: :sensor_worker }]]
    },
    # logger_main restarts after a fault.
    "restart_bound_missing" => {
      edit: [[:drop, :restart_bound, { process: :logger_main }]],
      findings: [[:restart_bound_missing, { p: :logger_main }]]
    },
    "heap_space_misaligned" => {
      edit: [[:set, :process, { id: :sensor_parser }, { heap_space_bytes: 4098 }]],
      findings: [[:heap_space_misaligned, { p: :sensor_parser, h: 4098, a: 4 }]]
    },
    # The heap that a class had before it shared.
    "heap_not_the_share" => {
      edit: [[:add, "heap_left_out(process: :sensor_parser)."]],
      findings: [[:heap_not_the_share, { p: :sensor_parser, a: :sensor, h: 4096, s: 83_200 }]]
    },
    # The route samples is bound to logger_writer, which is no service.
    "binding_target_unknown" => {
      edit: [[:set, :binding, { route: :sensor_samples }, { target: :logger_writer }]],
      findings: [[:binding_target_unknown, { r: :sensor_samples, p: :logger_writer }]]
    },
    # The route samples is bound to the endpoint host_log, which the
    # manifest lacks: a catalog built for another board.
    "binding_target_unknown_endpoint" => {
      edit: [[:set, :binding, { route: :sensor_samples }, { kind: :endpoint, target: :host_log }]],
      findings: [[:binding_target_unknown, { r: :sensor_samples, e: :host_log }]]
    },
    # The logger's mailbox takes a type that carries no canonical form: the
    # author made it for messages of the logger's own processes.
    "binding_target_without_form" => {
      edit: [[:add, "message_type(id: :logger_inner, largest_encoding: 24)."],
             [:set, :mailbox_message, { process: :logger_main }, { type: :logger_inner }]],
      findings: [[:binding_target_unknown, { r: :sensor_samples, p: :logger_main, t: :logger_inner }]]
    },
    # A report. The required sensor's route is bound to the optional
    # logger, which fits here; a load that leaves logger out closes it.
    "required_route_may_close" => {
      edit: [[:set, :entry, { app: :logger }, { required: :false }]],
      findings: [[:required_route_may_close, { r: :sensor_samples, a: :sensor, b: :logger }]]
    },
    # A report. The board declares a recovery selection of sensor alone,
    # which leaves out the receiver of sensor's route.
    "required_route_may_close_recovery" => {
      edit: [[:add, <<~FACTS]],
        recovery_selection(id: :maintenance).
        recovery_member(selection: :maintenance, app: :sensor).
      FACTS
      findings: [[:required_route_may_close, { s: :maintenance, a: :sensor, r: :sensor_samples, b: :logger }]]
    },
    # The sender's image has the logger's sample with a field named `reading`
    # where the logger's has `value`: the same shape and size, another
    # canonical form, since names are part of it.
    "route_forms_differ" => {
      edit: [[:add, <<~FACTS],
               message_type(id: :logger_sample_renamed, largest_encoding: 24).
               canonical_form(type: :logger_sample_renamed, form: "{reading : real, seq : u64, time : u64}").
             FACTS
             [:set, :route_message, { route: :sensor_samples }, { type: :logger_sample_renamed }]],
      findings: [[:route_forms_differ, { r: :sensor_samples, s: :logger_sample_renamed, t: :logger_sample,
                                          f: "{reading : real, seq : u64, time : u64}",
                                          g: "{seq : u64, time : u64, value : real}" }]]
    },
    # The parser's event, which no other app sends or takes, sent over a
    # route: the sender's image has no form for it.
    "route_type_without_form" => {
      edit: [[:set, :route_message, { route: :sensor_samples }, { type: :parser_event }]],
      findings: [[:dangling, :route_message, :type, :sensor_samples, :parser_event]]
    },
    # A period of 0 is none, and logger has a cap. Sensor's cap is left out.
    "cap_without_period" => {
      edit: [[:drop, :app_cap, { app: :sensor }],
             [:set, :engine_config, { name: :period_ms }, { value: 0 }]],
      findings: [[:cap_without_period, { a: :logger }]]
    },
    # The largest record of the logger's mailbox type, 12 bytes of framing
    # and 24 of message, in a ring of 24 with no registrations. The message
    # is within the limit of 64 bytes.
    "record_exceeds_mailbox" => {
      edit: [[:set, :process, { id: :logger_main }, { mailbox_bytes: 24, registrations: 0 }]],
      findings: [[:record_exceeds_mailbox, { p: :logger_main, k: :message, n: 36, u: 24 }]]
    },
    # The same record in a ring of 40 less three 4-byte markers. Without the
    # markers the 40 bytes would hold it.
    "record_exceeds_mailbox_markers" => {
      edit: [[:set, :process, { id: :logger_main }, { mailbox_bytes: 40, registrations: 3 }]],
      findings: [[:record_exceeds_mailbox, { p: :logger_main, k: :message, n: 36, u: 28 }]]
    },
    # The worker's ring of 56 holds the largest record of its message type
    # (28 bytes) and not the argument record spawn writes first (12 + 48).
    "record_exceeds_mailbox_argument" => {
      edit: [[:set, :process, { id: :sensor_worker }, { mailbox_bytes: 56 }]],
      findings: [[:record_exceeds_mailbox, { p: :sensor_worker, k: :argument, n: 60, u: 56 }]]
    },
    # Two declaration checks of spawn_argument, beside the record checks
    # they feed. A spawned class whose image gives no argument type.
    "spawn_argument_missing" => {
      edit: [[:drop, :spawn_argument, { process: :sensor_worker }]],
      findings: [[:missing, :spawn_argument, { process: :sensor_worker }]]
    },
    # A started class starts with unit and has no argument record.
    "spawn_argument_of_started_class" => {
      edit: [[:add, "spawn_argument(process: :logger_main, type: :worker_order)."]],
      findings: [[:dangling, :spawn_argument, :process, :logger_main, :logger_main]]
    },
    # restart_limit is 1 to 16: past the upper end, and below the lower.
    "restart_limit_out_of_range" => {
      edit: [[:set, :restart_bound, { process: :logger_main }, { limit: 17 }]],
      findings: [[:restart_limit_out_of_range, { p: :logger_main, n: 17, m: 16 }]]
    },
    "restart_limit_out_of_range_zero" => {
      edit: [[:set, :restart_bound, { process: :logger_main }, { limit: 0 }]],
      findings: [[:restart_limit_out_of_range, { p: :logger_main, n: 0, l: 1 }]]
    },
    "restart_window_too_short" => {
      edit: [[:set, :restart_bound, { process: :logger_main }, { window_ms: 0 }]],
      findings: [[:restart_window_too_short, { p: :logger_main, w: 0, l: 1 }]]
    },
    # App sensor gets 65,538 process slots (the parser, 65,535 workers and
    # two helpers) and a class of 65,535 registration slots: 65,538 x
    # 65,535 identities, 65,534 more than a word holds. The parser's ring
    # keeps room for its markers and the arenas are widened, so that only
    # the word fires.
    "slot_identities_exceed_word" => {
      edit: [[:set, :process, { id: :sensor_worker }, { slots: 65_535 }],
             [:set, :process, { id: :sensor_parser }, { registrations: 65_535, mailbox_bytes: 262_656 }],
             [:add, <<~FACTS],
               process(id: :sensor_helper, app: :sensor, name: :helper, entry: "Helper.main",
                       start: 0, slots: 2, memory: :normal, heap_space_bytes: 1024,
                       stack_bytes: 512, scratch_bytes: 256, mailbox_bytes: 128,
                       registrations: 0, on_fault: :stop, on_exit: :stop).
               mailbox_message(process: :sensor_helper, type: :worker_job).
               spawn_argument(process: :sensor_helper, type: :worker_order).
             FACTS
             [:set, :arena, { memory: :fast }, { bytes: 4_294_967_295 }],
             [:set, :arena, { memory: :normal }, { bytes: 4_294_967_295 }]],
      findings: [[:slot_identities_exceed_word, { a: :sensor, n: 65_538 * 65_535, v: 2**32 }]]
    }
  }.freeze

  def database(name)
    PROGRAM.database(files: [File.join(DIR, "cases", "#{name}.dl")])
  end

  # The manifest example with the edit of one broken case.
  def broken(name) = edited(BROKEN.fetch(name).fetch(:edit), "broken_#{name}")

  def edited(steps, name, base = database("manifest_example"))
    steps.reduce(base) do |db, step|
      case step
      in [:set, relation, key, changes]
        row = db.fetch(relation, **key)
        db.replace(row, row.with(**changes))
      in [:drop, relation, key]
        db.without(db.fetch(relation, **key))
      in [:add, facts]
        db.with(text: facts, name: name)
      end
    end
  end

  # A finding as plain data: a violation as its label and bindings, a
  # declaration finding as its kind, relation and what identifies it.
  def summary(finding)
    case finding
    in Strata::Violation[label:, bindings:]
      [label, bindings]
    in Strata::Missing[relation:, key:]
      [:missing, relation, key]
    in Strata::Duplicate[relation:, key:]
      [:duplicate, relation, key]
    in Strata::Misfit[row:, column:]
      [:misfit, row.class.relation.name, column, row.to_h.values.first, row.to_h.fetch(column)]
    in Strata::Dangling[row:, columns: [column]]
      [:dangling, row.class.relation.name, column, row.to_h.values.first, row.to_h.fetch(column)]
    in Strata::Dangling[row:, columns:, target:]
      [:dangling, row.class.relation.name, target, row.to_h.slice(*columns)]
    else
      [:other, finding.to_s]
    end
  end

  def findings(database)
    database.check.findings.map { summary(_1) }
  end

  CLEAN.each do |name|
    define_method(:"test_#{name}_has_no_findings") do
      assert_equal [], findings(database(name))
    end
  end

  BROKEN.each do |name, expected|
    define_method(:"test_broken_#{name}") do
      assert_equal expected.fetch(:findings), findings(broken(name))
    end
  end

  def test_every_case_file_is_tested
    files = Dir[File.join(DIR, "cases", "*.dl")].map { File.basename(_1, ".dl") }
    assert_equal CLEAN.sort, files.sort
  end

  # A constraint that has never fired proves nothing. Every label has a
  # case named after it that holds it, and a case in which it is the only
  # finding, so no constraint holds only in the company of another. The
  # labels binding_target_unknown, figure_above_ceiling, required_route_may_close,
  # spawned_class_restarts and restart_limit_out_of_range each name two
  # or three constraints that bind different variables, so a label needs as many
  # cases, told apart by the variables bound, as it has constraints.
  def test_every_constraint_fires_alone
    constraints = File.read(RULES).scan(/^forbid ([a-z0-9_]+)/).flatten.map(&:to_sym).tally
    assert_equal 33, constraints.size
    assert_equal(
      {
        binding_target_unknown: 3, figure_above_ceiling: 2, required_route_may_close: 2,
        spawned_class_restarts: 2, restart_limit_out_of_range: 2
      },
      constraints.reject { |_, count| count == 1 }
    )
    alone = BROKEN.values.map { _1.fetch(:findings) }.select { _1.size == 1 }.map(&:first)
    constraints.each do |label, count|
      assert BROKEN.key?(label.to_s), "no case named after #{label}"
      assert_includes BROKEN.fetch(label.to_s).fetch(:findings).map(&:first), label
      variables = alone.select { _1.first == label }.map { _1.last.keys }.uniq
      assert_operator variables.size, :>=, count, "a constraint of #{label} never fires alone"
    end
  end

  # The constraints a load does not run as this specification's rules: the
  # image's rules, which the build checks here on the manifests and the
  # image checks at load in its header and body; the reports of the
  # planning tool; and the arena check of the configuration alone, which no
  # entry decides.
  BUILD_ONLY = %i[
    class_started_and_spawned spawned_class_restarts restart_bound_missing
    restart_limit_out_of_range restart_window_too_short heap_space_misaligned heap_not_the_share
    process_block_too_large slot_identities_exceed_word record_exceeds_mailbox
    fuel_cap_below_maxstep route_forms_differ
    optional_app_left_out required_route_may_close caps_exceed_host_fuel
    arena_overcommitted check_refuses_apart
  ].freeze

  # Every other constraint is a rule of the load and has its place in the
  # one order, or is the outcome of rules that have: of capacity_exceeded,
  # and of the rules on a need that policy leaves open.
  OUTCOMES = %i[required_app_does_not_fit required_app_device_refused optional_app_device_refused].freeze
  NEED_RULES = %i[
    setting_not_admitted need_unbound request_finds_no_entry requested_value_refused firmware_unit_requested
    requested_pin_in_use requested_places_taken requested_identity_in_use unit_check_refused
  ].freeze

  def test_every_load_rule_has_its_phase
    labels = File.read(RULES).scan(/^forbid ([a-z0-9_]+)/).flatten.map(&:to_sym).uniq
    rules = database("manifest_example").check!.rows(:load_rule).map(&:rule)
    assert_equal [], labels - BUILD_ONLY - rules - OUTCOMES
    assert_includes rules, :capacity_exceeded
    assert_equal [], NEED_RULES - rules
  end

  # Each rule on a need has a case named after it in which it is the one rule
  # broken, and no refusal of a need states another rule.
  def test_every_rule_on_a_need_fires_alone
    stated = File.read(RULES).scan(/^(?:request_barred|request_clash|device_refusal)\(.*rule: :(\w+)\) if/).flatten
    assert_equal NEED_RULES.sort, stated.map(&:to_sym).uniq.sort
    NEED_RULES.each do |rule|
      assert_equal([rule], BROKEN.fetch(rule.to_s).fetch(:findings).map { |_, bindings| bindings[:x] })
    end
  end

  # --- The record of what is bound ------------------------------------------

  BOTH_OPTIONAL = [[:set, :entry, { app: :sensor }, { required: :false }],
                   [:set, :entry, { app: :logger }, { required: :false }]].freeze
  LOGGER_ASKS_D7 = [:set, :request, { need: :logger_led }, { name: "D7" }].freeze
  SENSOR_ASKS_D77 = [:add, <<~FACTS].freeze
    need(id: :sensor_fan, app: :sensor, name: :fan, owner: :field, index: 2, kind: "Pin.output").
    request(need: :sensor_fan, name: "D77", identity: "").
  FACTS

  # The specification with each admitted app as a finding too, since the rows
  # of a configuration with findings cannot be read otherwise: an app that is
  # neither admitted nor refused would show in nothing.
  ADMISSIONS = Strata.program(files: [POLICY, RULES], text: "forbid admits if admitted(app: a).")

  def edited_findings(*steps)
    findings(edited(steps, "record", ADMISSIONS.database(files: [File.join(DIR, "cases", "manifest_example.dl")])))
  end

  def admits(*apps) = apps.map { [:admits, { a: _1 }] }

  # What the clean example binds: policy's thermometer beside logger's clock
  # on one bus, and the two outputs.
  def test_requests_are_bound_in_load_order
    model = database("manifest_example").check!
    assert_equal({ 1 => :sensor_power, 2 => :logger_clock, 3 => :logger_led },
                 model.rows(:request_step).to_h { [_1.step, _1.need] })
    assert_equal [1, 2, 3], model.rows(:request_bound).map(&:step).sort
  end

  # An optional app refused for its last need gives back the pin that an
  # earlier request of it took, and takes no memory: beside it logger would
  # not fit this arena (optional_apps_fit_in_order).
  def test_refused_app_gives_back_its_requests
    assert_equal [[:optional_app_device_refused, { a: :sensor, d: :sensor_fan, x: :request_finds_no_entry }],
                  *admits(:logger)],
                 edited_findings(*BOTH_OPTIONAL, LOGGER_ASKS_D7, SENSOR_ASKS_D77,
                                 [:set, :arena, { memory: :normal }, { bytes: 20_480 }])
  end

  # So does one that is left out for its memory.
  def test_app_that_does_not_fit_gives_back_its_requests
    left_out = [:optional_app_left_out, { a: :sensor, m: :fast, u: 8608, s: 8192 }]
    small = [:set, :arena, { memory: :fast }, { bytes: 8192 }]
    assert_equal [left_out, *admits(:logger)], edited_findings(*BOTH_OPTIONAL, LOGGER_ASKS_D7, small)
    # Policy's binding stands though its app is left out.
    assert_equal [left_out, [:optional_app_device_refused, { a: :logger, d: :logger_clock, x: :requested_identity_in_use }]],
                 edited_findings(*BOTH_OPTIONAL, [:set, :request, { need: :logger_clock }, { identity: "0x48" }], small)
  end

  # --- Strings of bytes -----------------------------------------------------

  # A string is stated for each parameter that is one, and for no other, of a
  # length from the least to the greatest that the entry admits.
  def test_strings_are_held_to_the_entry
    refused = [:required_app_device_refused, { a: :logger, n: 2, d: :logger_clock, x: :requested_value_refused }]
    { 1 => [refused], 2 => [], 4 => [], 5 => [refused] }.each do |bytes, expected|
      asks = [:add, "stated_string(need: :logger_clock, by: :request, parameter: 0, bytes: #{bytes})."]
      assert_equal expected + admits(*(expected.empty? ? %i[sensor logger] : [:sensor])).sort_by(&:to_s),
                   edited_findings([:add, BUS_STRING], [:add, POLICY_STATES], asks), bytes
    end
    assert_equal [refused, *admits(:sensor)], edited_findings([:add, BUS_STRING], [:add, POLICY_STATES])
    number = [:add, "stated_string(need: :logger_clock, by: :request, parameter: 0, bytes: 2)."]
    assert_equal [refused, *admits(:sensor)], edited_findings(number)
  end

  # Two identities that are strings of one length: refused where every byte is
  # equal, and admitted where one differs.
  def test_an_identity_is_compared_by_its_bytes
    policys = [:set, :device_binding, { need: :sensor_thermo }, { identity: "00ff" }]
    asks = ->(bytes) { [:set, :request, { need: :logger_clock }, { identity: bytes }] }
    assert_equal admits(:logger, :sensor), edited_findings(policys, asks.("00fe"))
    assert_equal [[:required_app_device_refused, { a: :logger, n: 2, d: :logger_clock, x: :requested_identity_in_use }],
                  *admits(:sensor)], edited_findings(policys, asks.("00ff"))
  end

  # The record's room: the two places of the bus, each with the greatest
  # length of both strings, 23 bytes in all, which take 24.
  def test_string_room
    second = "entry_string(entry: :i2c0, parameter: 3, least: 0, greatest: 19)."
    model = edited([[:add, "#{BUS_STRING} #{second}"],
                    [:add, %w[policy request].zip(%w[sensor_thermo logger_clock]).map { |by, need|
                      "stated_string(need: :#{need}, by: :#{by}, parameter: 0, bytes: 2). " \
                        "stated_string(need: :#{need}, by: :#{by}, parameter: 3, bytes: 0)."
                    }.join("\n")]], "room").check!
    room = model.rows(:string_room).to_h { [_1.entry, _1.bytes] }
    assert_equal 48, room.fetch(:i2c0)
    assert_equal 0, room.fetch(:led_out)
  end

  # --- Settings -------------------------------------------------------------

  # A setting is bound as a field's need is, by its request or by a binding
  # that names the app as its owner, and may have a field's name.
  def test_settings_are_bound
    kind = [:set, :device_kind, { id: "Pin.output" }, { setting: :true }]
    setting = [:set, :need, { id: :logger_led }, { owner: :app, name: :clock }]
    binding = [:add, %(device_binding(need: :logger_led, owner: :app, entry: :led_out, identity: "", item: 1).)]
    assert_equal admits(:logger, :sensor), edited_findings(kind, setting)
    assert_equal admits(:logger, :sensor), edited_findings(kind, setting, binding)
  end

  # An app refused for a setting is left out as for any need and holds nothing:
  # the pin that it asked for goes to the app after it, whoever bound the setting.
  def test_an_app_refused_for_a_setting_holds_nothing
    { sensor_power: [], sensor_thermo: [[:set, :device_binding, { need: :sensor_thermo }, { owner: :app }]] }.each do |need, steps|
      assert_equal [[:optional_app_device_refused, { a: :sensor, d: need, x: :setting_not_admitted }], *admits(:logger)],
                   edited_findings(*BOTH_OPTIONAL, LOGGER_ASKS_D7, [:set, :need, { id: need }, { owner: :app }], *steps), need
    end
  end

  # --- A unit's check -------------------------------------------------------

  CHECKED_BUS = [:add, "checked_unit(unit: :i2c0). check_refuses(need: :sensor_thermo, beside: :logger_clock)."].freeze

  # The specification with what the check of a unit is handed as findings.
  HANDED = <<~DL
    forbid handed if effective_binding(rank: n, need: d, by: x).
  DL

  def handed(*steps, text: "")
    checked = Strata.program(files: [POLICY, RULES], text: "#{HANDED}#{text}")
    findings(edited(steps, "handed", checked.database(files: [File.join(DIR, "cases", "manifest_example.dl")])))
  end

  # A check is handed the bindings at its unit's entries, policy's and a
  # request's, of the app it judges and of the admitted ones before it.
  def test_a_check_is_handed_the_effective_bindings
    unit = [:add, "checked_unit(unit: :i2c0)."]
    assert_equal [[:handed, { n: 1, d: :sensor_thermo, x: :policy }],
                  [:handed, { n: 2, d: :logger_clock, x: :request }],
                  [:handed, { n: 2, d: :sensor_thermo, x: :policy }]], handed(unit).sort_by(&:to_s)
  end

  # Whichever app is judged later is the one refused, and a check that
  # refuses a binding for itself refuses its app.
  def test_a_check_refuses_the_app_it_judges
    refused = [:required_app_device_refused, { a: :logger, n: 2, d: :logger_clock, x: :unit_check_refused }]
    assert_equal [refused, *admits(:sensor)], edited_findings(CHECKED_BUS)
    itself = [:add, "checked_unit(unit: :i2c0). check_refuses(need: :logger_clock, beside: :logger_clock)."]
    assert_equal [refused, *admits(:sensor)], edited_findings(itself)
  end

  # Two needs of one app, and two pairs beside an app that was left out.
  def test_a_check_judges_every_pair
    part = [[:set, :board_entry, { id: :i2c0 }, { places: 3 }], [:set, :need, { id: :logger_led }, { kind: "I2c.device" }],
            [:set, :request, { need: :logger_led }, { name: "I2C0", identity: "0x20" }]]
    within = [:add, "checked_unit(unit: :i2c0). check_refuses(need: :logger_led, beside: :logger_clock)."]
    refused = %i[logger_clock logger_led].map { [:required_app_device_refused, { a: :logger, n: 2, d: _1, x: :unit_check_refused }] }
    assert_equal [*refused, *admits(:sensor)], edited_findings(*part, within)
    beside = [:add, "checked_unit(unit: :i2c0). check_refuses(need: :logger_led, beside: :sensor_thermo). " \
                    "check_refuses(need: :logger_clock, beside: :sensor_thermo)."]
    assert_equal [[:optional_app_left_out, { a: :sensor, m: :fast, u: 8608, s: 8192 }], *admits(:logger)],
                 edited_findings(*BOTH_OPTIONAL, *part, beside, [:set, :arena, { memory: :fast }, { bytes: 8192 }])
  end

  # Policy keeps a place for an app that was left out, and the check is not
  # handed it: the later app is admitted beside it.
  # Seeded failure: a check handed the record as it stands gets that place too.
  KEPT_PLACE = <<~DL
    effective_binding(rank: n, unit: u, need: d, by: :policy) if
      needs_bound(rank: n), left_out(rank: q), q < n, need_in_force(need: d, rank: q, unit: u, by: :policy).
  DL
  def test_a_check_is_not_handed_a_kept_place
    steps = [*BOTH_OPTIONAL, [:set, :arena, { memory: :fast }, { bytes: 8192 }]]
    left_out = [:optional_app_left_out, { a: :sensor, m: :fast, u: 8608, s: 8192 }]
    assert_equal [left_out, *admits(:logger)], edited_findings(*steps, CHECKED_BUS)
    unit = [:add, "checked_unit(unit: :i2c0)."]
    kept = [:handed, { n: 2, d: :sensor_thermo, x: :policy }]
    refute_includes handed(*steps, unit), kept
    assert_includes handed(*steps, unit, text: KEPT_PLACE), kept
  end

  # The app admitted first keeps the pin: a required app before an optional
  # one, wherever the host lists them.
  def test_required_app_takes_first
    assert_equal [[:optional_app_device_refused, { a: :sensor, d: :sensor_power, x: :requested_places_taken }],
                  *admits(:logger)],
                 edited_findings([:set, :entry, { app: :sensor }, { required: :false }], LOGGER_ASKS_D7)
  end

  # No request takes what policy bound, though its app is loaded first.
  def test_policy_takes_before_any_request
    assert_equal [[:required_app_device_refused, { a: :sensor, n: 1, d: :sensor_power, x: :requested_places_taken }],
                  *admits(:logger)],
                 edited_findings([:add, %(device_binding(need: :logger_led, owner: :field, entry: :d7_out, identity: "", item: 1).)])
  end

  # An app refused for a need is not held against the arenas: its demand
  # would exceed the fast one.
  def test_refused_app_is_not_held_to_capacity
    assert_equal [[:optional_app_device_refused, { a: :sensor, d: :sensor_fan, x: :request_finds_no_entry }],
                  *admits(:logger)],
                 edited_findings(*BOTH_OPTIONAL, SENSOR_ASKS_D77, [:set, :arena, { memory: :fast }, { bytes: 8192 }])
  end

  # The first refusal of a required app refuses the call, and no refusal of a
  # later entry is reported.
  def test_no_refusal_of_a_need_after_the_call_is_refused
    refused = [[:required_app_device_refused, { a: :sensor, n: 1, d: :sensor_fan, x: :request_finds_no_entry }]]
    logger_asks_d77 = [:set, :request, { need: :logger_led }, { name: "D77" }]
    assert_equal refused, edited_findings(SENSOR_ASKS_D77, logger_asks_d77)
    assert_equal [*refused, [:required_route_may_close, { r: :sensor_samples, a: :sensor, b: :logger }]],
                 edited_findings(SENSOR_ASKS_D77, logger_asks_d77, [:set, :entry, { app: :logger }, { required: :false }])
  end

  # Where policy binds a need, its request enters no decision.
  def test_request_of_a_bound_need_is_not_read
    assert_equal admits(:logger, :sensor),
                 edited_findings([:set, :request, { need: :logger_led }, { name: "D77" }],
                                 [:add, %(device_binding(need: :logger_led, owner: :field, entry: :led_out, identity: "", item: 1).)])
  end

  # A request that breaks two rules: the refusal is that of the lower rank,
  # so a bus without a place left says so, whatever the address.
  def test_places_are_refused_before_identities
    refused = { a: :logger, n: 2, d: :logger_clock }
    assert_equal [[:required_app_device_refused, { **refused, x: :requested_identity_in_use }],
                  [:required_app_device_refused, { **refused, x: :requested_places_taken }],
                  *admits(:sensor)],
                 edited_findings([:set, :board_entry, { id: :i2c0 }, { places: 1 }],
                                 [:set, :request, { need: :logger_clock }, { identity: "0x48" }])
    ranks = database("manifest_example").check!.rows(:load_rule).to_h { [_1.rule, _1.rank] }
    assert_operator ranks.fetch(:requested_places_taken), :<, ranks.fetch(:requested_identity_in_use)
    assert_operator ranks.fetch(:places_exceeded), :<, ranks.fetch(:identity_bound_twice)
  end

  # The load order: the required entries in the host's order, then the
  # optional ones. Sensor is listed first and optional, logger second and
  # required, so logger is loaded first.
  def test_load_order_puts_required_first
    db = database("manifest_example")
    sensor = db.fetch(:entry, app: :sensor)
    model = db.replace(sensor, sensor.with(required: :false)).check!
    assert_equal({ logger: 1, sensor: 2 }, model.rows(:load_order).to_h { [_1.app, _1.rank] })
    assert_equal %i[logger sensor], model.rows(:admitted).map(&:app).sort
  end

  # --- The bindings of a load, and the descriptor of a step -----------------

  # A program with binding.dl, and a variant's file if one is named.
  BINDING_PROGRAMS = Hash.new do |programs, variant|
    files = [POLICY, RULES, BINDING, *(File.join(DIR, "variant_#{variant}.dl") unless variant == :design)]
    programs[variant] = Strata.program(files: files)
  end

  # The manifest example with an edit, under binding.dl and a variant.
  def bound(steps, variant: :design)
    edited(steps, "bound", BINDING_PROGRAMS[variant].database(files: [File.join(DIR, "cases", "manifest_example.dl")]))
  end

  def bound_findings(...) = bound(...).check.findings.map { summary(_1) }

  # Sensor's route bound to a service of its own, its parser.
  OWN_SERVICE = [[:set, :binding, { route: :sensor_samples }, { target: :sensor_parser }],
                 [:set, :route_message, { route: :sensor_samples }, { type: :parser_event }]].freeze
  EVENT_FORM = 'canonical_form(type: :parser_event, form: "Parser.event").'

  # The same service with its type as the example has it, which states no
  # form; the route's own type states one.
  OWN_SERVICE_WITHOUT_FORM = [[:set, :binding, { route: :sensor_samples }, { target: :sensor_parser }]].freeze

  # The binding is decided when the later of the two entries is admitted.
  def test_binding_is_decided_at_the_later_entry
    assert_equal [[:sensor_samples, 2]], decided(bound([]))
    receiver_first = bound([[:set, :entry, { app: :sensor }, { position: 3 }]])
    assert_equal [[:sensor_samples, 2]], decided(receiver_first)
    endpoint = bound([[:add, "endpoint(id: :host_log, number: 9)."],
                      [:set, :binding, { route: :sensor_samples }, { kind: :endpoint, target: :host_log }]])
    assert_equal [[:sensor_samples, 1]], decided(endpoint)
  end

  def decided(database) = database.check!.rows(:decided_at).map { [_1.route, _1.rank] }

  # A binding to an app the load leaves out is closed, not undecided.
  def test_binding_to_an_app_left_out_is_closed
    steps = [*BROKEN.fetch("optional_app_left_out").fetch(:edit)]
    assert_empty bound_findings(steps).select { |label,| %i[binding_undecided load_refuses_binding].include?(label) }
  end

  # A route of an app to its own service is decided at its own entry.
  def test_binding_to_an_own_service_is_decided_at_its_own_entry
    steps = [*OWN_SERVICE, [:add, EVENT_FORM]]
    assert_equal [[:sensor_samples, 1]], decided(bound(steps))
    assert_equal [[:binding_undecided, { r: :sensor_samples, a: :sensor }]], bound_findings(steps, variant: :binding_earlier_only)
  end

  # The same with a mailbox that states no form is refused at that entry as
  # a binding to any such mailbox is. The build's own check stands beside
  # the load's.
  def test_binding_to_an_own_service_without_a_form_is_refused
    build = [:binding_target_unknown, { r: :sensor_samples, p: :sensor_parser, t: :parser_event }]
    assert_equal [build, [:load_refuses_binding, { r: :sensor_samples, n: 1, x: :binding_target_unknown, a: :sensor }]],
                 bound_findings(OWN_SERVICE_WITHOUT_FORM)
    assert_equal [build, [:binding_undecided, { r: :sensor_samples, a: :sensor }]],
                 bound_findings(OWN_SERVICE_WITHOUT_FORM, variant: :binding_earlier_only)
  end

  # The load refuses a binding whose forms differ, and one to an endpoint
  # the manifest lacks, by the rule of each, at the entry that decides it.
  def test_load_refuses_a_binding_by_its_rule
    { "route_forms_differ" => [2, :forms_differ, :logger], "binding_target_without_form" => [2, :binding_target_unknown, :logger],
      "binding_target_unknown_endpoint" => [1, :binding_target_unknown, :sensor],
      "binding_target_unknown" => [1, :binding_target_unknown, :sensor] }.each do |name, (rank, rule, app)|
      broken = BROKEN.fetch(name)
      assert_equal [*broken.fetch(:findings), [:load_refuses_binding, { r: :sensor_samples, n: rank, x: rule, a: app }]],
                   bound_findings(broken.fetch(:edit)), name
    end
  end

  # Two images with one form and two numberings. The route carries a string,
  # which sensor's image numbers 1 beside a bytes numbered 0, and logger's
  # numbers 0, so the receiver's number names another type in the sender's
  # image, whose walk checks no text.
  def two_numberings(steps)
    [[:add, <<~FACTS],
      message_type(id: :text, largest_encoding: 60).
      canonical_form(type: :text, form: "string").
      message_type(id: :octets, largest_encoding: 60).
      canonical_form(type: :octets, form: "bytes").
      descriptor(app: :sensor, type: :octets, number: 0).
      descriptor(app: :sensor, type: :text, number: 1).
      descriptor(app: :sensor, type: :parser_event, number: 2).
      descriptor(app: :logger, type: :text, number: 0).
      descriptor(app: :logger, type: :octets, number: 1).
      #{steps}
    FACTS
     [:set, :route_message, { route: :sensor_samples }, { type: :text }],
     [:set, :mailbox_message, { process: :logger_main }, { type: :text }]]
  end

  OWN_NUMBER = "step(id: :own_number, app: :sensor, kind: :send_route, on: :sensor_samples, number: 1)."
  RECEIVERS_NUMBER = "step(id: :receivers_number, app: :sensor, kind: :send_route, on: :sensor_samples, number: 0)."

  # The binding holds by the form, and each step by the number of its own
  # image: the route's for the send, the mailbox's for the receive.
  def test_images_that_number_one_type_differently_bind
    model = bound(two_numberings(<<~FACTS)).check!
      #{OWN_NUMBER}
      step(id: :receive, app: :logger, kind: :receive, on: :logger_main, number: 0).
      step(id: :inside, app: :sensor, kind: :send, on: :sensor_parser, number: 2).
      step(id: :reply, app: :sensor, kind: :reply_send, on: :sensor_parser, number: 2).
    FACTS
    assert_equal [[:sensor_samples, 2]], model.rows(:decided_at).map { [_1.route, _1.rank] }
    assert_equal %i[inside own_number receive reply], model.rows(:step_runs).map(&:step).sort
    assert_empty model.rows(:step_faults).to_a
  end

  # The forbidden sample: a send on that route that names the receiver's
  # number, equal by accident to the number of another type of its own
  # image, faults. So does each other step that names a number its own
  # image gives another type, or none.
  def test_step_naming_another_descriptor_faults
    model = bound(two_numberings(<<~FACTS)).check!
      #{RECEIVERS_NUMBER}
      step(id: :receive, app: :logger, kind: :receive, on: :logger_main, number: 1).
      step(id: :inside, app: :sensor, kind: :send, on: :sensor_parser, number: 1).
      step(id: :reply, app: :sensor, kind: :reply_send, on: :sensor_parser, number: 9).
    FACTS
    assert_empty model.rows(:step_runs).to_a
    assert_equal %i[inside receive receivers_number reply], model.rows(:step_faults).map(&:step).sort
  end

  # The worker's image numbers its mailbox's type 3 and its argument's 4. A
  # spawn is held to the argument and a registration to the mailbox: each
  # runs under its own number and faults under the other's.
  def test_spawn_and_registration_are_held_to_what_they_address
    model = bound(two_numberings(<<~FACTS)).check!
      descriptor(app: :sensor, type: :worker_job, number: 3).
      descriptor(app: :sensor, type: :worker_order, number: 4).
      step(id: :spawn, app: :sensor, kind: :spawn, on: :sensor_worker, number: 4).
      step(id: :register, app: :sensor, kind: :register, on: :sensor_worker, number: 3).
      step(id: :spawn_wrong, app: :sensor, kind: :spawn, on: :sensor_worker, number: 3).
      step(id: :register_wrong, app: :sensor, kind: :register, on: :sensor_worker, number: 4).
    FACTS
    assert_equal %i[register spawn], model.rows(:step_runs).map(&:step).sort
    assert_equal %i[register_wrong spawn_wrong], model.rows(:step_faults).map(&:step).sort
  end

  # Compared with the receiver's number, the forbidden send runs and the
  # legitimate one is refused.
  def test_step_compared_with_the_other_image
    assert_equal [[:step_walks_another_type, { x: :receivers_number }]],
                 bound_findings(two_numberings(RECEIVERS_NUMBER), variant: :step_other_image)
    assert_equal [[:step_refused_wrongly, { x: :own_number }]],
                 bound_findings(two_numberings(OWN_NUMBER), variant: :step_other_image)
  end

  # Two types with one table share a number, and a step may name it for
  # either.
  def test_types_with_one_table_share_a_descriptor
    shared = <<~FACTS
      message_type(id: :label, largest_encoding: 60).
      descriptor(app: :sensor, type: :label, number: 1).
      #{OWN_NUMBER}
    FACTS
    assert_equal [:own_number], bound(two_numberings(shared)).check!.rows(:step_runs).map(&:step)
  end

  def test_step_on_no_endpoint
    step = "step(id: :lost, app: :logger, kind: :send_route, on: :logger_main, number: 0)."
    assert_equal [[:step_on_no_endpoint, { x: :lost, e: :logger_main }]], bound_findings(two_numberings(step))
    foreign = "step(id: :foreign, app: :sensor, kind: :send, on: :logger_main, number: 0)."
    assert_equal [[:step_on_no_endpoint, { x: :foreign, e: :logger_main }]], bound_findings(two_numberings(foreign))
  end

  # The worker's mailbox takes a type that sensor's descriptors leave out.
  def test_endpoint_unnumbered
    step = "step(id: :unnumbered, app: :sensor, kind: :receive, on: :sensor_worker, number: 0)."
    assert_equal [[:endpoint_unnumbered, { e: :sensor_worker, k: :mailbox, a: :sensor, t: :worker_job }]],
                 bound_findings(two_numberings(step))
  end

  # Every constraint of binding.dl is held by one of the tests above.
  def test_every_binding_constraint_has_a_case
    assert_equal %i[binding_undecided endpoint_unnumbered load_refuses_binding step_on_no_endpoint step_refused_wrongly step_walks_another_type],
                 File.read(BINDING).scan(/^forbid ([a-z0-9_]+)/).flatten.map(&:to_sym).sort
  end

  # --- The RAM illustration -------------------------------------------------

  # The lines of the first table, "Heap and collector" split into its four
  # parts, and the start maps the design gives apart from the table.
  PROCESS_LINES = {
    heap: 4096, mark_bitmap: 128, block_table: 128, mark_stack: 256,
    stack: 1536, scratch: 1024, mailbox: 512, registrations: 384, control: 448,
    start_maps: 160
  }.freeze
  COLLECTOR_LINES = %i[heap mark_bitmap block_table mark_stack].freeze

  def test_demo_process_table
    model = database("demo_four_apps").check!
    processes = model.rows(:process).map(&:id)
    assert_equal 8, processes.size
    processes.each do |process|
      lines = model.rows(:process_line, process:).to_h { [_1.line, _1.bytes] }
      assert_equal PROCESS_LINES, lines, process
      # "Heap and collector | 4,608"; "Process total | 8,512"; and "start
      # maps ... 160 bytes for the process above".
      assert_equal 4608, lines.slice(*COLLECTOR_LINES).values.sum
      assert_equal 8512, lines.except(:start_maps).values.sum
      block = model.fetch(:process_block, process:)
      assert_equal [1, 8672, 8672], [block.slots, block.block_bytes, block.reserved_bytes]
    end
    assert_equal 1280, processes.sum { model.fetch(:process_line, process: _1, line: :start_maps).bytes }
  end

  def test_demo_app_table
    model = database("demo_four_apps").check!
    apps = model.rows(:app).map(&:id)
    assert_equal %i[console control sensor telemetry], apps
    # The restart history of each app, 8 bytes a time: two classes of one
    # slot that restart, each with a limit of five, and in control a limit
    # of three for its loop. The illustration states no restart policies.
    history = { console: 80, control: 64, sensor: 80, telemetry: 80 }
    apps.each do |app|
      lines = model.rows(:app_line, app:).to_h { [_1.line, _1.bytes] }
      assert_equal(
        { processes: 17_344, app_control: 1536, request_metadata: 512, guard: 384,
          restart_history: history.fetch(app) },
        lines, app
      )
      # "Total | 19,456 | 19 KiB per app", without the two processes' start
      # maps and the restart history.
      assert_equal 19 * KIB, model.fetch(:app_total, app:).bytes - 2 * 160 - history.fetch(app)
    end
    # "Four apps take 76 KiB", 1,280 bytes of start maps and 304 of restart
    # history.
    assert_equal 76 * KIB + 1280 + 304, model.rows(:app_total).sum(&:bytes)
  end

  def test_demo_engine_lines
    model = database("demo_four_apps").check!
    assert_equal(
      { engine: 8 * KIB, pools: 8 * KIB, diagnostics: 8 * KIB },
      model.rows(:engine_part).to_h { [_1.part, _1.bytes] }
    )
    assert_equal(
      {
        engine_tables: [:normal, 7424], transfer_records: [:dma, 384],
        doorbells: [:normal, 384],
        pool_blocks: [:dma, 16 * 256 + 4 * 768], pool_metadata: [:normal, 1024],
        diagnostics: [:normal, 6144], loader_scratch: [:normal, 2048]
      },
      model.rows(:engine_line).to_h { [_1.line, [_1.memory, _1.bytes]] }
    )
  end

  def test_demo_arenas_and_total
    model = database("demo_four_apps").check!
    assert_equal(
      {
        fast: [34_688, 34_688, 0, 34_688],
        normal: [88_832, 44_720, 17_024, 61_744],
        dma: [7552, 0, 7552, 7552]
      },
      model.rows(:arena_ledger).to_h { [_1.memory, [_1.capacity, _1.apps, _1.engine, _1.reserved]] }
    )
    # "That total is the sum over the arenas."
    # "for 100 KiB in total", and with the start maps "26.75 KiB of the
    # envelope unassigned", of which this case's restart histories take 304.
    total = model.fetch(:ledger_total)
    assert_equal [128 * KIB, 100 * KIB + 1280 + 304], [total.capacity, total.reserved]
    assert_equal 26.75 * KIB, total.capacity - total.reserved + 304
    # Every app is admitted, in the order the host lists them, and what is
    # left of each arena once the engine-wide lines are reserved.
    assert_equal(
      { sensor: 1, control: 2, telemetry: 3, console: 4 },
      model.rows(:admitted).to_h { [_1.app, _1.rank] }
    )
    assert_equal(
      { fast: 34_688, normal: 71_808, dma: 0 },
      model.rows(:arena_supply).to_h { [_1.memory, _1.supply] }
    )
    # Per app and memory class, as the planning report prints it.
    assert_equal(
      {
        %i[console normal] => 19_856, %i[control fast] => 17_344,
        %i[control normal] => 2496, %i[sensor fast] => 17_344,
        %i[sensor normal] => 2512, %i[telemetry normal] => 19_856
      },
      model.rows(:app_memory).to_h { [[_1.app, _1.memory], _1.bytes] }
    )
  end

  def test_demo_objects_and_routes
    model = database("demo_four_apps").check!
    # A 4,096-byte heap holds the largest object, 1,024 bytes of
    # payload and its 4-byte header.
    assert_equal [1028], model.rows(:heap_object_ledger).map(&:largest_object_bytes).uniq
    assert_equal 8, model.rows(:heap_object_ledger).size
    # Both sides' largest encodings and limits of every route.
    assert_equal(
      {
        console_commands: [32, 32, 64, 64], control_log: [64, 64, 64, 64],
        control_status: [48, 48, 64, 64], sensor_samples: [24, 24, 64, 64],
        telemetry_commands: [32, 32, 64, 64]
      },
      model.rows(:route_ledger).to_h do
        [_1.route, [_1.sender_largest, _1.receiver_largest, _1.sender_limit, _1.receiver_limit]]
      end
    )
    # "16 bytes are set aside for the markers of the four registrations":
    # every ring of 512 has 496 usable bytes.
    assert_equal [496], model.rows(:mailbox_capacity).map(&:usable).uniq
  end

  # The halt figure of every demo app, two slots each. The started slot of
  # control's class that restarts the app may ask for three restarts in a
  # period of 10 ms (a window of a minute): three traversals, one
  # escalation and one carried from an earlier period, two tranches each.
  def test_demo_halt_figures
    plain = { restart_halts: 0, escalation: 1, traversals: 2, tranches: 4, tranches_per_host_stop: 2 }
    assert_equal(
      {
        console: plain, sensor: plain, telemetry: plain,
        control: { restart_halts: 3, escalation: 1, traversals: 5, tranches: 10, tranches_per_host_stop: 2 }
      },
      halts(database("demo_four_apps"))
    )
  end

  # A message's bytes lie in whole words behind each registration's state.
  def test_registration_holds_the_limit_in_whole_words
    { 61 => 384, 65 => 400 }.each do |limit, bytes|
      model = edited([[:set, :app, { id: :sensor }, { max_message_bytes: limit }]], "limit_#{limit}",
                     database("single_process")).check!
      assert_equal bytes, model.fetch(:process_line, process: :sensor_main, line: :registrations).bytes
    end
  end

  # --- The RAM illustration, Sensitivity -----------------------------------

  def test_single_process_variant
    model = database("single_process").check!
    lines = model.rows(:process_line, process: :sensor_main).to_h { [_1.line, _1.bytes] }
    assert_equal(
      PROCESS_LINES.merge(heap: 8 * KIB, mark_bitmap: 256, block_table: 256, start_maps: 288),
      lines
    )
    assert_equal 13_152, model.fetch(:process_block, process: :sensor_main).reserved_bytes

    lines = model.rows(:app_line, app: :sensor).to_h { [_1.line, _1.bytes] }
    assert_equal(
      { processes: 13_152, app_control: 1472, request_metadata: 512, guard: 384,
        restart_history: 40 },
      lines
    )
    # The illustration's figure: without the case's restart history of five
    # times and the request metadata, which the illustration has not.
    total = model.fetch(:app_total, app: :sensor).bytes - 40 - 512
    assert_equal 15_008, total
    assert_equal 14.7, (total.to_f / KIB).round(1)
  end

  # An app of a class for each count of slots, with the default of each column
  # but the heap: that of heaps, by the class's place, or else left out of the
  # file and share.
  def sharing(slots, share, heaps: {})
    app = database("single_process")
    figure = app.check!.rows(:class_default).to_h { [_1.name.to_s.delete_prefix("default_").to_sym, _1.value] }
    assert_equal figure[:max_message_bytes], app.fetch(:app, id: :sensor).max_message_bytes
    first, message, arena = app.fetch(:process), app.fetch(:mailbox_message), app.fetch(:arena, memory: :normal)
    app = app.without(first, app.fetch(:host_reachable)).replace(arena, arena.with(bytes: 1 << 20))
    slots.each_with_index do |count, at|
      id = at.zero? ? first.id : :"class_#{at}"
      app = app.with(first.with(**figure.slice(:stack_bytes, :scratch_bytes, :mailbox_bytes, :registrations),
                                id:, name: id, start: count, slots: count,
                                heap_space_bytes: heaps.fetch(at, share),
                                on_fault: at.zero? ? first.on_fault : :stop))
      app = app.with(message.with(process: id)) unless at.zero?
      app = app.with(text: "heap_left_out(process: #{id.inspect}).", name: "left_out_#{at}") unless heaps.key?(at)
    end
    app
  end

  # What a build writes for a heap that a file leaves out: with the default
  # stack, scratch and ring in every slot, those sizes are 5,632 bytes of a
  # slot's.
  def test_a_heap_left_out_is_a_share
    { [[1], {}] => 90_112 - 5632,
      [[1, 1, 1], {}] => 24_404,
      [[3], {}] => 24_404,
      [[1, 1, 1], { 0 => 40_000 }] => 16_608,
      [[6], {}] => 9384,
      [[7], {}] => 8192,
      [[1, 1], { 0 => 90_112 }] => 8192 }.each do |(slots, heaps), share|
      model = sharing(slots, share, heaps:).check!
      assert_equal share, model.fetch(:shared_heap, app: :sensor).bytes, slots.inspect
      total = model.rows(:process, app: :sensor).sum do |row|
        row.slots * (row.stack_bytes + row.scratch_bytes + row.mailbox_bytes + row.heap_space_bytes)
      end
      assert_includes (90_112 - 4 * slots.sum + 4)..90_112, total, slots.inspect if share > 8192
    end
  end

  # A share rounded up to a word, and one of a class of three slots counted once.
  def test_a_heap_that_is_not_the_share
    { [[1, 1, 1], 24_408] => 24_404, [[3], 90_112 - 3 * 5632] => 24_404 }.each do |(slots, heap), share|
      found = findings(sharing(slots, heap))
      assert_equal [:heap_not_the_share], found.map(&:first).uniq
      assert_equal [share], found.map { _1.last.fetch(:s) }.uniq
    end
  end

  # An app of one class at the least heap, in this ledger, whose structures are
  # illustrative.
  def test_a_class_at_the_least_heap
    model = sharing([1, 1], 8192, heaps: { 0 => 90_112 }).check!
    assert_equal 13_152 - 1536 + 4096, model.fetch(:process_block, process: :class_1).reserved_bytes
  end

  # The bitmap and the table count "a partial last
  # block ... whole". A heap of 4,104 bytes is 1,026 words, 33 blocks, the
  # last of two words: 132 bytes each, where 4,104 / 32 would give 128, and
  # 132 more of start map for the heap.
  def test_partial_last_block
    db = database("manifest_example")
    row = db.fetch(:process, id: :sensor_parser)
    model = db.replace(row, row.with(heap_space_bytes: 4104)).check!
    lines = model.rows(:process_line, process: :sensor_parser).to_h { [_1.line, _1.bytes] }
    assert_equal(
      { heap: 4104, mark_bitmap: 132, block_table: 132, start_maps: 132 + 32 },
      lines.slice(:heap, :mark_bitmap, :block_table, :start_maps)
    )
  end

  # --- The reference manifest example ---------------------------------------

  def test_manifest_example_ledger
    # The 1,024-byte worker heap less the 4-byte reservation: 1,020.
    assert_equal(
      { sensor_parser: 1028, sensor_worker: 1020, logger_main: 1028 },
      database("manifest_example").check!.rows(:heap_object_ledger).to_h { [_1.process, _1.largest_object_bytes] }
    )
    model = database("manifest_example").check!
    assert_equal(
      { sensor_parser: [1, 8608, 8608], sensor_worker: [2, 2728, 5456], logger_main: [1, 4912, 4912] },
      model.rows(:process_block).to_h { [_1.process, [_1.slots, _1.block_bytes, _1.reserved_bytes]] }
    )
    assert_equal(
      { fast: [16_384, 8608], normal: [32_768, 22_928], dma: [4096, 2176] },
      model.rows(:arena_ledger).to_h { [_1.memory, [_1.capacity, _1.reserved]] }
    )
    # A key the example leaves out has no row: the worker has no restart
    # bound and no heartbeat, and the logger no heartbeat.
    assert_equal %i[logger_main sensor_parser], model.rows(:restart_bound).map(&:process)
    assert_equal %i[sensor_parser], model.rows(:heartbeat).map(&:process)
    assert_equal %i[logger_main sensor_parser], model.rows(:restarts).map(&:process)
    # A spawned class has no service.
    assert_equal %i[logger_main sensor_parser], model.rows(:service).map(&:process)
  end

  # The largest record of each kind against each ring: message bytes,
  # record bytes, usable capacity. The parser's ring of 512 less four
  # markers; the logger's of 256 less two; the worker's argument type is
  # wider than its message type.
  def test_manifest_example_records
    assert_equal(
      {
        %i[sensor_parser message] => [40, 52, 496], %i[sensor_worker message] => [16, 28, 128],
        %i[sensor_worker argument] => [48, 60, 128], %i[logger_main message] => [24, 36, 248]
      },
      records(database("manifest_example"))
    )
  end

  # A type whose largest encoding exceeds the limit is admitted, and its
  # record is sized at the limit of 64; an argument of 41 bytes is padded to
  # 44 behind its 12 bytes of framing.
  def test_record_at_limit_and_padded
    db = database("manifest_example")
    job = db.fetch(:message_type, id: :worker_job)
    order = db.fetch(:message_type, id: :worker_order)
    wide = db.replace(job, job.with(largest_encoding: 100_000))
    wide = wide.replace(order, order.with(largest_encoding: 41))
    assert_equal(
      { %i[sensor_worker message] => [64, 76, 128], %i[sensor_worker argument] => [41, 56, 128] },
      records(wide).select { |(process, _), _| process == :sensor_worker }
    )
    # A type that encodes in no bytes, as `unit` does, is a record of its
    # framing alone.
    unit = db.replace(job, job.with(largest_encoding: 0))
    assert_equal [0, 12, 128], records(unit).fetch(%i[sensor_worker message])
  end

  # The sender's own type of the form that the logger's mailbox takes, laid
  # out otherwise and so with another largest encoding: the forms are equal,
  # so the route binds. The logger's ring is sized by the logger's type. (A
  # type of scalars alone has one largest encoding; only the rule matters.)
  def test_one_form_two_figures
    db = edited([[:add, <<~FACTS], [:set, :route_message, { route: :sensor_samples }, { type: :sensor_sample }]], "two_figures")
      message_type(id: :sensor_sample, largest_encoding: 200).
      canonical_form(type: :sensor_sample, form: "{seq : u64, time : u64, value : real}").
    FACTS
    assert_equal [], findings(db)
    route = db.check!.rows(:route_ledger).first
    assert_equal [200, 24], [route.sender_largest, route.receiver_largest]
    assert_equal [24, 36, 248], records(db).fetch(%i[logger_main message])
  end

  def records(db)
    db.check!.rows(:class_record).to_h { [[_1.process, _1.kind], [_1.message_bytes, _1.record_bytes, _1.usable]] }
  end

  # Halt figures: restart halts, escalation, traversals, tranches, tranches
  # per host stop. In the example no class restarts its app; sensor has
  # three slots and logger one.
  def test_manifest_example_halt_figures
    assert_equal(
      {
        sensor: { restart_halts: 0, escalation: 1, traversals: 2, tranches: 6, tranches_per_host_stop: 3 },
        logger: { restart_halts: 0, escalation: 1, traversals: 2, tranches: 2, tranches_per_host_stop: 1 }
      },
      halts(database("manifest_example"))
    )
  end

  # Two parsers restart their app, each five times in any 3 ms of its time
  # alive: a period of 10 ms holds four such stretches, so 20 restarts a
  # slot and 40 for the class, and with the escalation and the carried
  # traversal 42 traversals of four slots. A logger that restarts nothing
  # has no escalation.
  def test_halt_figures_short_window_and_no_restart
    db = database("manifest_example")
    parser = db.fetch(:process, id: :sensor_parser)
    bound = db.fetch(:restart_bound, process: :sensor_parser)
    logger = db.fetch(:process, id: :logger_main)
    db = db.replace(parser, parser.with(on_fault: :restart_app, start: 2, slots: 2))
    db = db.replace(bound, bound.with(window_ms: 3))
    db = db.replace(logger, logger.with(on_fault: :stop))
    fast = db.fetch(:arena, memory: :fast)
    db = db.replace(fast, fast.with(bytes: 32_768)) # room for the second parser
    assert_equal(
      {
        sensor: { restart_halts: 40, escalation: 1, traversals: 42, tranches: 168, tranches_per_host_stop: 4 },
        logger: { restart_halts: 0, escalation: 0, traversals: 1, tranches: 1, tranches_per_host_stop: 1 }
      },
      halts(db)
    )
  end

  # Each app's halt figure by column name.
  def halts(db)
    db.check!.rows(:halt_ledger).to_h { [_1.app, _1.to_h.except(:app)] }
  end
end
