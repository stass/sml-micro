# frozen_string_literal: true

# Compiled programs with heap data through the real load: each benchmark
# program below, built with its app manifest twice to the same bytes, loaded
# with smlm_load and run by the engine, must return what the private bench
# runner says the same image returns:
#
#   - by engine_runner, in one large grant, in grants that preempt it often
#     and in single steps;
#   - by engine_runner_collects, which collects at every collection point;
#   - and smlm must run it to its end and exit 0 in silence.
#
# Then engine_runner must end with status 4 where a run spends nothing, and a
# text that is no UTF-8 must end the process that sends it. Then
# smlm's other answers: a process that faults, beside one that returns,
# gives status 123 and names the image, the process and the fault; an image of
# two process classes runs both; a process of 2 GiB is not loaded; and
# smlm-verify names the rule and the class of each fault seeded in the table
# of process classes.
#
#   ruby apps.rb SMLMC RUNTIME_BUILD_DIR BENCH_DIR OUTPUT_DIR
#
# Run by `make check-end-to-end`.  Prints one line per failure and exits 1
# if there was any.

require "fileutils"
require "open3"
require "zlib"

module Apps
  PROGRAMS = { "list" => "list", "richards" => "richards", "binary-trees" => "binary_trees" }.freeze
  # Fuel of each grant, option bits (smlmicro.h: 1 single step), as
  # engine_runner takes them.
  RUNS = [[1_000_000_000, 0], [97, 0], [1000, 1]].freeze
  # Seconds after which a runner counts as hung.  The slowest takes about 45
  # on an idle host and several times that on a loaded one.
  DEADLINE = 600
  FAULTED = 123
  REFUSED = 118

  # The [app] table of a manifest that a test writes.
  APP = "[app]\nmax_message_bytes = 64\n"

  # The places of an image this test seeds faults in.
  KIND_CLASSES = 6
  TOTAL_AT = 8
  CLASS_COUNT_AT = 24
  CRC_AT = 28
  DIRECTORY_AT = 32
  RECORD_BYTES = 12
  STACK_AT = 4
  COUNTS_AT = 16
  MEMORY_AT = 20

  Answer = Data.define(:status, :stdout, :stderr)

  module_function

  def run(*argv)
    stdout, stderr, status = Open3.capture3("gtimeout", "-k", "5", DEADLINE.to_s, *argv, stdin_data: "")
    Answer.new(status: status.exitstatus, stdout:, stderr:)
  end

  def u32(bytes, at) = bytes[at, 4].unpack1("V")

  def with_u32(bytes, at, value)
    bytes[0...at] + [value].pack("V") + bytes[at + 4..]
  end

  def sealed(bytes)
    bytes = with_u32(bytes, CRC_AT, 0)
    with_u32(bytes, CRC_AT, Zlib.crc32(bytes))
  end

  def records(bytes)
    (0...bytes[20, 2].unpack1("v")).map { DIRECTORY_AT + _1 * RECORD_BYTES }
  end

  # The table of process classes, after the message limit.
  def class_table_at(bytes)
    u32(bytes, records(bytes).find { bytes[_1, 2].unpack1("v") == KIND_CLASSES } + 4) + 4
  end

  # The image [bytes] without its process classes: the section that holds them
  # keeps its first word, the message limit, and the sections after it move up.
  def without_classes(bytes)
    section = records(bytes).find { bytes[_1, 2].unpack1("v") == KIND_CLASSES }
    first = class_table_at(bytes)
    size = u32(bytes, section + 8) - 4
    cut = bytes[0...first] + bytes[(first + size)..]
    words = { section + 8 => 4, TOTAL_AT => cut.bytesize }
    records(bytes).each do |record|
      at = u32(bytes, record + 4)
      words[record + 4] = at - size if at >= first
    end
    words.each { |at, value| cut = with_u32(cut, at, value) }
    cut[CLASS_COUNT_AT, 2] = "\0\0"
    sealed(cut)
  end

  class Suite
    def initialize(smlmc, runtime, bench, output)
      @smlmc = smlmc
      @runtime = runtime
      @bench = bench
      @output = output
      @failures = 0
    end

    def run
      FileUtils.mkdir_p(@output)
      images = PROGRAMS.map { |dir, name| image(dir, name) }
      return 1 if images.any?(&:nil?)

      images.each { returns_the_same(_1) }
      other_answers(images.first)
      puts "apps: #{images.size} programs run through the load" if @failures.zero?
      @failures.zero? ? 0 : 1
    end

    private

    def fail(what)
      @failures += 1
      puts "apps: #{what}"
      nil
    end

    def check(what, answer, status, stdout, stderr)
      return if answer.status == status && stdout === answer.stdout && stderr === answer.stderr

      fail("#{what}: #{answer.inspect}")
    end

    def tool(name) = File.join(@runtime, name)

    def written(name, bytes)
      File.join(@output, "#{name}.img").tap { File.binwrite(_1, bytes) }
    end

    def built(manifest, source, name)
      path = File.join(@output, "#{name}.img")
      FileUtils.rm_f(path)
      answer = Apps.run(@smlmc, "build", manifest, source, path)
      return fail("#{name}: smlmc build: #{answer.inspect}") unless answer == Answer.new(0, "", "")

      path
    end

    def image(dir, name)
      source = File.join(@bench, dir, "#{name}.sml")
      first, second = %w[first second].map { built(File.join(@bench, dir, "app.toml"), source, "#{name}-#{_1}") }
      return if first.nil? || second.nil?
      return fail("#{name}: two builds differ") unless File.binread(first) == File.binread(second)

      first
    end

    def returns_the_same(image)
      private_runner = Apps.run(tool("test/bench_runner_switch"), image)
      expected = private_runner.stdout[/\Areturned( \h{8})+/]
      return fail("#{image}: the private runner: #{private_runner.inspect}") if expected.nil?

      %w[engine_runner engine_runner_collects].each do |runner|
        RUNS.each do |fuel, options|
          answer = Apps.run(tool("test/#{runner}"), image, fuel.to_s, options.to_s)
          check("#{image}: #{runner} #{fuel} #{options}", answer, 0, "#{expected}\n", "")
        end
      end
      check("#{image}: smlm", Apps.run(tool("smlm"), image), 0, "", "")
    end

    # The engine runner ends with the reason where a run spends nothing: over
    # an image without a class, which no build writes, and on a grant below the
    # cost of a step.
    def no_progress(good)
      bare = written("bare", Apps.without_classes(File.binread(good)))
      stuck = "not run to its end: a run spent nothing:"
      check("no process", Apps.run(tool("test/engine_runner"), bare, "1000", "0"), 4, /\A#{stuck} the image has no process/, "")
      hosted = File.join(@output, "hosted.img")
      FileUtils.rm_f(hosted)
      check("no project file: a build", Apps.run(@smlmc, "build", File.join(__dir__, "sum_loop.sml"), hosted), 0, "", "")
      returns_the_same(hosted)
      check("a grant of 1", Apps.run(tool("test/engine_runner"), good, "1", "0"), 4, /\A#{stuck} a step costs more/, "")
    end

    # A [[process]] table of the list program, whose main runs on this memory.
    def process(name, start:, heap: 32_768, rest: "")
      <<~TOML
        [[process]]
        name = "#{name}"
        entry = "main"
        start = #{start}
        on_fault = "stop"
        stack_bytes = 8192
        heap_space_bytes = #{heap}
        scratch_bytes = 4096
        #{rest}
      TOML
    end

    def of_classes(name, *tables)
      manifest = File.join(@output, "#{name}.toml")
      File.write(manifest, [APP, *tables].join("\n"))
      built(manifest, File.join(@bench, "list", "list.sml"), name)
    end

    # Classes of entries of their own, one a function another entry calls and
    # one that calls in tail position: each process returns its entry's value,
    # in the order of the started classes.
    def several_entries
      source = File.join(@output, "entries.sml")
      File.write(source, <<~SML)
        fun count (n : int, sum : int) = if n = 0 then sum else count (n - 1, sum + n)
        fun low () = count (4, 0)
        structure Log = struct fun high () = low () + 100 fun tail () = high () end
        fun main () = low () + Log.high ()
      SML
      entries = %w[Log.tail low main Log.high]
      tables = entries.each_with_index.map do |entry, at|
        process("p#{at}", start: 1).sub('"main"', "\"#{entry}\"")
      end
      manifest = File.join(@output, "entries.toml")
      File.write(manifest, [APP, process("spare", start: 0, rest: "slots = 2"), *tables].join("\n"))
      image = built(manifest, source, "entries") or return
      check("several entries", Apps.run(tool("test/engine_runner"), image, "7", "0"), 0,
            [110, 10, 120, 110].map { "returned #{format("%08x", _1)}\n" }.join, "")
    end

    # Entries that take a mailbox and use none, of two message types, beside one
    # that takes none.
    def mailboxes_unused
      source = File.join(@output, "mailboxes.sml")
      File.write(source, <<~SML)
        datatype report = Report of int | Done
        fun count (n : int) = if n = 0 then () else count (n - 1)
        fun sense ((), _ : report Process.mailbox) = count 100
        structure Log = struct fun run ((), _ : (u8 * bytes) Process.mailbox) = count 200 end
        fun main () = count 300
      SML
      tables = %w[sense Log.run main].each_with_index.map do |entry, at|
        process("p#{at}", start: at + 1).sub('"main"', "\"#{entry}\"")
      end
      manifest = File.join(@output, "mailboxes.toml")
      File.write(manifest, [APP, *tables].join("\n"))
      image = built(manifest, source, "mailboxes") or return
      check("mailboxes unused: smlm-verify", Apps.run(tool("smlm-verify"), "app", image), 0, "admitted\n", "")
      check("mailboxes unused", Apps.run(tool("smlm"), image), 0, "", "")
      check("mailboxes unused, collected", Apps.run(tool("test/engine_runner_collects"), image, "7", "0"), 0,
            "returned\n" * 6, "")
    end

    # An app that takes a device: the verifier that smlmc runs is told its kind,
    # nothing is left of that table, and by itself the verifier knows none.
    def device_app_built
      apps = File.expand_path("../../../runtime/test/device_apps", __dir__)
      image = built(File.join(apps, "blink.toml"), File.join(apps, "blink.sml"), "blink") or return
      left = Dir.glob("#{image}.*")
      fail("a device: #{left} left beside the image") unless left.empty?
      check("a device: smlm-verify without kinds", Apps.run(tool("smlm-verify"), "app", image), 1,
            /refused: need_kind_unknown/, "")
    end

    # Every program of examples/, each a directory of one project, is built as a
    # person builds it, without a word of the compiler's.
    def examples_built
      sources = Dir.glob(File.expand_path("../../../examples/*/*.sml", __dir__)).sort
      fail("no examples") if sources.empty?
      sources.each { |source| built(source.sub(/\.sml\z/, ".toml"), source, File.basename(source, ".sml")) }
    end

    # A list of 1,000 numbers, and 200 words joined and split, keep more alive
    # than the least heap holds: each runs from an empty project file, whose heap
    # is a share, and ends with HeapLimit in the least heap.
    def programs_that_need_the_share
      programs = File.expand_path("../../../runtime/test/device_apps/ready", __dir__)
      { "" => [0, /^0 0 returned$/],
        "[[process]]\nheap_space_bytes = 8192\n" => [0, /^0 0 faulted heap_limit$/] }.each do |text, (status, line)|
        manifest = File.join(@output, "keeps.toml")
        File.write(manifest, text)
        %w[numbers words].each do |name|
          image = built(manifest, File.join(programs, "#{name}.sml"), name) or return
          check("#{name}, #{text.empty? ? "a share" : "the least heap"}",
                Apps.run(tool("test/app_runner_switch"), image, "1000000000", "0"), status, line, "")
        end
      end
    end

    # The whole project file of a program that blinks a light, and one that states
    # every figure that a build writes for it.
    LIGHT = "[devices]\nled = \"D7\"\n"
    LIGHT_STATED = <<~TOML
      [devices]
      led = "D7"
      [app]
      max_message_bytes = 64
      [[process]]
      name = "main"
      entry = "main"
      start = 1
      slots = 1
      memory = "normal"
      stack_bytes = 24
      heap_space_bytes = 88552
      scratch_bytes = 1024
      mailbox_bytes = 512
      registrations = 4
      on_fault = "stop"
      on_exit = "stop"
    TOML

    # The file of two lines builds the image of the file that states all, and that
    # of its own two lines with the listing's tables after them; and on a
    # board's table the program sets its pin at each of five ticks and returns.
    def smallest_project_file
      apps = File.expand_path("../../../runtime/test/device_apps", __dir__)
      source = File.join(apps, "blink.sml")
      listing = File.join(@output, "light.txt")
      build = lambda do |name, text, *options|
        manifest = File.join(@output, "#{name}.toml")
        File.write(manifest, text)
        image = File.join(@output, "#{name}.img")
        FileUtils.rm_f(image)
        check("#{name}: a build", Apps.run(@smlmc, "build", *options, manifest, source, image), 0, "", "")
        image
      end
      light = build.("light", LIGHT, "--listing", listing)
      tables = File.read(listing)[/\Aproject file\n(.*?)^slots$/m, 1]
      stated = build.("light_stated", LIGHT_STATED)
      copied = build.("light_copied", LIGHT + tables)
      fail("the smallest project file: another image than of the file that states all") unless FileUtils.identical?(light, stated)
      fail("the smallest project file: another image than of the listing's tables") unless FileUtils.identical?(light, copied)
      check("the smallest project file: smlm-verify without kinds", Apps.run(tool("smlm-verify"), "app", light), 1,
            /refused: need_kind_unknown/, "")
      run = Apps.run(tool("test/app_runner_switch"), light, "1000", "0")
      check("the smallest project file, run", run, 0, /^0 0 returned$/, "")
      pin = run.stdout.scan(/^0 0 called 0 0 (\d) =$/).flatten
      fail("the smallest project file: the pin was #{pin}") unless pin == %w[1 0 1 0 1]
    end

    # Each program of stacks/ makes a kind of call at its deepest.  On the stack
    # that the build derives it returns what it does on the private runner's, and
    # on a stated one of one word less, which the build says is too small, it
    # stops with StackLimit.
    def derived_stacks
      Dir[File.join(__dir__, "stacks", "*.sml")].sort.each do |source|
        name = File.basename(source, ".sml")
        image = File.join(@output, "#{name}.img")
        listing = File.join(@output, "#{name}.txt")
        FileUtils.rm_f(image)
        check("#{name}: a build", Apps.run(@smlmc, "build", "--listing", listing, source, image), 0, "", "")
        bytes = File.read(listing)[/^stack_bytes = (\d+) +# derived: \S+ > /, 1]
        next fail("#{name}: no stack was derived from a chain of calls") if bytes.nil?

        returns_the_same(image)
        short_of_stack(name, source, bytes.to_i)
      end
    end

    def short_of_stack(name, source, bytes)
      manifest = File.join(@output, "#{name}.toml")
      image = File.join(@output, "#{name}_short.img")
      File.write(manifest, "[[process]]\nstack_bytes = #{bytes - 4}\n")
      check("#{name}: a build one word short", Apps.run(@smlmc, "build", manifest, source, image), 0, "",
            /\Asmlmc build: warning: .* stack_bytes is #{bytes - 4}, and the calls .* need #{bytes}: /)
      check("#{name}: one word short", Apps.run(tool("test/engine_runner"), image, "1000", "0"), 0, "faulted 7\n", "")
    end

    # A process that divides by zero each time it starts returns twice beside one
    # that waits, each fault is said with its line as it comes, and the third stops
    # the program.
    def faults_and_comes_back
      source = File.join(@output, "back.sml")
      File.write(source, <<~SML)
        fun half (n : int) : int = 60 div n
        fun main () = ignore (half 0)
        fun waits ((), nothing : unit Process.mailbox) = Process.receive nothing
      SML
      manifest = File.join(@output, "back.toml")
      File.write(manifest, <<~TOML)
        [[process]]
        entry = "main"
        on_fault = "restart"
        restart_limit = 2
        restart_window_ms = 1000
        [[process]]
        entry = "waits"
      TOML
      image = File.join(@output, "back.img")
      check("a process that comes back: smlmc", Apps.run(@smlmc, "build", "--debug", manifest, source, image), 0, "", "")
      again = "back\\.sml:1: .*DivideByZero"
      check("a process that comes back", Apps.run(tool("smlm"), image), 123, "",
            /\A(#{again}\)\. It starts again\.\n){2}#{again}\)\.\n.*stopped: a process that starts again .* restart_limit allows\n\z/)
    end

    # examples/restart in logical time, a tick of a millisecond at a wake: the LED
    # changes every 252 ticks, since a pause of 250 is over past its last tick,
    # whatever the other process does, which faults after four pauses of 1002 and
    # is there again a tick later as another process of its slot.
    def restart_example
      example = File.expand_path("../../../examples/restart/restart", __dir__)
      image = built("#{example}.toml", "#{example}.sml", "restart") or return
      now = 0
      changes, faults = [], []
      IO.popen([tool("test/app_runner_switch"), image, "1000", "0"]) do |lines|
        lines.each_line do |line|
          case line
          when /\Aclock (\d+)$/ then now = Integer($1)
          when /\A0 0 called \d+ \d+ (\d+)/ then changes << [now, Integer($1)]
          when /\A(\d+ \d+) faulted (\w+)$/ then faults << [now, $1, $2]
          end
          break if faults.size == 4
        end
      end
      due = Array.new(60) { |i| [252 * i, (i + 1) % 2] }
      fail("the LED beside a process that comes back: #{changes}") unless changes.first(60) == due
      due = Array.new(4) { |i| [4008 + 4009 * i, "1 #{i}", "divide_by_zero"] }
      fail("the process that comes back: #{faults}") unless faults == due
    end

    # A string that is no UTF-8, which only a changed image holds, ends the
    # process that sends it and never enters a mailbox.
    def text_sent_unchecked
      source = File.join(@output, "text.sml")
      File.write(source, <<~SML)
        fun main ((), self : string Process.mailbox) =
          (ignore (Process.send (Process.self self, "text")); ignore (Process.receive self))
      SML
      manifest = File.join(@output, "text.toml")
      File.write(manifest, [APP, process("p", start: 1, rest: "mailbox_bytes = 128")].join("\n"))
      image = built(manifest, source, "text") or return
      check("a text sent", Apps.run(tool("test/app_runner_switch"), image, "1000", "0"), 0,
            "0 0 send process 0 0 0400000074657874\n0 0 receive 0400000074657874\n0 0 returned\nquiet\n", "")
      bytes = File.binread(image)
      return fail("a text sent: the image holds it other than once") unless bytes.scan("text").size == 1

      changed = written("changed_text", Apps.sealed(bytes.sub("text", "te\xFFt".b)))
      check("a text that is no UTF-8", Apps.run(tool("test/app_runner_switch"), changed, "1000", "0"), 0,
            "0 0 faulted bad_message\nquiet\n", "")
    end

    # Classes of several processes in both memories beside a spawned one: all
    # that start run to their ends, numbered past no empty slot, and what no
    # engine holds is not loaded.
    def several_classes
      spawned = process("spare", start: 0, rest: "slots = 3\nmemory = \"fast\"")
      started = process("pair", start: 2, rest: "memory = \"fast\"")
      runs = of_classes("classes", spawned, started, process("one", start: 1)) or return
      check("several classes", Apps.run(tool("smlm"), runs), 0, "", "")
      restarts = process("again", start: 1, rest: "restart_limit = 3\nrestart_window_ms = 1000")
      again = of_classes("again", started, restarts.sub('on_fault = "stop"', 'on_fault = "restart-app"')) or return
      check("a class that restarts its app: smlm-verify", Apps.run(tool("smlm-verify"), "app", again), 0, "admitted\n", "")
      check("a class that restarts its app", Apps.run(tool("smlm"), again), REFUSED, "",
            /not loaded \(unsupported\): a fault of a process class restarts the whole app/)
      short = of_classes("short", spawned, started, process("small", start: 1, heap: 16)) or return
      check("the third process short of heap", Apps.run(tool("smlm"), short), FAULTED, "",
            /\Asmlm: #{short}: the process 2 stopped: it ran out of heap \(HeapLimit\), at code offset \d+\.\n/)
      many = of_classes("many", started, process("many", start: 0, heap: 1 << 20, rest: "slots = 65535")) or return
      check("slots past any engine", Apps.run(tool("smlm"), many), REFUSED, "", /the images need more memory than one engine holds/)
    end

    def other_answers(good)
      no_progress(good)
      trees = File.join(@bench, "binary-trees")
      full = built(File.join(trees, "small_heap.toml"), File.join(trees, "binary_trees.sml"), "small") or return
      check("a fault beside a return", Apps.run(tool("smlm"), good, full), FAULTED, "",
            /\Asmlm: #{full}: the process 0 stopped: it ran out of heap \(HeapLimit\), at code offset \d+\.\n/)

      bytes = File.binread(good)
      several_entries
      mailboxes_unused
      device_app_built
      examples_built
      programs_that_need_the_share
      smallest_project_file
      derived_stacks
      text_sent_unchecked
      faults_and_comes_back
      restart_example
      several_classes
      table = Apps.class_table_at(bytes)
      large = Apps.sealed(Apps.with_u32(bytes, table + STACK_AT, 1 << 31))
      check("2 GiB", Apps.run(tool("smlm"), written("large", large)), REFUSED, "", /not loaded: its processes need a block of 2 GiB or more/)
      { [0, 9999] => "entry_function_missing, process class 0", [STACK_AT, 4] => "entry_frame_exceeds_stack, process class 0",
        [STACK_AT, 6] => "class_size_misaligned, process class 0", [8, 0] => "class_size_zero, process class 0",
        [COUNTS_AT, 1] => "class_slots_zero, process class 0", [COUNTS_AT, 1 | 2 << 16] => "class_started_and_spawned, process class 0",
        [MEMORY_AT, 3] => "class_memory_unknown, process class 0" }.each do |(at, value), rule|
        broken = written("broken", Apps.sealed(Apps.with_u32(bytes, table + at, value)))
        check("a class with #{value} at #{at}", Apps.run(tool("smlm-verify"), "app", broken), 1, /refused: #{rule}/, "")
        check("smlm on it", Apps.run(tool("smlm"), broken), REFUSED, "", /refused: #{rule}/)
      end
      uncounted = Apps.sealed(bytes[0...CLASS_COUNT_AT] + "\0\0".b + bytes[CLASS_COUNT_AT + 2..])
      check("a class not counted", Apps.run(tool("smlm-verify"), "app", written("uncounted", uncounted)), 1, /refused: quota_section_size$/, "")
    end
  end
end

exit Apps::Suite.new(*ARGV).run if $PROGRAM_NAME == __FILE__
