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
  PROGRAM = Strata.program(files: [RULES])

  KIB = 1024

  # The cases that must pass with no findings.
  CLEAN = %w[demo_four_apps single_process manifest_example].freeze

  # The broken cases. Each is the manifest example with the edit given here,
  # and nothing else of it is written anywhere. An edit is a list of steps:
  #
  #   [:set, relation, key, changes]   the one row with that key, changed
  #   [:drop, relation, key]           the one row with that key, removed
  #   [:add, facts]                    rows stated as facts text
  #
  # A step that selects no row, or changes nothing, raises, so a case cannot
  # pass by missing its row. `findings` is the complete list the check
  # reports, in its order. Seven cases take more than one step, where one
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
    # App logger requests a masked update of the register irq. The register
    # is write-one-to-clear, so the build generates no update import for it.
    # The grant of led.write, now without its request, is not reported: the
    # check skips `grant` while `app_import` has a finding.
    "import_not_offered" => {
      edit: [[:set, :app_import, { app: :logger, import: "led.write" }, { import: "irq.update" }]],
      findings: [[:dangling, :app_import, :import, :logger, "irq.update"]]
    },
    # The board has no pool class medium.
    "pool_quota_unknown_class" => {
      edit: [[:set, :app_pool_quota, { app: :logger, pool_class: :small }, { pool_class: :medium }]],
      findings: [[:dangling, :app_pool_quota, :pool_class, :logger, :medium]]
    },
    # Host policy does not grant sensor.rx to app sensor, whose manifest
    # lists it, so the app is not admitted.
    "import_not_granted" => {
      edit: [[:drop, :grant, { app: :sensor, import: "sensor.rx" }]],
      findings: [[:missing, :grant, { app: :sensor, import: "sensor.rx" }]]
    },
    # Host policy grants led.read to app logger, whose manifest does not
    # list it.
    "grant_not_requested" => {
      edit: [[:add, 'grant(app: :logger, import: "led.read").']],
      findings: [[:dangling, :grant, :app_import, { app: :logger, import: "led.read" }]]
    },
    # Host policy binds the route samples to nothing, so app sensor is not
    # admitted.
    "route_unbound" => {
      edit: [[:drop, :binding, { route: :sensor_samples }]],
      findings: [[:missing, :binding, { route: :sensor_samples }]]
    },
    # logger_writer is no process class.
    "route_bound_to_missing_service" => {
      edit: [[:set, :binding, { route: :sensor_samples }, { service: :logger_writer }]],
      findings: [[:dangling, :binding, :service, :sensor_samples, :logger_writer]]
    },

    # --- Constraints. Every label is the only finding of the case named ----
    # --- after it. ---------------------------------------------------------

    # The pool blocks and the transfer records need 2,176 bytes of dma, and
    # no app has a share in that arena.
    "arena_overcommitted" => {
      edit: [[:set, :arena, { memory: :dma }, { bytes: 2048 }]],
      findings: [[:arena_overcommitted, { m: :dma, c: 2048, n: 2176 }]]
    },
    # The second way to overcommit an arena. App sensor is optional too.
    # Beside the engine-wide lines (7,712) sensor fits (8,088: two worker
    # blocks of 2,728 and 2,632 of app lines) and logger fits (7,128), but
    # both together need 22,928. The design gives no order of admission, so
    # neither app is named.
    "optional_apps_do_not_fit_together" => {
      edit: [[:set, :arena, { memory: :normal }, { bytes: 20_480 }],
             [:set, :app, { id: :sensor }, { required: :false }]],
      findings: [[:arena_overcommitted, { m: :normal, c: 20_480, n: 22_928 }]]
    },
    # An error: the parser block of the required
    # app sensor is 8,608 bytes: a heap of 4,096 with a bitmap and a table of
    # 128 bytes each, a mark stack of 256 and start maps of 128 + 32, and the
    # stack, scratch, mailbox, registrations and control of 3,840.
    "required_app_does_not_fit" => {
      edit: [[:set, :arena, { memory: :fast }, { bytes: 8192 }]],
      findings: [[:required_app_does_not_fit, { a: :sensor, m: :fast, n: 8608, c: 8192 }]]
    },
    # A report. The engine-wide lines and the required app sensor need
    # 15,800; with the optional app logger it would be 22,928. The app is
    # left out and what remains fits, so the arena is not overcommitted.
    "optional_app_left_out" => {
      edit: [[:set, :arena, { memory: :normal }, { bytes: 20_480 }]],
      findings: [[:optional_app_left_out, { a: :logger, m: :normal, n: 22_928, c: 20_480 }]]
    },
    # A left-out app's restart history is not reserved. logger_main keeps
    # 16 times (128 bytes) and the arena holds exactly the engine-wide lines
    # and sensor (15,800), its own history of 40 bytes included. Logger's
    # history is part of logger's share (7,216) only, so logger is left out
    # and sensor fits; counted beside sensor, it would push sensor out.
    "optional_app_left_out_with_history" => {
      edit: [[:set, :restart_bound, { process: :logger_main }, { limit: 16 }],
             [:set, :arena, { memory: :normal }, { bytes: 15_800 }]],
      findings: [[:optional_app_left_out, { a: :logger, m: :normal, n: 23_016, c: 15_800 }]]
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
    # App sensor, which is granted the driver's import sensor.rx, has two
    # request slots.
    "driver_records_short" => {
      edit: [[:set, :driver, { id: :sensor_bus }, { transfer_records: 1 }]],
      findings: [[:driver_records_short, { d: :sensor_bus, n: 2, t: 1 }]]
    },
    # With the quotas of sensor (2) and logger (1), a receive queue of six
    # makes nine of the eight blocks of the class small.
    "pool_blocks_short" => {
      edit: [[:set, :driver, { id: :sensor_bus }, { receive_queue: 6 }]],
      findings: [[:pool_blocks_short, { k: :small, q: 3, r: 6, b: 8 }]]
    },
    # Apps sensor and logger are both granted sensor.rx, which the board
    # does not share between apps. The request comes with the grant.
    "exclusive_import_shared" => {
      edit: [[:add, <<~FACTS]],
        app_import(app: :logger, import: "sensor.rx").
        grant(app: :logger, import: "sensor.rx").
      FACTS
      findings: [[:exclusive_import_shared, { i: "sensor.rx", a: :logger, b: :sensor }]]
    },
    "fuel_cap_below_maxstep" => {
      edit: [[:set, :app, { id: :logger }, { fuel_per_period: 8 }]],
      findings: [[:fuel_cap_below_maxstep, { a: :logger, f: 8, s: 16 }]]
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
    # The route samples of app sensor is bound to the parser of app sensor,
    # whose mailbox is given the same type.
    "route_bound_within_app" => {
      edit: [[:set, :binding, { route: :sensor_samples }, { service: :sensor_parser }],
             [:set, :mailbox_message, { process: :sensor_parser }, { type: :logger_sample }]],
      findings: [[:route_bound_within_app, { r: :sensor_samples, a: :sensor }]]
    },
    # The sender's image has Logger.sample with a field named `reading`
    # where the logger's has `value`: the same shape and size, another
    # canonical form, since names are part of it.
    "route_forms_differ" => {
      edit: [[:add, <<~FACTS],
               message_type(id: :logger_sample_renamed,
                            form: "Logger.sample = {at : u64, reading : real, seq : u64}",
                            largest_encoding: 24).
             FACTS
             [:set, :route_message, { route: :sensor_samples }, { type: :logger_sample_renamed }]],
      findings: [[:route_forms_differ, { r: :sensor_samples, s: :logger_sample_renamed, t: :logger_sample }]]
    },
    # A second row for the form of Logger.sample with a largest encoding of
    # 200 bytes. A form has one row, so a route's two sides cannot disagree
    # on a figure: that is what keeps a routed record within the receiver's
    # ring, which is sized for its own type.
    "message_type_form_twice" => {
      edit: [[:add, <<~FACTS]],
        message_type(id: :logger_sample_wide,
                     form: "Logger.sample = {at : u64, seq : u64, value : real}",
                     largest_encoding: 200).
      FACTS
      findings: [[:duplicate, :message_type, { form: "Logger.sample = {at : u64, seq : u64, value : real}" }]]
    },
    # A period of 0 is none, and every app has a cap.
    "cap_without_period" => {
      edit: [[:set, :engine_config, { name: :period_ms }, { value: 0 }]],
      findings: [[:cap_without_period, { n: 2 }]]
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
  def broken(name)
    BROKEN.fetch(name).fetch(:edit).reduce(database("manifest_example")) do |db, step|
      case step
      in [:set, relation, key, changes]
        row = db.fetch(relation, **key)
        db.replace(row, row.with(**changes))
      in [:drop, relation, key]
        db.without(db.fetch(relation, **key))
      in [:add, facts]
        db.with(text: facts, name: "broken_#{name}")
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

  # A constraint that has never fired proves nothing. Every
  # label has a case named after it in which it is the only finding, so no
  # constraint holds only in the company of another. The labels
  # spawned_class_restarts and restart_limit_out_of_range each name two
  # constraints that bind different variables, so a
  # label needs as many cases, told apart by the variables bound, as it has
  # constraints.
  def test_every_constraint_fires_alone
    constraints = File.read(RULES).scan(/^forbid ([a-z0-9_]+)/).flatten.map(&:to_sym).tally
    assert_equal 19, constraints.size
    assert_equal(
      { spawned_class_restarts: 2, restart_limit_out_of_range: 2 },
      constraints.reject { |_, count| count == 1 }
    )
    alone = BROKEN.values.map { _1.fetch(:findings) }.select { _1.size == 1 }.map(&:first)
    constraints.each do |label, count|
      assert BROKEN.key?(label.to_s), "no case named after #{label}"
      assert_equal [label], BROKEN.fetch(label.to_s).fetch(:findings).map(&:first)
      variables = alone.select { _1.first == label }.map { _1.last.keys }.uniq
      assert_operator variables.size, :>=, count, "a constraint of #{label} never fires alone"
    end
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
    # The engine-wide lines and the two required apps, per arena.
    assert_equal(
      { fast: [0, 34_688], normal: [17_024, 22_032], dma: [7552, 7552] },
      model.rows(:arena_base).to_h { [_1.memory, [_1.engine, _1.required]] }
    )
    assert_equal %i[console control sensor telemetry], model.rows(:fitting).map(&:app)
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

  def test_demo_drivers_and_routes
    model = database("demo_four_apps").check!
    # A 4,096-byte heap holds the largest object, 1,024 bytes of
    # payload and its 4-byte header.
    assert_equal [1028], model.rows(:heap_object_ledger).map(&:largest_object_bytes).uniq
    assert_equal 8, model.rows(:heap_object_ledger).size
    assert_equal(
      { radio: [2, 4], sensor_bus: [2, 4], uart: [2, 4] },
      model.rows(:driver_ledger).to_h { [_1.driver, [_1.requests, _1.transfer_records]] }
    )
    # Quotas of the apps, receive queues of the drivers, blocks.
    assert_equal(
      { large: [2, 2, 4], small: [8, 8, 16] },
      model.rows(:pool_ledger).to_h { [_1.pool_class, [_1.quotas, _1.receive_queues, _1.blocks]] }
    )
    # The largest encoding and both limits of every route.
    assert_equal(
      {
        console_commands: [32, 64, 64], control_log: [64, 64, 64],
        control_status: [48, 64, 64], sensor_samples: [24, 64, 64],
        telemetry_commands: [32, 64, 64]
      },
      model.rows(:route_ledger).to_h do
        [_1.route, [_1.encoded_bytes, _1.sender_limit, _1.receiver_limit]]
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
    # "uses 15,232 bytes of the same envelope, 14.9 KiB, a little less than
    # the sum of the lines because app control loses one process entry":
    # the lines of the second table less one entry, without the start maps
    # and the case's restart history of five times.
    total = model.fetch(:app_total, app: :sensor).bytes - 40
    assert_equal 15_520, total
    assert_equal 15_232, total - 288
    assert_equal 15_296, total - 288 + model.fetch(:size, name: :process_entry).bytes
    assert_equal 14.9, ((total - 288).to_f / KIB).round(1)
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
    # pool_blocks = { small = 2 }, and the logger's quota of one.
    assert_equal(
      { small: [3, 4, 8] },
      model.rows(:pool_ledger).to_h { [_1.pool_class, [_1.quotas, _1.receive_queues, _1.blocks]] }
    )
    # A spawned class has no service.
    assert_equal %i[logger_main sensor_parser], model.rows(:service).map(&:process)
    # Register imports: no masked update of a write-one-to-clear register.
    assert_equal(
      %w[clock.monotonic irq.read irq.write led.read led.update led.write sensor.rx],
      model.rows(:offered).map(&:import)
    )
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
