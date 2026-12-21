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
# QuickJS.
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
#   and at the first power of two whose run takes --min-seconds, found by
#   doubling, so a fast implementation does as much timed work as a slow
#   one.
# - unit node: binary-trees, whose count is a tree depth. W(N) is the
#   number of nodes built, which is also the check value. Every
#   implementation runs at the two sizes the line names, because the cost
#   of a node depends on the size of the trees.
#
# A run at count 1 and the doubling runs, or one run at the large size,
# warm up. Then each of --rounds rounds runs every implementation in turn,
# the small count and then the large, so a change of load reaches every
# implementation alike;
# the report is the median over rounds and the spread, the largest round's
# time over the smallest's. With --probe-build, the bench runners of a
# second build that differs only by padding linked ahead of the runtime
# run in the same rounds as smlmicro-STRATEGY-probe;
# their time over the plain runners' is the layout noise floor.
#
# A run counts only when it exits 0 before the deadline and its output
# carries the check value. An implementation with a failed or timed-out run
# gives no time, and one whose program or input is missing is unsupported;
# the table shows each such status by name. Results go only to OUT:
# table.md and results.json (every run's time, the tools' SHA-256).
#
# Usage: ruby bench/run.rb --build BUILD --out OUT --clang CLANG
#          --wasi-sysroot DIR --wamr-bin DIR [options]
# BUILD is make's build directory: bin/smlmc beside bin/smlm-verify, and
# runtime/plain/test/bench_runner_<strategy>.

require 'digest'
require 'English'
require 'fileutils'
require 'json'
require 'optparse'
require 'tmpdir'

module BenchRun
  Error = Class.new(StandardError)

  REPO = File.expand_path('..', __dir__)
  STRATEGIES = %w[switch goto tail].freeze

  # The AWFY archive the Lua and JavaScript ports come from, at its pinned
  # revision, and the directory it unpacks to.
  AWFY_SHA256 = 'e6f056068458a93338e72cb43ca1d869a8a12e9c6c4432186f1de96a52b8853f'
  AWFY_TOP = 'are-we-fast-yet-8443f811988b9d8774c5c164abb939cf4a8135b6'

  # One benchmark program: its directory under bench/, the stem of its .c
  # and .sml files, the SMLMicro constant that holds the count, AWFY's name
  # for it where AWFY has a Lua and a JavaScript port (nil where it has
  # none), and the last line the C version prints, with the value in its
  # one group.
  Program = Data.define(:name, :stem, :constant, :awfy, :c_result)

  C_VALUE = /\A(-?\d+)\z/

  PROGRAMS = [
    *%w[bounce list permute queens richards storage towers].map do |name|
      Program.new(name: name, stem: name, constant: 'innerIterations', awfy: name.capitalize,
                  c_result: C_VALUE)
    end,
    Program.new(name: 'tak', stem: 'tak', constant: 'iterations', awfy: nil, c_result: C_VALUE),
    Program.new(name: 'binary-trees', stem: 'binary_trees', constant: 'n', awfy: nil,
                c_result: /\Asum of checks: (-?\d+)\z/)
  ].freeze

  # Work counted in iterations: the work at count N is N, and every count
  # checks the same value.
  Iterations = Data.define(:check) do
    def unit = 'iteration'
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

  # Why an implementation gives no time: a build or a run failed, a run
  # passed its deadline, or a program or input it needs is missing.
  Failed = Data.define(:reason)
  TimedOut = Data.define(:seconds)
  Unsupported = Data.define(:reason)

  # One implementation: its column in the table; how its output is read
  # (:c, :smlmicro or :awfy); the build artifact it runs; the tools its runs
  # need (keys of the tools hash); the argv of one run from the artifact,
  # the benchmark and a count; and, for a layout probe, the implementation
  # it shadows.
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
  CHECKED_BY = { c: 'check value', smlmicro: 'check value', awfy: 'AWFY harness verify' }.freeze

  # A run that passed: its wall time and, for SMLMicro, the fuel it spent.
  Pass = Data.define(:seconds, :fuel)

  # The two counts an implementation runs at in every round.
  Counts = Data.define(:small, :large)

  # One round of one implementation: its runs at the two counts and the
  # time of one unit of work by difference.
  Round = Data.define(:small, :large, :per_unit)

  # The doubling of an iteration count stops here: a run that is still
  # under --min-seconds at this count does not depend on the count.
  MAX_COUNT = 1 << 24

  # One implementation of one benchmark, ready to run at a count: artifacts
  # maps an artifact kind and a count to a path, a Failed or an
  # Unsupported; each run's output goes to log_dir, named by the
  # implementation, the count and the run's tag.
  Subject = Data.define(:impl, :bench, :tools, :artifacts, :timeout, :log_dir) do
    # A Pass, Failed, TimedOut or Unsupported.
    def run(count, tag)
      missing = impl.needs.reject { |tool| tools[tool] }
      return Unsupported.new("#{missing.join(', ')} not found") unless missing.empty?

      artifact = artifacts.(impl.artifact, count)
      return artifact unless artifact.is_a?(String)

      command = Command.new(argv: impl.argv.(tools, artifact, bench, count),
                            chdir: File.directory?(artifact) ? artifact : File.dirname(artifact))
      attempt = BenchRun.attempt(command, log: File.join(log_dir, "#{impl.name}-#{count}-#{tag}"),
                                          timeout: timeout)
      BenchRun.judge(impl, bench, bench.workload.check_value(count), attempt)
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
    raise Error, "cannot run #{argv.first}: #{e.class.name}"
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

    Pass.new(seconds: attempt.seconds, fuel: fuel)
  end

  # The value (and fuel) in a run's output, nil when the line is missing.
  # SMLMicro's runner prints main's word in hexadecimal, read as a 32-bit
  # two's-complement integer. AWFY's harness prints its runtime line only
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
    in :awfy
      prefix = "#{bench.awfy}: iterations=1 runtime: "
      lines.any? { |line| line.start_with?(prefix) } ? [want, nil] : nil
    end
  end

  def signed32(word) = word >= 2**31 ? word - 2**32 : word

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
    raise Error, "#{path}: size #{small} builds no fewer nodes than size #{large}" unless nodes.work(small) < nodes.work(large)

    nodes
  end

  # Runs argv to make output, logging beside it; output's path or a Failed.
  def build_step(argv, output, timeout:)
    result = attempt(Command.new(argv: argv, chdir: File.dirname(output)),
                     log: output, timeout: timeout)
    return output if result.status&.success? && File.file?(output)

    Failed.new("build of #{File.basename(output)} failed (log #{output}.err)")
  end

  # A copy of the SMLMicro program with count in place of the count
  # constant; raises unless that constant is defined exactly once.
  def counted_source(bench, count)
    source = File.read(File.join(REPO, 'bench', bench.name, "#{bench.stem}.sml"))
    definition = /^val #{bench.constant} = \d+$/
    matches = source.scan(definition).size
    raise Error, "#{bench.name}: #{matches} definitions of #{bench.constant}, expected one" unless matches == 1

    source.sub(definition, "val #{bench.constant} = #{count}")
  end

  # Builds one benchmark's artifacts in dir and returns a lookup from an
  # artifact kind and a count to a path, a Failed or an Unsupported. The C
  # and wasm builds and the AWFY ports serve every count; an SMLMicro image
  # holds its count and is built on first use, one per count.
  def artifacts(bench, tools, dir, awfy_dir:, timeout:)
    FileUtils.mkdir_p(dir)
    c_source = File.join(REPO, 'bench', bench.name, "#{bench.stem}.c")
    out = ->(suffix) { File.join(dir, "#{bench.stem}#{suffix}") }
    wasm = if tools[:wasm_ld] && tools[:wasi_sysroot]
             build_step([tools[:clang], '--target=wasm32-wasip1', "--sysroot=#{tools[:wasi_sysroot]}",
                         '-O2', "-fuse-ld=#{tools[:wasm_ld]}", '-o', out.('.wasm'), c_source],
                        out.('.wasm'), timeout: timeout)
           else
             Unsupported.new('wasm-ld or the WASI sysroot not found')
           end
    aot = if !wasm.is_a?(String) then wasm
          elsif tools[:wamrc] then build_step([tools[:wamrc], '--size-level=0', '-o', out.('.aot'), wasm],
                                              out.('.aot'), timeout: timeout)
          else Unsupported.new('wamrc not found')
          end
    port = lambda do |language|
      next Unsupported.new('no AWFY port') unless bench.awfy
      next Unsupported.new('no AWFY archive (--awfy)') unless awfy_dir

      File.join(awfy_dir, 'benchmarks', language)
    end
    fixed = { native: build_step([tools[:clang], '-O2', '-o', out.('.native'), c_source], out.('.native'),
                                 timeout: timeout),
              wasm: wasm, aot: aot, awfy_lua: port.('Lua'), awfy_js: port.('JavaScript') }
    images = Hash.new { |built, count| built[count] = image(bench, tools, out.("-#{count}"), count, timeout: timeout) }
    ->(kind, count) { kind == :image ? images[count] : fixed.fetch(kind) }
  end

  # The SMLMicro image of bench at count, built from stem.sml beside it: a
  # path, a Failed or an Unsupported.
  def image(bench, tools, stem, count, timeout:)
    return Unsupported.new('smlmc not found') unless tools[:smlmc]

    File.write("#{stem}.sml", counted_source(bench, count))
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

  # The two counts of subject, from runs that also warm it up: a Counts, or
  # what stopped those runs.
  def counts(subject, min_seconds:)
    case subject.bench.workload
    in Nodes(sizes: [small, large])
      warm = subject.run(large, 'warm-up')
      warm.is_a?(Pass) ? Counts.new(small: small, large: large) : warm
    in Iterations
      doubled(subject, min_seconds: min_seconds)
    end
  end

  # Doubles the count from 1 until a run takes min_seconds: the small count
  # is 1 and the large one that run's count, or 2 when the first run
  # already takes min_seconds. A run at 1 warms up first, because the first
  # run of a new executable can take far longer than the next (macOS checks
  # it on first launch) and would stop the doubling early.
  def doubled(subject, min_seconds:)
    warm = subject.run(1, 'warm-up')
    return warm unless warm.is_a?(Pass)

    count = 1
    loop do
      run = subject.run(count, 'calibrate')
      return run unless run.is_a?(Pass)
      return Counts.new(small: 1, large: [count, 2].max) if run.seconds >= min_seconds
      return Failed.new("a run at count #{count} took #{format('%.3f', run.seconds)}s") if count >= MAX_COUNT

      count *= 2
    end
  end

  # One round of subject at counts: a Round, or what stopped it.
  def round(subject, counts, tag)
    small = subject.run(counts.small, tag)
    return small unless small.is_a?(Pass)

    large = subject.run(counts.large, tag)
    return large unless large.is_a?(Pass)

    work = subject.bench.workload
    Round.new(small: small, large: large,
              per_unit: (large.seconds - small.seconds) / (work.work(counts.large) - work.work(counts.small)))
  end

  # Measures every subject of one benchmark: first the counts of each, then
  # rounds rounds that run every subject still passing in turn. Returns,
  # per implementation name, its last state (Counts while it passes) and
  # the rounds it passed.
  def measure(subjects, rounds:, min_seconds:)
    states = subjects.to_h do |subject|
      warn "#{subject.bench.name} #{subject.impl.name}: counts"
      [subject.impl.name, counts(subject, min_seconds: min_seconds)]
    end
    passed = subjects.to_h { |subject| [subject.impl.name, []] }
    (1..rounds).each do |index|
      warn "#{subjects.first.bench.name}: round #{index}"
      subjects.each do |subject|
        name = subject.impl.name
        next unless states[name].is_a?(Counts)

        result = round(subject, states[name], "round-#{index}")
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
      { per_unit: r.per_unit, small_seconds: r.small.seconds, large_seconds: r.large.seconds,
        small_fuel: r.small.fuel, large_fuel: r.large.fuel }
    end
    fuels = %i[small_fuel large_fuel].map { |key| raw.map { |r| r[key] }.uniq }
    state = Failed.new("fuel differs between rounds: #{fuels.map { |f| f.join('/') }.join(', ')}") if
      state.is_a?(Counts) && fuels.any? { |f| f.size > 1 }
    case state
    in Counts(small:, large:)
      times = rounds.map(&:per_unit)
      small_fuel, large_fuel = fuels.map(&:first)
      { status: 'ok', small: small, large: large, median: median(times), min: times.min, max: times.max,
        spread: times.min.positive? ? times.max / times.min : nil,
        fuel_per_unit: small_fuel && (large_fuel - small_fuel).fdiv(workload.work(large) - workload.work(small)),
        rounds: raw }
    in Failed(reason:) then { status: 'failed', reason: reason, rounds: raw }
    in TimedOut(seconds:) then { status: 'timed out', reason: "after #{seconds.round}s", rounds: raw }
    in Unsupported(reason:) then { status: 'unsupported', reason: reason }
    end
  end

  # A time per unit in microseconds, to four significant digits.
  def micros(seconds) = format('%.4g', seconds * 1e6)

  def cell(summary, &value) = summary[:status] == 'ok' ? value.(summary) : summary[:status]

  # SMLMicro's best median over the strategies (the plain runners), divided
  # by a baseline's.
  def ratio(cells, baseline)
    best = best_smlmicro(cells)
    base = cells[baseline]
    best && base&.dig(:status) == 'ok' ? format('%.2f', best[:median] / base[:median]) : 'n/a'
  end

  def best_smlmicro(cells)
    STRATEGIES.filter_map { |s| cells["smlmicro-#{s}"] }.select { |c| c[:status] == 'ok' }.min_by { |c| c[:median] }
  end

  # Each probe's median over its plain runner's.
  def probe_ratios(cells)
    STRATEGIES.to_h do |s|
      plain, probe = cells["smlmicro-#{s}"], cells["smlmicro-#{s}-probe"]
      ok = [plain, probe].all? { |c| c&.dig(:status) == 'ok' }
      [s, ok ? probe[:median] / plain[:median] : nil]
    end
  end

  def table(results, impls)
    names = impls.map(&:name)
    per_bench = ->(&row) { results.map { |r| [r[:name], *row.(r)] } }
    tables = [
      ['Time per unit (us, median over rounds)',
       markdown(['benchmark', 'unit', *names],
                per_bench.() { |r| [r[:unit], *names.map { |n| cell(r[:cells][n]) { |c| micros(c[:median]) } }] })],
      ['Spread (largest round over smallest)',
       markdown(['benchmark', *names],
                per_bench.() { |r| names.map { |n| cell(r[:cells][n]) { |c| c[:spread] ? format('%.3f', c[:spread]) : 'n/a' } } })],
      ['Counts (small / large)',
       markdown(['benchmark', *names],
                per_bench.() { |r| names.map { |n| cell(r[:cells][n]) { |c| "#{c[:small]} / #{c[:large]}" } } })],
      ['SMLMicro fuel per unit',
       markdown(['benchmark', *STRATEGIES.map { |s| "smlmicro-#{s}" }],
                per_bench.() { |r| STRATEGIES.map { |s| fuel_cell(r[:cells]["smlmicro-#{s}"]) } })],
      ['Best SMLMicro strategy over each baseline',
       markdown(%w[benchmark best c-native wasm3 iwasm-fast iwasm-classic wamr-aot],
                per_bench.() do |r|
                  [best_smlmicro(r[:cells])&.dig(:impl) || 'n/a',
                   *%w[c-native wasm3 iwasm-fast iwasm-classic wamr-aot].map { |b| ratio(r[:cells], b) }]
                end)]
    ]
    if impls.any?(&:probe_of)
      tables << ['Layout probe: probe build over plain build, and the noise floor (largest distance from 1)',
                 markdown(['benchmark', *STRATEGIES, 'noise floor'],
                          per_bench.() do |r|
                            ratios = probe_ratios(r[:cells])
                            known = ratios.values.compact
                            [*ratios.values.map { |v| v ? format('%.3f', v) : 'n/a' },
                             known.empty? ? 'n/a' : format('%.1f%%', known.map { |v| (v - 1).abs }.max * 100)]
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

  # Each tool's path and SHA-256, or "not found".
  def tool_digests(tools)
    tools.except(:wasi_sysroot).transform_values do |path|
      path ? { path: path, sha256: Digest::SHA256.file(path).hexdigest } : 'not found'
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
    opts = { rounds: 5, min_seconds: 1.0, timeout: 600, only: PROGRAMS.map(&:name),
             impls: IMPLS.reject(&:probe_of).map(&:name), wasm_ld: 'wasm-ld', wasm3: 'wasm3',
             lua: 'lua5.4', lua55: 'lua5.5', luajit: 'luajit', qjs: 'qjs', qjs_ng: 'qjs-ng' }
    parser = OptionParser.new do |o|
      o.banner = 'Usage: ruby bench/run.rb --build DIR --out DIR --clang PATH --wasi-sysroot DIR ' \
                 '--wamr-bin DIR [options]'
      %i[build out clang wasi_sysroot wamr_bin awfy probe_build wasm_ld wasm3 lua lua55 luajit qjs qjs_ng].each do |key|
        o.on("--#{key.to_s.tr('_', '-')} PATH", String) { |v| opts[key] = v }
      end
      o.on('--rounds N', Integer, 'rounds over every implementation (default 5)') { |v| opts[:rounds] = v }
      o.on('--min-seconds S', Float, 'shortest large-count run of an iteration benchmark (default 1)') do |v|
        opts[:min_seconds] = v
      end
      o.on('--timeout SECS', Integer, 'deadline of each run (default 600)') { |v| opts[:timeout] = v }
      o.on('--only NAMES', Array, 'benchmarks to run (default all)') { |v| opts[:only] = v }
      o.on('--impls NAMES', Array, 'implementations to run (default all)') { |v| opts[:impls] = v }
    end
    parser.parse!(argv)
    missing = %i[build out clang wasi_sysroot wamr_bin].reject { |key| opts[key] }
    raise Error, "#{parser.banner}\nmissing: #{missing.join(', ')}" unless missing.empty? && argv.empty?
    raise Error, '--rounds must be at least 1' unless opts[:rounds] >= 1
    raise Error, '--min-seconds must be positive' unless opts[:min_seconds].positive?
    raise Error, '--timeout must be at least 1' unless opts[:timeout] >= 1

    opts
  end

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
      qjs: program(opts[:qjs]), qjs_ng: program(opts[:qjs_ng]), smlmc: executable(File.join(build, 'bin', 'smlmc')),
      **runners.(build, 'runner'),
      **(opts[:probe_build] ? runners.(File.expand_path(opts[:probe_build]), 'probe') : {}) }.freeze
  end

  def main(argv)
    opts = options(argv)
    benches = opts[:only].map do |name|
      PROGRAMS.find { |p| p.name == name } or raise Error, "no benchmark #{name}"
    end.map { |program| benchmark(program) }
    impls = selected_impls(opts)
    runs = File.join(File.expand_path(opts[:build]), 'bench-run')
    out = File.expand_path(opts[:out])
    [runs, out].each { |dir| outside_tree!(dir) }
    # One directory per invocation, so two runs on one BUILD do not share
    # artifacts or logs.
    work = Dir.mktmpdir('run-', runs)
    measured = commit
    tools = tools(opts)
    awfy_dir = opts[:awfy] && unpack_awfy(File.expand_path(opts[:awfy]), File.join(work, 'awfy'),
                                          timeout: opts[:timeout])
    results = benches.map do |bench|
      dir = File.join(work, bench.name)
      lookup = artifacts(bench, tools, dir, awfy_dir: awfy_dir, timeout: opts[:timeout])
      subjects = impls.map do |impl|
        Subject.new(impl: impl, bench: bench, tools: tools, artifacts: lookup, timeout: opts[:timeout], log_dir: dir)
      end
      cells = measure(subjects, rounds: opts[:rounds], min_seconds: opts[:min_seconds])
              .to_h do |name, (state, rounds)|
                impl = impls.find { |i| i.name == name }
                [name, summary(state, rounds, bench.workload).merge(impl: name, checked_by: CHECKED_BY.fetch(impl.reads))]
              end
      { name: bench.name, unit: bench.workload.unit, cells: cells }
    end
    File.write(File.join(out, 'results.json'),
               JSON.pretty_generate(commit: measured, run_dir: work, rounds: opts[:rounds],
                                    min_seconds: opts[:min_seconds], timeout: opts[:timeout],
                                    awfy_sha256: AWFY_SHA256, tools: tool_digests(tools), benchmarks: results))
    File.write(File.join(out, 'table.md'), table(results, impls))
    puts table(results, impls)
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
