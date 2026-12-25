#!/usr/bin/env ruby
# frozen_string_literal: true

# Host timing harness for the benchmark set.
#
# It builds every benchmark as each implementation compared, out of tree in
# a fresh run directory under BUILD/bench-run: the C version natively with
# clang -O2 and to wasm32-wasip1, run by wasm3 and by WAMR's fast and
# classic interpreters and compiled ahead of time by wamrc; the SMLMicro
# program as an image run by the bench runner of each dispatch strategy;
# and, as context where Are We Fast Yet (AWFY) has a port, AWFY's Lua port
# under Lua and LuaJIT without its JIT and its JavaScript port under
# QuickJS; and, where the Benchmarks Game has a pinned page of the program
# (--bg, the directory of the pages BG_PAGES names), its Erlang program
# under BEAM and its OCaml program as bytecode under ocamlrun.
#
# It reports the time of one unit of a benchmark's work, by difference:
# each implementation runs at a small and a large count, and the time is
# (t(large) - t(small)) / (W(large) - W(small)), where W is the work at a
# count. Process startup, image load and runtime setup are the same in both
# runs and cancel. The unit and the check value come from the one harness
# line of the benchmark's ORIGIN.md:
#
# - unit iteration: the count is a number of iterations, given to the C
#   version as its argument, written into a build copy of the SMLMicro
#   program in place of its count constant (the tree's source is only
#   read) and given to AWFY's harness as its inner iterations. W(N) = N
#   and every count checks the same value. Each implementation runs at 1
#   and at the first power of two whose run takes --min-seconds longer
#   than the run at 1, found by doubling, so a fast implementation does as
#   much timed work as a slow one.
# - unit node: binary-trees, whose count is a tree depth. W(N) is the
#   number of nodes built, which is also the check value. Every
#   implementation runs at the two sizes the line names, because the cost
#   of a node depends on the size of the trees.
#
# The runs at count 1 and the doubling runs, or one run at each size, warm
# up and calibrate; a layout probe (below) runs at its plain runner's
# counts. Then each of --rounds rounds runs every implementation in turn,
# the small count and then the large, so a change of load reaches every
# implementation alike; the report is the median over rounds and the
# spread, the largest round's value over the smallest's.
#
# --metric chooses what a round measures: wall time (wall, the default),
# or the user-mode instructions or cycles a hardware-counter tool counts
# for the run's process (pmcstat on FreeBSD, perf stat on Linux; none on
# other hosts, where every cell is unsupported). A counted run collects
# both counters, so the report gives instructions, cycles and their ratio
# (IPC) per unit; the metric chosen is the one whose difference must be
# positive and whose ratios the comparison tables give. Counts do not
# move with other load on the host, as wall time does. pmcstat exits 0
# whatever its command did, so a counted run's exit status is known from
# the warm-up and calibration runs, which run at the same counts without
# the counter tool; a counted run itself is checked by its output. --cpu N
# pins every run to one CPU (cpuset on FreeBSD, taskset on Linux).
#
# With --probe-build, the bench runners of a second build that differs
# only by padding linked ahead of the runtime run in the same rounds as
# smlmicro-STRATEGY-probe; their value over the plain runners' is the
# layout noise floor.
#
# A run counts only when it ends before the deadline, exits 0 (for a
# counted run: its uncounted run at that count did) and its output
# carries the check value. An implementation with a failed or timed-out run
# gives no value, and one whose program, input or counter tool is missing
# is unsupported; the table shows each such status by name. Results go
# only to OUT, rewritten after each benchmark: table.md and results.json
# (every run's measures, the tools' SHA-256).
#
# Every program is in one group of bench/README.md, "Tuning and held-out
# programs": the tuning programs run by default, and the held-out ones
# only under --group held-out, all of them together, by any metric and
# without a layout probe. The report gives each tuning program its rows and
# both groups' means, never a held-out program's own values.
#
# Usage: ruby bench/run.rb --build BUILD --out OUT --clang CLANG
#          --wasi-sysroot DIR --wamr-bin DIR [options]
# BUILD is make's build directory: bin/smlmc beside bin/smlm-verify, and
# runtime/plain/test/bench_runner_<strategy>.

require 'cgi/escape'
require 'digest'
require 'English'
require 'fileutils'
require 'json'
require 'optparse'
require 'rbconfig'
require 'tmpdir'

module BenchRun
  Error = Class.new(StandardError)

  REPO = File.expand_path('..', __dir__)
  STRATEGIES = %w[switch goto tail].freeze

  # The AWFY archive the Lua and JavaScript ports come from, at its pinned
  # revision, and the directory it unpacks to.
  AWFY_SHA256 = 'e6f056068458a93338e72cb43ca1d869a8a12e9c6c4432186f1de96a52b8853f'
  AWFY_TOP = 'are-we-fast-yet-8443f811988b9d8774c5c164abb939cf4a8135b6'

  # A Benchmarks Game program page: its file name and its SHA-256 as fetched
  # from https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/.
  # A page's first <pre> block is the program's source, as HTML.
  BgPage = Data.define(:file, :sha256)

  # The pages the harness runs programs from, by the Benchmarks Game's name
  # for the program and the language.
  BG_PAGES = {
    'binarytrees' => {
      erlang: BgPage.new(file: 'binarytrees-erlang-1.html',
                         sha256: '1c890c3b5a21f7f5fea72e23c27df2d2d5363380f8c2ba88ddb28b824db2da71'),
      ocaml: BgPage.new(file: 'binarytrees-ocaml-5.html',
                        sha256: '30027ed9fc15654266f5f0b5c4c7cde8e9f3e71e17a336da2a48ace4fbf0392c')
    }
  }.freeze

  # One benchmark program: its directory under bench/, the stem of its .c
  # and .sml files, the SMLMicro constant that holds the count, AWFY's name
  # for it where AWFY has a Lua and a JavaScript port (nil where it has
  # none), the Benchmarks Game's name for it where BG_PAGES has its pages
  # (nil where it has none; also the Erlang program's module), the last
  # line the C version prints, with the value in its one group, and the
  # directory under bench/ of the library whose .sml file stands ahead of the
  # program's (nil where it has none; the C version includes its header).
  Program = Data.define(:name, :stem, :constant, :awfy, :bg, :c_result, :library) do
    def initialize(library: nil, **rest) = super
  end

  C_VALUE = /\A(-?\d+)\z/

  PROGRAMS = [
    *%w[bounce list permute queens richards storage towers].map do |name|
      Program.new(name: name, stem: name, constant: 'innerIterations', awfy: name.capitalize, bg: nil,
                  c_result: C_VALUE)
    end,
    *%w[tak aes astar base64 boyer bytecode charger control-loop crc32 crypto cube debounce deltablue dft dot-product
        ethernet-udp fannkuch fasta fft fir flames frame-decoder gaussian-blur hash-table havlak json knuth-bendix lava
        life mandelbrot math-cordic md5 minireact mpuz navier-stokes nsieve-bits number-text oscillator partial-sums
        psdes-random recursive ripples sensor-filter sha1 sha256 sieve sparks splay stepper stream-sieve text-build
        thermostat twenty-four ui].map do |name|
      Program.new(name: name, stem: name.tr('-', '_'), constant: 'iterations', awfy: nil, bg: nil, c_result: C_VALUE)
    end,
    *%w[feed grid rows todo].map do |name|
      Program.new(name: name, stem: name, constant: 'iterations', awfy: nil, bg: nil, c_result: C_VALUE, library: 'components')
    end,
    Program.new(name: 'binary-trees', stem: 'binary_trees', constant: 'n', awfy: nil, bg: 'binarytrees',
                c_result: /\Asum of checks: (-?\d+)\z/)
  ].freeze

  # The list of the set, and the header of its table of groups.
  LIST = File.join(REPO, 'bench', 'README.md')
  GROUPS_HEADER = '| Kind | Tuning | Held-out |'
  GROUPS = %w[tuning held-out].freeze

  # Programs that share an algorithm or a source, all in one group.
  Family = Data.define(:group, :names)

  # Work counted in iterations: the work at count N is N, and every count
  # checks the same value.
  Iterations = Data.define(:check) do
    def unit = 'iteration'
    def smallest = 1
    def work(count) = count
    def check_value(_count) = check
  end

  # Work counted in binary-trees' nodes. The count is a tree depth, and the
  # work at a depth is the number of nodes the program builds, which is
  # also its check value: a stretch tree of depth max + 1, 2^(max - d + 4)
  # trees of each even depth d from 4 to max, and a long-lived tree of
  # depth max, where max is the depth but at least 6; a tree of depth d has
  # 2^(d + 1) - 1 nodes.
  Nodes = Data.define(:sizes) do
    def unit = 'node'
    def smallest = sizes.first

    def work(count)
      max = [6, count].max
      nodes = ->(depth) { 2**(depth + 1) - 1 }
      churn = (4..max).step(2).sum { |depth| 2**(max - depth + 4) * nodes.(depth) }
      nodes.(max + 1) + churn + nodes.(max)
    end

    def check_value(count) = work(count)
  end

  # A program with the workload its ORIGIN.md's harness line gives.
  Benchmark = Data.define(*Program.members, :workload)

  # The harness line of an ORIGIN.md, and its two forms.
  HARNESS_LINE = /\A- Harness:/
  ITERATION_LINE = /\A- Harness: unit iteration, check (?<check>-?\d+)\.\z/
  NODE_LINE = /\A- Harness: unit node, sizes (?<small>\d+) and (?<large>\d+)\.\z/

  # The deepest binary-trees size a harness line may name: a tree of depth
  # d holds 2^(d + 1) - 1 nodes, and a run builds several such trees.
  MAX_NODE_SIZE = 24

  # Why an implementation gives no time: a build or a run failed, a run
  # passed its deadline, or a program or input it needs is missing.
  Failed = Data.define(:reason)
  TimedOut = Data.define(:seconds)
  Unsupported = Data.define(:reason)

  # One implementation: its column in the table; how its output is read
  # (:c, :smlmicro, :awfy, :bg or :evaluator); the build artifact it runs;
  # the tools its runs need (keys of the tools hash); the argv of one run
  # from the artifact, the benchmark and a count; and, for a layout probe,
  # the implementation it shadows.
  Impl = Data.define(:name, :reads, :artifact, :needs, :argv, :probe_of)

  # One process to time: its argv (never passed to a shell) and directory.
  Command = Data.define(:argv, :chdir)

  # A C build run with the count as its one argument: directly when engine
  # is nil, else by the tool named (such as :wasm3).
  def self.c_impl(name, artifact, engine: nil)
    Impl.new(name: name, reads: :c, artifact: artifact, needs: [engine].compact, probe_of: nil,
             argv: lambda { |tools, path, _bench, count|
               prefix = engine ? [tools.fetch(engine)] : []
               [*prefix, path, count.to_s]
             })
  end

  # An SMLMicro image run by the bench runner the tool runner names.
  def self.smlmicro_impl(name, runner, probe_of: nil)
    Impl.new(name: name, reads: :smlmicro, artifact: :image, needs: [runner], probe_of: probe_of,
             argv: ->(tools, image, _bench, _count) { [tools.fetch(runner), image] })
  end

  # An AWFY port run by its harness, one outer iteration of count inner
  # ones; program gives the interpreter's argv from the tools and the
  # port's directory.
  def self.awfy_impl(name, artifact, needs, &program)
    Impl.new(name: name, reads: :awfy, artifact: artifact, needs: needs, probe_of: nil,
             argv: ->(tools, dir, bench, count) { [*program.(tools, dir), bench.awfy, '1', count.to_s] })
  end

  # A Benchmarks Game program built from its page, run with the count as its
  # last argument; program gives the argv before it from the tools, the
  # built artifact and the benchmark.
  def self.bg_impl(name, artifact, needs, &program)
    Impl.new(name: name, reads: :bg, artifact: artifact, needs: needs, probe_of: nil,
             argv: ->(tools, path, bench, count) { [*program.(tools, path, bench), count.to_s] })
  end

  IMPLS = [
    c_impl('c-native', :native),
    c_impl('wasm3', :wasm, engine: :wasm3),
    c_impl('iwasm-fast', :wasm, engine: :iwasm_fast),
    c_impl('iwasm-classic', :wasm, engine: :iwasm_classic),
    c_impl('wamr-aot', :aot, engine: :iwasm_fast),
    *STRATEGIES.map { |s| smlmicro_impl("smlmicro-#{s}", :"runner_#{s}") },
    awfy_impl('lua-5.4', :awfy_lua, [:lua]) { |tools, _dir| [tools.fetch(:lua), 'harness.lua'] },
    awfy_impl('lua-5.5', :awfy_lua, [:lua55]) { |tools, _dir| [tools.fetch(:lua55), 'harness.lua'] },
    awfy_impl('luajit-joff', :awfy_lua, [:luajit]) { |tools, _dir| [tools.fetch(:luajit), '-joff', 'harness.lua'] },
    *{ 'quickjs' => :qjs, 'quickjs-ng' => :qjs_ng }.map do |name, engine|
      awfy_impl(name, :awfy_js, [engine]) do |tools, dir|
        [tools.fetch(engine), '--std', File.join(dir, '..', 'node_shim.js'), dir]
      end
    end,
    # The page's Erlang module, loaded from the run's directory, on the
    # install's one BEAM flavor (JIT or interpreter: a result records which).
    bg_impl('beam', :bg_erlang, %i[erl erlc]) do |tools, _beam, bench|
      [tools.fetch(:erl), '-noshell', '-run', bench.bg, 'main']
    end,
    bg_impl('ocamlrun', :bg_ocaml, %i[ocamlc ocamlrun]) { |tools, byte, _bench| [tools.fetch(:ocamlrun), byte] },
    *STRATEGIES.map { |s| smlmicro_impl("smlmicro-#{s}-probe", :"probe_#{s}", probe_of: "smlmicro-#{s}") }
  ].freeze

  # Enough of Node's CommonJS surface for AWFY's JavaScript harness under
  # QuickJS, which has no require: require of the port's own files,
  # process.argv, process.hrtime, process.stdout.write and process.exit.
  # Its first script argument is the port's directory.
  NODE_SHIM = <<~JS
    const dir = scriptArgs[1];
    const modules = {};
    function require(name) {
      const path = dir + '/' + name.replace(/^\\.\\//, '') + '.js';
      if (!(path in modules)) {
        const source = std.loadFile(path);
        if (source === null) throw new Error('cannot read ' + path);
        const module = { exports: {} };
        modules[path] = module;
        new Function('module', 'exports', 'require', source)(
          module, module.exports, require);
      }
      return modules[path].exports;
    }
    function hrtime(start) {
      const us = os.now();
      let s = Math.floor(us / 1e6);
      let ns = Math.round((us - s * 1e6) * 1000);
      if (start) {
        s -= start[0];
        ns -= start[1];
        if (ns < 0) { s -= 1; ns += 1e9; }
      }
      return [s, ns];
    }
    globalThis.process = {
      argv: ['qjs', 'harness.js'].concat(scriptArgs.slice(2)),
      hrtime: hrtime,
      stdout: { write: (text) => std.out.puts(text) },
      exit: (code) => std.exit(code)
    };
    require('./harness');
  JS

  # What one process did: its wall time, and its exit status and standard
  # output, or nil for both when the deadline killed it.
  Attempt = Data.define(:seconds, :status, :stdout)

  # What a passing run's check compared, by how its output is read: the
  # benchmark's check value, or the AWFY port's own verify of its result.
  CHECKED_BY = { c: 'check value', smlmicro: 'check value', awfy: 'AWFY harness verify', bg: 'check value' }.freeze

  # A run that passed: what it measured (seconds, and for a counted run
  # instructions and cycles) and, for SMLMicro, the fuel it spent.
  Pass = Data.define(:measures, :fuel) do
    def seconds = measures.fetch(:seconds)
  end

  # The two counts an implementation runs at in every round.
  Counts = Data.define(:small, :large)

  # One round of one implementation: its runs at the two counts and, per
  # measure, its value for one unit of work by difference.
  Round = Data.define(:small, :large, :per_unit)

  # What --metric names, by the measure a run records.
  METRICS = { 'wall' => :seconds, 'instructions' => :instructions, 'cycles' => :cycles }.freeze

  # A host's hardware-counter tool: its name; the events it counts, the
  # instructions event first; the argv prefix that runs a command with
  # both counters and writes their counts to a file; the reader of that
  # file's text, giving the two counts or nil; and the tool's path.
  Counter = Data.define(:tool, :events, :prefix, :reader, :path)

  # A counter tool's output file above this many bytes is not read.
  MAX_COUNTER_OUTPUT = 1 << 16

  # One count in a counter tool's output: a decimal of at most 20 digits.
  COUNTER_VALUE = /\A\d{1,20}\z/

  # A line of a Benchmarks Game binary-trees program's output: what was
  # built, a tab, and the check of those trees, their number of nodes. The
  # value of a run is the sum of its checks, as in the C version's last line.
  BG_CHECK = /\t check: (\d{1,20})\z/

  # The doubling of an iteration count stops here: a run that is still
  # under --min-seconds at this count does not depend on the count.
  MAX_COUNT = 1 << 24

  # How every run of a sweep is made: the argv prefix that pins it to a CPU
  # (empty when unpinned), the counter tool of a counted run (a Counter,
  # an Unsupported when the host has none, or nil for wall time), the
  # deadline of each run and the tools by key.
  Sweep = Data.define(:pin, :counter, :timeout, :tools)

  # One implementation of one benchmark, ready to run at a count: artifacts
  # maps an artifact kind and a count to a path, a Failed or an
  # Unsupported; each run's output goes to log_dir, named by the
  # implementation, the count and the run's tag.
  Subject = Data.define(:impl, :bench, :sweep, :artifacts, :log_dir) do
    # A Pass, Failed, TimedOut or Unsupported. A counted run goes through
    # the sweep's counter tool, when it has one.
    def run(count, tag, counted: false)
      tools = sweep.tools
      missing = impl.needs.reject { |tool| tools[tool] }
      return Unsupported.new("#{missing.join(', ')} not found") unless missing.empty?

      artifact = artifacts.(impl.artifact, count)
      return artifact unless artifact.is_a?(String)

      log = File.join(log_dir, "#{impl.name}-#{count}-#{tag}")
      counter = counted && sweep.counter.is_a?(Counter) ? sweep.counter : nil
      counts_file = "#{log}.counters"
      argv = [*sweep.pin, *counter&.prefix&.(counts_file), *impl.argv.(tools, artifact, bench, count)]
      command = Command.new(argv: argv, chdir: File.directory?(artifact) ? artifact : File.dirname(artifact))
      attempt = BenchRun.attempt(command, log: log, timeout: sweep.timeout)
      pass = BenchRun.judge(impl, bench, bench.workload.check_value(count), attempt)
      return pass unless counter
      # A counter tool that cannot start its command (an event the host
      # lacks) leaves no output, which judge reads as the program's fault.
      return Failed.new("#{pass.reason} under #{counter.tool} (log #{File.basename(log)}.err)") if pass.is_a?(Failed)
      return pass unless pass.is_a?(Pass)

      counts = BenchRun.read_counters(counter, counts_file)
      return Failed.new("no #{counter.tool} counts (log #{File.basename(counts_file)})") unless counts

      pass.with(measures: pass.measures.merge(counts))
    rescue Error => e
      Failed.new(e.message)
    end
  end

  module_function

  def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  # A run's standard output above this many bytes is not read.
  MAX_OUTPUT = 1 << 20

  # Runs command with its output in log + ".out" and ".err", killing its
  # process group at the deadline, or when the harness itself is stopped.
  # A program that cannot be started raises Error.
  def attempt(command, log:, timeout:)
    argv = command.argv
    started = now
    # The [program, argv0] pair makes Ruby exec the program directly even
    # when argv has one element; a lone string would go to a shell.
    pid = Process.spawn([argv.first, argv.first], *argv.drop(1),
                        chdir: command.chdir, in: File::NULL,
                        out: "#{log}.out", err: "#{log}.err", pgroup: true)
    waiter = Process.detach(pid)
    begin
      finished = waiter.join(timeout)
    ensure
      kill_group(pid) unless finished
    end
    seconds = now - started
    return Attempt.new(seconds: seconds, status: waiter.value, stdout: output("#{log}.out")) if finished

    waiter.join
    Attempt.new(seconds: seconds, status: nil, stdout: nil)
  rescue SystemCallError => e
    raise Error, "cannot run #{File.basename(argv.first)}: #{e.class.name}"
  end

  # A run's standard output as bytes, or nil when it is too large to read.
  def output(path) = File.size(path) > MAX_OUTPUT ? nil : File.binread(path)

  def kill_group(pid)
    Process.kill(:KILL, -pid)
  rescue Errno::ESRCH
    nil
  end

  # A Pass when the run exited 0 with the check value want, else a Failed
  # or TimedOut. Only numbers parsed from the output reach a reason; the
  # output itself stays in the run's log.
  def judge(impl, bench, want, attempt)
    return TimedOut.new(attempt.seconds) unless attempt.status
    return Failed.new("exit status #{attempt.status.exitstatus || attempt.status}") unless attempt.status.success?
    return Failed.new("output above #{MAX_OUTPUT} bytes") unless attempt.stdout

    value, fuel = read_result(impl.reads, bench, want, attempt.stdout)
    return Failed.new('no result line (a fault or halt, or other output)') if value.nil?
    return Failed.new("check value #{value}, expected #{want}") unless value == want

    Pass.new(measures: { seconds: attempt.seconds }, fuel: fuel)
  end

  # The instructions and cycles a counter tool wrote to path, nil when the
  # file is missing, too large or not in the tool's form. The file is the
  # tool's, about a process the harness does not trust, so it is read with
  # a size bound and every count must be a bounded decimal.
  def read_counters(counter, path)
    return nil unless File.file?(path)

    bytes = File.open(path, 'rb') { |file| file.read(MAX_COUNTER_OUTPUT + 1) } || ''
    return nil if bytes.bytesize > MAX_COUNTER_OUTPUT

    text = bytes.force_encoding(Encoding::UTF_8).scrub('?')
    counts = counter.reader.(text)
    counts && { instructions: counts.fetch(0), cycles: counts.fetch(1) }
  end

  # pmcstat's counting output (-p, -o): a comment line naming each
  # process counter ("#  p/EVENT p/EVENT"), then a line of their counts, in
  # the order the events were given, every print interval (-w, 5 seconds
  # by default) and at the process's exit. Each line counts the events
  # since the line before it (pmcstat's default; -C makes them cumulative),
  # so a run's counts are the sums of its lines. pmcstat names an event
  # without its qualifiers (",usr").
  def read_pmcstat(text, events)
    header, *lines = text.lines.map(&:strip).reject(&:empty?)
    return nil unless header&.start_with?('#') && !lines.empty?
    return nil unless header.delete_prefix('#').split == events.map { |event| "p/#{event.split(',').first}" }

    rows = lines.map(&:split)
    return nil unless rows.all? { |counts| counts.size == events.size && counts.all?(COUNTER_VALUE) }

    rows.transpose.map { |column| column.sum { |count| Integer(count, 10) } }
  end

  # perf stat's CSV output (-x ,): comment lines starting with "#", then a
  # line per event whose first field is its count and third its name. A
  # count perf could not take reads "<not counted>" or "<not supported>".
  def read_perf(text, events)
    rows = text.lines.map(&:strip).reject { |line| line.empty? || line.start_with?('#') }.map { |line| line.split(',') }
    counts = events.map do |event|
      found = rows.select { |row| row[2] == event }
      found.size == 1 && COUNTER_VALUE.match?(found.first[0]) ? Integer(found.first[0], 10) : nil
    end
    counts.all? ? counts : nil
  end

  # The counter tool of host_os, counting events (instructions then cycles)
  # on FreeBSD, or an Unsupported that says why there is none.
  def counter(host_os, pmc_events)
    case host_os
    when /freebsd/
      tool = program('pmcstat') or return Unsupported.new('pmcstat not found')
      # No -C: read_pmcstat sums the lines, which holds only while they are
      # incremental.
      prefix = ->(file) { [tool, *pmc_events.flat_map { |event| ['-p', event] }, '-o', file, '--'] }
      Counter.new(tool: 'pmcstat', events: pmc_events, prefix: prefix,
                  reader: ->(text) { read_pmcstat(text, pmc_events) }, path: tool)
    when /linux/
      tool = program('perf') or return Unsupported.new('perf not found')
      events = %w[instructions:u cycles:u]
      prefix = ->(file) { [tool, 'stat', '-x', ',', '-e', events.join(','), '-o', file, '--'] }
      Counter.new(tool: 'perf', events: events, prefix: prefix,
                  reader: ->(text) { read_perf(text, events) }, path: tool)
    else
      Unsupported.new("no hardware-counter tool on #{host_os}")
    end
  end

  # The argv prefix that pins a run to cpu on host_os; nil cpu pins
  # nothing.
  def pin(host_os, cpu)
    return [] unless cpu

    tool, flag = case host_os
                 when /freebsd/ then %w[cpuset -l]
                 when /linux/ then %w[taskset -c]
                 else raise Error, "--cpu is unsupported on #{host_os}"
                 end
    path = program(tool) or raise Error, "--cpu needs #{tool}, not found"
    [path, flag, cpu.to_s]
  end

  # The value (and fuel) in a run's output, nil when the line is missing.
  # SMLMicro's runner prints main's word in hexadecimal, read as a 32-bit
  # two's-complement integer; the evaluator prints it as SML does. AWFY's harness prints its runtime line only
  # after verifying the result itself, so that line stands for the check
  # value want. Bytes that are not UTF-8 are replaced first, so they fail
  # the match.
  def read_result(reads, bench, want, stdout)
    lines = stdout.dup.force_encoding(Encoding::UTF_8).scrub('?').lines.map(&:chomp)
    case reads
    in :c
      lines.reverse.find { |line| !line.empty? }&.match(bench.c_result)&.then { |m| [Integer(m[1], 10), nil] }
    in :smlmicro
      m = lines.first&.match(/\Areturned ([0-9a-f]{8}) fuel (\d+) /)
      m && [signed32(Integer(m[1], 16)), Integer(m[2], 10)]
    in :evaluator
      lines.first&.match(/\A(~?)(\d+)\z/)&.then { |m| [Integer("#{m[1].tr('~', '-')}#{m[2]}", 10), nil] }
    in :awfy
      prefix = "#{bench.awfy}: iterations=1 runtime: "
      lines.any? { |line| line.start_with?(prefix) } ? [want, nil] : nil
    in :bg
      # Every line must carry a check: one that does not fails the run.
      matches = lines.reject(&:empty?).map { |line| line.match(BG_CHECK) }
      return nil if matches.empty? || matches.include?(nil)

      [matches.sum { |m| Integer(m[1], 10) }, nil]
    end
  end

  def signed32(word) = word >= 2**31 ? word - 2**32 : word

  # The families of the table of groups in text, the list of the set: a row
  # holds a kind of program and the names of its tuning and of its held-out
  # programs, the families separated by spaces and the programs of one family
  # by "+".
  def families(text)
    header, rule, *rows = text.lines(chomp: true).drop_while { |line| line != GROUPS_HEADER }
                               .take_while { |line| line.start_with?('|') }
    raise Error, 'the list of the set has no table of groups' unless header && rule == '|---|---|---|' && !rows.empty?

    found = rows.flat_map do |row|
      cells = row.split('|', -1).map(&:strip)
      raise Error, 'a row of the table of groups has not three cells' unless cells.size == 5

      GROUPS.zip(cells[2, 2]).flat_map { |group, names| names.split.map { |family| Family.new(group:, names: family.split('+')) } }
    end
    twice = found.flat_map(&:names).tally.select { |_, count| count > 1 }.keys
    raise Error, "listed twice in the table of groups: #{twice.join(', ')}" unless twice.empty?

    found
  end

  # The group of each benchmark, by name, from the same table.
  def groups(text) = families(text).flat_map { |family| family.names.map { |name| [name, family.group] } }.to_h

  # The programs opts select: those of the groups asked for, of the tuning
  # group only the ones --only names. A held-out program runs only with its
  # whole group and without a layout probe.
  def selected_programs(opts, group_of)
    ungrouped = PROGRAMS.map(&:name) - group_of.keys
    raise Error, "in no group: #{ungrouped.join(', ')}" unless ungrouped.empty?

    tuning, held_out = PROGRAMS.partition { |p| group_of.fetch(p.name) == 'tuning' }
    only = opts[:only] || tuning.map(&:name)
    refused = only & held_out.map(&:name)
    raise Error, "held out, so run only with the whole group (--group held-out): #{refused.join(', ')}" unless refused.empty?

    unknown = only - tuning.map(&:name)
    raise Error, "no benchmark #{unknown.join(', ')}" unless unknown.empty?
    raise Error, '--only selects tuning programs, and --group leaves them out' if opts[:only] && !opts[:group].include?('tuning')
    raise Error, 'held-out programs run without a layout probe' if opts[:group].include?('held-out') && opts[:probe_build]

    { 'tuning' => tuning.select { |p| only.include?(p.name) }, 'held-out' => held_out }.slice(*opts[:group])
      .each { |group, programs| raise Error, "the #{group} group has no ported program" if programs.empty? }
      .values.flatten
  end

  # The benchmark of program, with the workload of the one harness line of
  # its ORIGIN.md.
  def benchmark(program)
    path = File.join(REPO, 'bench', program.name, 'ORIGIN.md')
    found = File.readlines(path, chomp: true).grep(HARNESS_LINE)
    raise Error, "#{path}: #{found.size} harness lines, expected one" unless found.size == 1

    Benchmark.new(**program.to_h, workload: workload(found.first, path))
  end

  def workload(line, path)
    if (iteration = line.match(ITERATION_LINE))
      return Iterations.new(check: Integer(iteration[:check], 10))
    end

    node = line.match(NODE_LINE) or raise Error, "#{path}: harness line of neither form"
    nodes = Nodes.new(sizes: [node[:small], node[:large]].map { |size| Integer(size, 10) })
    small, large = nodes.sizes
    raise Error, "#{path}: size #{large} is above #{MAX_NODE_SIZE}" if large > MAX_NODE_SIZE
    raise Error, "#{path}: size #{small} builds no fewer nodes than size #{large}" unless nodes.work(small) < nodes.work(large)

    nodes
  end

  # Runs argv to make output, logging beside it; output's path, a Failed or
  # a TimedOut.
  def build_step(argv, output, timeout:)
    result = attempt(Command.new(argv: argv, chdir: File.dirname(output)),
                     log: output, timeout: timeout)
    return TimedOut.new(result.seconds) unless result.status
    return output if result.status.success? && File.file?(output)

    Failed.new("build of #{File.basename(output)} failed (log #{File.basename(output)}.err)")
  end

  # The directory of the benchmark's sources.
  def source_dir(bench) = File.join(REPO, 'bench', bench.name)

  # The SMLMicro program in source_dir, after its library if it has one, with
  # count in place of the count constant; raises unless that constant is
  # defined exactly once.
  def counted_source(bench, count, source_dir = source_dir(bench))
    source = File.read(File.join(source_dir, "#{bench.stem}.sml"))
    definition = /^val #{bench.constant} = \d+$/
    matches = source.scan(definition).size
    raise Error, "#{bench.name}: #{matches} definitions of #{bench.constant}, expected one" unless matches == 1

    library = bench.library ? File.read(File.join(REPO, 'bench', bench.library, "#{bench.library}.sml")) : ''
    library + source.sub(definition, "val #{bench.constant} = #{count}")
  end

  # Builds one benchmark's artifacts in dir from the sources in source_dir
  # and returns a lookup from an artifact kind and a count to a path, a
  # Failed or an Unsupported. The C and wasm builds and the AWFY ports serve
  # every count; an SMLMicro image holds its count. Each is built on first
  # use, so an artifact no selected implementation runs is never built.
  def artifacts(bench, tools, dir, awfy_dir:, bg_dir:, timeout:, source_dir: source_dir(bench))
    FileUtils.mkdir_p(dir)
    c_source = File.join(source_dir, "#{bench.stem}.c")
    out = ->(suffix) { File.join(dir, "#{bench.stem}#{suffix}") }
    port = lambda do |language|
      next Unsupported.new('no AWFY port') unless bench.awfy
      next Unsupported.new('no AWFY archive (--awfy)') unless awfy_dir

      File.join(awfy_dir, 'benchmarks', language)
    end
    # The program of bench's Benchmarks Game page in language, written as
    # NAME.extension (NAME = bench.bg) into a directory of its own and
    # built there by the argv the block gives for that file name, to
    # NAME.built.
    page_program = lambda do |language, extension, built, &argv|
      page = BG_PAGES.dig(bench.bg, language) or next Unsupported.new("no Benchmarks Game #{language} program")
      next Unsupported.new('no Benchmarks Game pages (--bg)') unless bg_dir

      source = bg_source(File.join(bg_dir, page.file), page.sha256)
      next source unless source.is_a?(String)

      build_dir = File.join(dir, "bg-#{language}")
      file = "#{bench.bg}.#{extension}"
      FileUtils.mkdir_p(build_dir)
      File.write(File.join(build_dir, file), source)
      build_step(argv.(file), File.join(build_dir, "#{bench.bg}.#{built}"), timeout: timeout)
    end
    fixed = Hash.new do |built, kind|
      built[kind] =
        case kind
        in :native then build_step([tools[:clang], '-O2', '-o', out.('.native'), c_source, '-lm'], out.('.native'),
                                   timeout: timeout)
        in :wasm if tools[:wasm_ld] && tools[:wasi_sysroot]
          build_step([tools[:clang], '--target=wasm32-wasip1', "--sysroot=#{tools[:wasi_sysroot]}",
                      '-O2', "-fuse-ld=#{tools[:wasm_ld]}", '-o', out.('.wasm'), c_source],
                     out.('.wasm'), timeout: timeout)
        in :wasm then Unsupported.new('wasm-ld or the WASI sysroot not found')
        in :aot
          wasm = built[:wasm]
          if !wasm.is_a?(String) then wasm
          elsif tools[:wamrc] then build_step([tools[:wamrc], '--size-level=0', '-o', out.('.aot'), wasm],
                                              out.('.aot'), timeout: timeout)
          else Unsupported.new('wamrc not found')
          end
        in :awfy_lua then port.('Lua')
        in :awfy_js then port.('JavaScript')
        in :bg_erlang then page_program.(:erlang, 'erl', 'beam') { |file| [tools[:erlc], file] }
        in :bg_ocaml
          page_program.(:ocaml, 'ml', 'byte') { |file| [tools[:ocamlc], '-o', "#{bench.bg}.byte", file] }
        end
    end
    images = Hash.new { |built, count| built[count] = image(bench, tools, out.("-#{count}"), count, source_dir, timeout: timeout) }
    ->(kind, count) { kind == :image ? images[count] : fixed[kind] }
  end

  # The SMLMicro image of bench at count, from the program in source_dir
  # and built from stem.sml beside it: a path, a Failed or an Unsupported.
  def image(bench, tools, stem, count, source_dir, timeout:)
    return Unsupported.new('smlmc not found') unless tools[:smlmc]

    File.write("#{stem}.sml", counted_source(bench, count, source_dir))
    build_step([tools[:smlmc], 'build', "#{stem}.sml", "#{stem}.img"], "#{stem}.img", timeout: timeout)
  end

  # Unpacks the AWFY archive into dir after checking its SHA-256, writes
  # the QuickJS shim beside it, and returns the unpacked tree.
  def unpack_awfy(archive, dir, timeout:)
    digest = Digest::SHA256.file(archive).hexdigest
    raise Error, "#{archive}: SHA-256 #{digest}, expected #{AWFY_SHA256}" unless digest == AWFY_SHA256

    FileUtils.mkdir_p(dir)
    unpacked = attempt(Command.new(argv: ['tar', '-xzf', archive], chdir: dir),
                       log: File.join(dir, 'tar'), timeout: timeout)
    raise Error, "cannot unpack #{archive} (log #{dir}/tar.err)" unless unpacked.status&.success?

    File.write(File.join(dir, AWFY_TOP, 'benchmarks', 'node_shim.js'), NODE_SHIM)
    File.join(dir, AWFY_TOP)
  end

  # A Benchmarks Game page above this many bytes is not read.
  MAX_PAGE = 1 << 20

  # The program source on the Benchmarks Game page at path, whose SHA-256
  # must be sha256: the text of its first <pre> block, markup removed and
  # then character references decoded (in that order, so a decoded "<" is
  # never taken for markup); a Failed when the page is another, or an
  # Unsupported when it is missing. The bytes hashed are the bytes parsed.
  def bg_source(path, sha256)
    name = File.basename(path)
    return Unsupported.new("#{name} not found") unless File.file?(path)

    bytes = File.open(path, 'rb') { |file| file.read(MAX_PAGE + 1) } || ''
    digest = Digest::SHA256.hexdigest(bytes)
    return Failed.new("#{name}: SHA-256 #{digest}, expected #{sha256}") unless digest == sha256

    block = bytes.force_encoding(Encoding::UTF_8).scrub('?')[%r{<pre[^>]*>(.*?)</pre>}m, 1]
    block ? CGI.unescapeHTML(block.gsub(/<[^>]*>/, '')) : Failed.new("#{name}: no <pre> block")
  end

  # The first run of subject at each count that does not pass, else nil.
  # These runs are never counted, so their exit status is always known.
  def warm_up(subject, counts)
    counts.each do |count|
      run = subject.run(count, 'warm-up')
      return run unless run.is_a?(Pass)
    end
    nil
  end

  # The two counts of subject, from runs that also warm it up: a Counts, or
  # what stopped those runs.
  def counts(subject, min_seconds:)
    case subject.bench.workload
    in Nodes(sizes: [small, large])
      warm_up(subject, [small, large]) || Counts.new(small: small, large: large)
    in Iterations
      doubled(subject, min_seconds: min_seconds)
    end
  end

  # Doubles the count from 2 until a run takes min_seconds longer than the
  # run at 1: the small count is 1 and the large one that run's count. A
  # run at 1 warms up first, because the first run of a new executable can
  # take far longer than the next (macOS checks it on first launch) and
  # would stop the doubling early.
  def doubled(subject, min_seconds:)
    base = warm_up(subject, [1]) || subject.run(1, 'calibrate')
    return base unless base.is_a?(Pass)

    count = 2
    loop do
      run = subject.run(count, 'calibrate')
      return run unless run.is_a?(Pass)

      longer = run.seconds - base.seconds
      return Counts.new(small: 1, large: count) if longer >= min_seconds
      return Failed.new("a run at count #{count} took #{format('%.3f', longer)}s longer than at 1") if count >= MAX_COUNT

      count *= 2
    end
  end

  # A layout probe's counts: its plain runner's, after a warm-up at each,
  # so a probe and its runner do the same work in every round.
  def probe_counts(subject, plain)
    return Failed.new("#{subject.impl.probe_of} gave no counts") unless plain.is_a?(Counts)

    warm_up(subject, [plain.small, plain.large]) || plain
  end

  # One round of subject at counts: a Round, or what stopped it. Every
  # measure both runs recorded gives a value per unit, and each must be
  # positive, since a large-count run that costs no more than the small one
  # (work hoisted out of the count's loop) measures nothing.
  def round(subject, counts, tag, metric)
    small = subject.run(counts.small, tag, counted: true)
    return small unless small.is_a?(Pass)

    large = subject.run(counts.large, tag, counted: true)
    return large unless large.is_a?(Pass)

    workload = subject.bench.workload
    work = workload.work(counts.large) - workload.work(counts.small)
    per_unit = small.measures.to_h { |measure, value| [measure, (large.measures.fetch(measure) - value).fdiv(work)] }
    flat = per_unit.reject { |_measure, value| value.positive? }.keys
    return Failed.new("count #{counts.large} measured no more #{flat.join(', ')} than count #{counts.small}") unless flat.empty?

    Round.new(small: small, large: large, per_unit: per_unit)
  end

  # Measures every subject of one benchmark: first the counts of each, then
  # rounds rounds that run every subject still passing in turn. Returns,
  # per implementation name, its last state (Counts while it passes) and
  # the rounds it passed. With no counter tool for a counted metric, every
  # subject is unsupported and nothing runs.
  def measure(subjects, rounds:, min_seconds:, metric:)
    states = {}
    subjects.each do |subject|
      warn "#{subject.bench.name} #{subject.impl.name}: counts"
      impl = subject.impl
      states[impl.name] =
        if subject.sweep.counter.is_a?(Unsupported) then subject.sweep.counter
        elsif impl.probe_of then probe_counts(subject, states[impl.probe_of])
        else counts(subject, min_seconds: min_seconds)
        end
    end
    passed = subjects.to_h { |subject| [subject.impl.name, []] }
    (1..rounds).each do |index|
      warn "#{subjects.first.bench.name}: round #{index}"
      subjects.each do |subject|
        name = subject.impl.name
        next unless states[name].is_a?(Counts)

        result = round(subject, states[name], "round-#{index}", metric)
        result.is_a?(Round) ? passed[name] << result : states[name] = result
      end
    end
    states.to_h { |name, state| [name, [state, passed[name]]] }
  end

  def median(values)
    sorted = values.sort
    middle = sorted.size / 2
    sorted.size.odd? ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
  end

  # One implementation's cell: its status, and when it passed every round,
  # the median, smallest and largest time per unit, the spread and
  # SMLMicro's fuel per unit. SMLMicro's fuel is a function of the program
  # and the count alone, so rounds that spend different fuel at one count
  # fail.
  def summary(state, rounds, workload)
    raw = rounds.map do |r|
      { per_unit: r.per_unit, small: r.small.measures, large: r.large.measures,
        small_fuel: r.small.fuel, large_fuel: r.large.fuel }
    end
    fuels = %i[small_fuel large_fuel].map { |key| raw.map { |r| r[key] }.uniq }
    state = Failed.new("fuel differs between rounds: #{fuels.map { |f| f.join('/') }.join(', ')}") if
      state.is_a?(Counts) && fuels.any? { |f| f.size > 1 }
    case state
    in Counts(small:, large:)
      small_fuel, large_fuel = fuels.map(&:first)
      per_unit = rounds.first.per_unit.keys.to_h { |measure| [measure, stats(rounds.map { |r| r.per_unit.fetch(measure) })] }
      { status: 'ok', small: small, large: large, per_unit: per_unit,
        fuel_per_unit: small_fuel && (large_fuel - small_fuel).fdiv(workload.work(large) - workload.work(small)),
        rounds: raw }
    in Failed(reason:) then { status: 'failed', reason: reason, rounds: raw }
    in TimedOut(seconds:) then { status: 'timed out', reason: "after #{seconds.round}s", rounds: raw }
    in Unsupported(reason:) then { status: 'unsupported', reason: reason }
    end
  end

  # The median, smallest and largest of a measure's per-unit values, and
  # their spread (largest over smallest; nil unless every value is
  # positive).
  def stats(values)
    { median: median(values), min: values.min, max: values.max,
      spread: values.min.positive? ? values.max / values.min : nil }
  end

  # A value per unit of a measure: seconds in microseconds, counts as they
  # are, each to four significant digits.
  def per_unit_text(measure, value) = format('%.4g', measure == :seconds ? value * 1e6 : value)

  def cell(summary, &value) = summary[:status] == 'ok' ? value.(summary) : summary[:status]

  # A passing cell's median per unit of measure.
  def median_of(cell, measure) = cell[:per_unit].fetch(measure)[:median]

  # SMLMicro's best median of measure over the strategies (the plain
  # runners), divided by a baseline's.
  def ratio(cells, baseline, measure)
    best = best_smlmicro(cells, measure)
    base = cells[baseline]
    best && base&.dig(:status) == 'ok' ? format('%.2f', median_of(best, measure) / median_of(base, measure)) : 'n/a'
  end

  def best_smlmicro(cells, measure)
    STRATEGIES.filter_map { |s| cells["smlmicro-#{s}"] }.select { |c| c[:status] == 'ok' }
              .min_by { |c| median_of(c, measure) }
  end

  # Each probe's median of measure over its plain runner's.
  def probe_ratios(cells, measure)
    STRATEGIES.to_h do |s|
      plain, probe = cells["smlmicro-#{s}"], cells["smlmicro-#{s}-probe"]
      ok = [plain, probe].all? { |c| c&.dig(:status) == 'ok' }
      [s, ok ? median_of(probe, measure) / median_of(plain, measure) : nil]
    end
  end

  MEASURE_TITLES = { seconds: 'Time per unit (us', instructions: 'Instructions per unit (user mode',
                     cycles: 'Cycles per unit (user mode' }.freeze

  # The report: both groups' means, the held-out programs' statuses when one
  # gave no value, and the tuning programs' own rows. sizes holds how many
  # programs each group has.
  def report(results, impls, metric, sizes)
    tuning, held_out = GROUPS.map { |group| results.select { |r| r[:group] == group } }
    [means({ 'tuning' => tuning, 'held-out' => held_out }, impls, metric, sizes), statuses(held_out, impls),
     (table(tuning, impls, metric) unless tuning.empty?)].compact.join("\n")
  end

  # What a run by metric reports per unit: a counted run gives both counters.
  def measures(metric) = metric == :seconds ? [:seconds] : %i[instructions cycles]

  # Each group's geometric mean per unit of each of the metric's measures, a
  # table per measure: the ratio of two runs' means is the mean ratio of
  # their programs.
  def means(by_group, impls, metric, sizes)
    measures(metric).map do |measure|
      rows = by_group.map do |group, results|
        size = sizes.fetch(group, 0)
        [group, "#{results.size} of #{size}", *impls.map { |impl| mean_cell(results.map { |r| r[:cells][impl.name] }, size, measure) }]
      end
      "### Group means: #{MEASURE_TITLES.fetch(measure)}, geometric mean of the programs' medians)\n\n" \
        "#{markdown(['group', 'programs run', *impls.map(&:name)], rows)}"
    end.join("\n")
  end

  # The mean of one implementation's cells over a group of size programs, or
  # why there is none. A mean over part of a group compares with no other
  # run's, and one that grows program by program gives each program's own
  # value away, as the mean of a group of one does. Only the metric's own
  # medians are sure to be positive, so a program whose other counter is not
  # gives no value.
  def mean_cell(cells, size, measure)
    return 'not run' if cells.empty?
    return 'group not complete' if cells.size < size
    return 'one program, no mean' if size == 1

    values = cells.select { |c| c[:status] == 'ok' }.map { |c| median_of(c, measure) }.select(&:positive?)
    return "#{values.size} of #{size} gave a value" if values.size < size

    per_unit_text(measure, Math.exp(values.sum { |v| Math.log(v) } / size))
  end

  # The status of every held-out program, or nil when all are ok.
  def statuses(held_out, impls)
    rows = held_out.map { |r| [r[:name], *impls.map { |i| r[:cells][i.name][:status] }] }
    return nil if rows.all? { |_, *cells| cells.all?('ok') }

    "### Held-out programs: statuses\n\n#{markdown(['benchmark', *impls.map(&:name)], rows)}"
  end

  # The tuning programs' rows: per unit the metric's values (with a
  # counter, both counters' and IPC), spread, counts and fuel, and the
  # ratios and probe floor in the metric.
  def table(results, impls, metric)
    names = impls.map(&:name)
    per_bench = ->(&row) { results.map { |r| [r[:name], *row.(r)] } }
    by_impl = ->(&value) { per_bench.() { |r| names.map { |n| cell(r[:cells][n]) { |c| value.(c) } } } }
    tables = measures(metric).map do |measure|
      ["#{MEASURE_TITLES.fetch(measure)}, median over rounds)",
       markdown(['benchmark', 'unit', *names],
                per_bench.() { |r| [r[:unit], *names.map { |n| cell(r[:cells][n]) { |c| per_unit_text(measure, median_of(c, measure)) } }] })]
    end
    if metric != :seconds
      tables << ['Instructions per cycle (median instructions over median cycles)',
                 markdown(['benchmark', *names],
                          by_impl.() { |c| format('%.2f', median_of(c, :instructions) / median_of(c, :cycles)) })]
    end
    tables.push(
      ["Spread of #{metric} per unit (largest round over smallest)",
       markdown(['benchmark', *names],
                by_impl.() { |c| (spread = c[:per_unit].fetch(metric)[:spread]) ? format('%.4f', spread) : 'n/a' })],
      ['Counts (small / large)', markdown(['benchmark', *names], by_impl.() { |c| "#{c[:small]} / #{c[:large]}" })],
      ['SMLMicro fuel per unit',
       markdown(['benchmark', *STRATEGIES.map { |s| "smlmicro-#{s}" }],
                per_bench.() { |r| STRATEGIES.map { |s| fuel_cell(r[:cells]["smlmicro-#{s}"]) } })],
      ["Best SMLMicro strategy over each baseline, in #{metric}",
       markdown(%w[benchmark best c-native wasm3 iwasm-fast iwasm-classic wamr-aot],
                per_bench.() do |r|
                  [best_smlmicro(r[:cells], metric)&.dig(:impl) || 'n/a',
                   *%w[c-native wasm3 iwasm-fast iwasm-classic wamr-aot].map { |b| ratio(r[:cells], b, metric) }]
                end)]
    )
    if impls.any?(&:probe_of)
      tables << ["Layout probe: probe build over plain build in #{metric}, and the noise floor (largest distance from 1)",
                 markdown(['benchmark', *STRATEGIES, 'noise floor'],
                          per_bench.() do |r|
                            ratios = probe_ratios(r[:cells], metric)
                            known = ratios.values.compact
                            [*ratios.values.map { |v| v ? format('%.3f', v) : 'n/a' },
                             known.empty? ? 'n/a' : format('%.2f%%', known.map { |v| (v - 1).abs }.max * 100)]
                          end)]
    end
    tables.map { |title, body| "### #{title}\n\n#{body}" }.join("\n")
  end

  def fuel_cell(summary)
    return 'n/a' unless summary

    cell(summary) { |c| c[:fuel_per_unit] ? format('%.1f', c[:fuel_per_unit]) : 'n/a' }
  end

  def markdown(header, rows)
    [header, header.map { '---' }, *rows].map { |row| "| #{row.join(' | ')} |\n" }.join
  end

  # The tree's commit, "-dirty" when it has changes, "unknown" when git
  # cannot say.
  def commit
    head = IO.popen(['git', '-C', REPO, 'rev-parse', 'HEAD'], err: File::NULL, &:read).chomp
    return 'unknown' unless $CHILD_STATUS.success?

    clean = IO.popen(['git', '-C', REPO, 'status', '--porcelain'], err: File::NULL, &:read).empty?
    clean ? head : "#{head}-dirty"
  rescue SystemCallError
    'unknown'
  end

  # Each tool's file name and SHA-256, or "not found"; the directories a
  # host keeps them in stay out of the results.
  def tool_digests(tools)
    tools.except(:wasi_sysroot).transform_values do |path|
      path ? { file: File.basename(path), sha256: Digest::SHA256.file(path).hexdigest } : 'not found'
    end
  end

  # Refuses a probe build whose bench runner of some strategy is the plain
  # build's: its ratios would measure nothing.
  def distinct_probes!(tools)
    STRATEGIES.each do |s|
      plain, probe = tools[:"runner_#{s}"], tools[:"probe_#{s}"]
      next unless plain && probe
      next unless Digest::SHA256.file(plain).hexdigest == Digest::SHA256.file(probe).hexdigest

      raise Error, "--probe-build: bench_runner_#{s} is identical to the plain build's"
    end
  end

  # Refuses dir (an absolute path) when it lies in the source tree, else
  # creates it. Real paths (links resolved, from dir's nearest existing
  # ancestor) are compared without case, as macOS volumes compare names.
  def outside_tree!(dir)
    existing = dir
    existing = File.dirname(existing) until File.exist?(existing)
    real = File.join(File.realpath(existing), dir.delete_prefix(existing)).downcase
    repo = File.realpath(REPO).downcase
    raise Error, "#{dir} is inside the source tree" if real == repo || real.start_with?("#{repo}/")

    FileUtils.mkdir_p(dir)
  end

  def options(argv)
    opts = { rounds: 5, min_seconds: 1.0, timeout: 600, only: nil, group: ['tuning'],
             impls: IMPLS.reject(&:probe_of).map(&:name), wasm_ld: 'wasm-ld', wasm3: 'wasm3',
             lua: 'lua5.4', lua55: 'lua5.5', luajit: 'luajit', qjs: 'qjs', qjs_ng: 'qjs-ng',
             erl: 'erl', erlc: 'erlc', ocamlc: 'ocamlc', ocamlrun: 'ocamlrun',
             metric: 'wall', cpu: nil, pmc_instructions: 'instructions,usr', pmc_cycles: 'unhalted-cycles,usr' }
    parser = OptionParser.new do |o|
      o.banner = 'Usage: ruby bench/run.rb --build DIR --out DIR --clang PATH --wasi-sysroot DIR ' \
                 '--wamr-bin DIR [options]'
      %i[build out clang wasi_sysroot wamr_bin awfy bg probe_build wasm_ld wasm3 lua lua55 luajit qjs qjs_ng erl erlc
         ocamlc ocamlrun].each do |key|
        o.on("--#{key.to_s.tr('_', '-')} PATH", String) { |v| opts[key] = v }
      end
      o.on('--rounds N', Integer, 'rounds over every implementation (default 5)') { |v| opts[:rounds] = v }
      o.on('--min-seconds S', Float, 'how much longer than at count 1 the large-count run of an iteration benchmark takes (default 1)') do |v|
        opts[:min_seconds] = v
      end
      o.on('--timeout SECS', Integer, 'deadline of each run (default 600)') { |v| opts[:timeout] = v }
      o.on('--group NAMES', Array, 'groups to run: tuning, held-out or both (default tuning)') { |v| opts[:group] = v }
      o.on('--only NAMES', Array, 'tuning programs to run (default all)') { |v| opts[:only] = v }
      o.on('--impls NAMES', Array, 'implementations to run (default all)') { |v| opts[:impls] = v }
      o.on('--metric NAME', METRICS.keys, "what a round measures: #{METRICS.keys.join(', ')} (default wall)") do |v|
        opts[:metric] = v
      end
      o.on('--cpu N', Integer, 'pin every run to CPU N (FreeBSD, Linux)') { |v| opts[:cpu] = v }
      o.on('--pmc-instructions EVENT', String, 'pmcstat instructions event (default instructions,usr)') do |v|
        opts[:pmc_instructions] = v
      end
      o.on('--pmc-cycles EVENT', String, 'pmcstat cycles event (default unhalted-cycles,usr)') do |v|
        opts[:pmc_cycles] = v
      end
    end
    parser.parse!(argv)
    missing = %i[build out clang wasi_sysroot wamr_bin].reject { |key| opts[key] }
    raise Error, "#{parser.banner}\nmissing: #{missing.join(', ')}" unless missing.empty? && argv.empty?
    raise Error, '--rounds must be at least 1' unless opts[:rounds] >= 1
    raise Error, '--min-seconds must be positive' unless opts[:min_seconds].positive?
    raise Error, '--timeout must be at least 1' unless opts[:timeout] >= 1
    raise Error, '--min-seconds must be below --timeout' unless opts[:min_seconds] < opts[:timeout]
    raise Error, '--cpu must not be negative' if opts[:cpu]&.negative?
    %i[only impls group].each { |key| raise Error, "--#{key} names nothing" if opts[key]&.empty? }
    unknown = opts[:group] - GROUPS
    raise Error, "no group #{unknown.join(', ')}" unless unknown.empty?
    raise Error, 'a pmcstat event must be a name with optional qualifiers' unless
      [opts[:pmc_instructions], opts[:pmc_cycles]].all?(PMC_EVENT)

    opts
  end

  # A pmcstat event specification: a name and comma-separated qualifiers.
  PMC_EVENT = /\A[A-Za-z0-9_][A-Za-z0-9_.-]*(,[A-Za-z0-9_=.-]+)*\z/

  # The implementations opts select, in table order; a layout probe runs
  # beside its plain runner when a probe build is given.
  def selected_impls(opts)
    unknown = opts[:impls] - IMPLS.reject(&:probe_of).map(&:name)
    raise Error, "no implementation #{unknown.join(', ')}" unless unknown.empty?

    IMPLS.select do |impl|
      impl.probe_of ? opts[:probe_build] && opts[:impls].include?(impl.probe_of) : opts[:impls].include?(impl.name)
    end
  end

  def executable(path) = File.file?(path) && File.executable?(path) ? path : nil

  # The executable name names: a path, or a name looked up on PATH; nil
  # when there is none.
  def program(name)
    return executable(File.expand_path(name)) if name.include?('/')

    ENV.fetch('PATH', '').split(':').map { |dir| File.join(dir, name) }.find { |path| executable(path) }
  end

  # Every tool by key, its path or nil when it is missing; clang, which
  # builds every C version, is required.
  def tools(opts)
    runners = lambda do |build, key|
      STRATEGIES.to_h do |s|
        [:"#{key}_#{s}", executable(File.join(build, 'runtime', 'plain', 'test', "bench_runner_#{s}"))]
      end
    end
    build = File.expand_path(opts[:build])
    wamr = File.expand_path(opts[:wamr_bin])
    sysroot = File.expand_path(opts[:wasi_sysroot])
    clang = program(opts[:clang]) or raise Error, "#{opts[:clang]} not found"
    { clang: clang, wasi_sysroot: File.directory?(sysroot) ? sysroot : nil,
      wasm_ld: program(opts[:wasm_ld]), wasm3: program(opts[:wasm3]),
      iwasm_fast: executable(File.join(wamr, 'iwasm-fast')),
      iwasm_classic: executable(File.join(wamr, 'iwasm-classic')),
      wamrc: executable(File.join(wamr, 'wamrc')), lua: program(opts[:lua]), lua55: program(opts[:lua55]),
      luajit: program(opts[:luajit]),
      qjs: program(opts[:qjs]), qjs_ng: program(opts[:qjs_ng]), erl: program(opts[:erl]), erlc: program(opts[:erlc]),
      ocamlc: program(opts[:ocamlc]), ocamlrun: program(opts[:ocamlrun]),
      smlmc: executable(File.join(build, 'bin', 'smlmc')),
      **runners.(build, 'runner'),
      **(opts[:probe_build] ? runners.(File.expand_path(opts[:probe_build]), 'probe') : {}) }.freeze
  end

  def main(argv)
    opts = options(argv)
    group_of = groups(File.read(LIST))
    sizes = PROGRAMS.map { |p| group_of[p.name] }.tally
    benches = selected_programs(opts, group_of).map { |program| benchmark(program) }
    # Every count constant is checked before the first run, so a program
    # that cannot be counted stops the sweep before it measures anything.
    benches.each { |bench| counted_source(bench, 1) }
    impls = selected_impls(opts)
    metric = METRICS.fetch(opts[:metric])
    runs = File.join(File.expand_path(opts[:build]), 'bench-run')
    out = File.expand_path(opts[:out])
    host_os = RbConfig::CONFIG.fetch('host_os')
    tools = tools(opts)
    distinct_probes!(tools)
    sweep = Sweep.new(pin: pin(host_os, opts[:cpu]), tools: tools, timeout: opts[:timeout],
                      counter: metric == :seconds ? nil : counter(host_os, [opts[:pmc_instructions], opts[:pmc_cycles]]))
    [runs, out].each { |dir| outside_tree!(dir) }
    # One directory per invocation, so two runs on one BUILD do not share
    # artifacts or logs.
    work = Dir.mktmpdir('run-', runs)
    warn "run directory #{work}"
    header = { commit: commit, host_os: host_os, metric: opts[:metric], cpu: opts[:cpu],
               counter: counter_record(sweep.counter), rounds: opts[:rounds], min_seconds: opts[:min_seconds],
               timeout: opts[:timeout], awfy_sha256: AWFY_SHA256, tools: tool_digests(tools) }
    awfy_dir = opts[:awfy] && unpack_awfy(File.expand_path(opts[:awfy]), File.join(work, 'awfy'),
                                          timeout: opts[:timeout])
    results = []
    benches.each do |bench|
      dir = File.join(work, bench.name)
      lookup = artifacts(bench, tools, dir, awfy_dir: awfy_dir, bg_dir: opts[:bg] && File.expand_path(opts[:bg]),
                                                timeout: opts[:timeout])
      subjects = impls.map { |impl| Subject.new(impl: impl, bench: bench, sweep: sweep, artifacts: lookup, log_dir: dir) }
      cells = measure(subjects, rounds: opts[:rounds], min_seconds: opts[:min_seconds], metric: metric)
              .to_h do |name, (state, rounds)|
                impl = impls.find { |i| i.name == name }
                [name, summary(state, rounds, bench.workload).merge(impl: name, checked_by: CHECKED_BY.fetch(impl.reads))]
              end
      results << { name: bench.name, group: group_of.fetch(bench.name), unit: bench.workload.unit, cells: cells }
      # Written after every benchmark, so a later error leaves what
      # completed.
      replace(File.join(out, 'results.json'), JSON.pretty_generate(**header, benchmarks: results))
      replace(File.join(out, 'table.md'), report(results, impls, metric, sizes))
    end
    puts report(results, impls, metric, sizes)
  end

  # Writes text to path through a temporary file renamed over it, so an
  # interrupted sweep leaves the last complete file.
  def replace(path, text)
    File.write("#{path}.tmp", text)
    File.rename("#{path}.tmp", path)
  end

  # What results.json records of the counter tool: none for wall time, its
  # name, events and the SHA-256 of its executable, or why it is
  # unsupported.
  def counter_record(counter)
    case counter
    in nil then nil
    in Counter(tool:, events:, path:) then { tool: tool, events: events, sha256: Digest::SHA256.file(path).hexdigest }
    in Unsupported(reason:) then { unsupported: reason }
    end
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    BenchRun.main(ARGV)
  rescue BenchRun::Error, OptionParser::ParseError => e
    warn "bench/run.rb: #{e.message}"
    exit 2
  end
end
