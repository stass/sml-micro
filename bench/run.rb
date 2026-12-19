#!/usr/bin/env ruby
# frozen_string_literal: true

# Host timing harness for the benchmark set (bench/README.md).
#
# It builds every benchmark as each implementation compared, out of tree
# under BUILD/bench-run: the C version natively with clang -O2 and to
# wasm32-wasip1, run by wasm3 and by WAMR's fast and classic interpreters
# and compiled ahead of time by wamrc; the SMLMicro program as an image run
# by the bench runner of each dispatch strategy; and, as context where Are
# We Fast Yet (AWFY) has a port, AWFY's Lua port under Lua and LuaJIT
# without its JIT and its JavaScript port under QuickJS.
#
# Every implementation does the same work: one count per benchmark, given
# to the C version as its argument, written into a build copy of the
# SMLMicro program in place of its count constant (the tree's source is
# only read), and given to AWFY's harness as its inner iterations.
#
# Each variant runs once to warm up and then --runs times. A run counts
# only when it exits 0 before the deadline and its output carries the
# benchmark's check value; a variant with a failed run is reported as
# failed and gives no time. Wall time covers the whole process, startup
# included. Results go only to OUT: table.md (median seconds, SMLMicro's
# fuel and ratios) and results.json (every run, the tools' SHA-256).
#
# Usage: ruby bench/run.rb --build BUILD --out OUT --clang CLANG
#          --wasi-sysroot DIR --wamr-bin DIR --awfy ARCHIVE [options]
# BUILD is make's build directory: bin/smlmc beside bin/smlm-verify, and
# runtime/plain/test/bench_runner_<strategy> (docs/howto.md).

require 'digest'
require 'English'
require 'fileutils'
require 'json'
require 'optparse'

module BenchRun
  Error = Class.new(StandardError)

  REPO = File.expand_path('..', __dir__)
  STRATEGIES = %w[switch goto tail].freeze

  # The AWFY archive the Lua and JavaScript ports come from, at the
  # revision bench/README.md pins, and the directory it unpacks to.
  AWFY_SHA256 = 'e6f056068458a93338e72cb43ca1d869a8a12e9c6c4432186f1de96a52b8853f'
  AWFY_TOP = 'are-we-fast-yet-8443f811988b9d8774c5c164abb939cf4a8135b6'

  # One benchmark: its directory under bench/, the stem of its .c and .sml
  # files, the SMLMicro constant that holds the count and the count every
  # implementation runs, AWFY's name for it where AWFY has a Lua and a
  # JavaScript port (nil where it has none), the last line the C version
  # prints with the value in its one group, and the check value as a
  # function of the count. Counts give about a second on the bench runner.
  Benchmark = Data.define(:name, :stem, :constant, :count, :awfy,
                          :c_result, :check)

  C_VALUE = /\A(-?\d+)\z/

  # The Benchmarks Game's sum of checks at size n: a stretch tree of depth
  # max + 1, 2^(max - d + 4) trees of each even depth d from 4 to max, and
  # a long-lived tree of depth max, where max is at least 6; a tree of
  # depth d has 2^(d + 1) - 1 nodes, each counted once.
  def self.binary_trees_check(n)
    max = [6, n].max
    nodes = ->(depth) { 2**(depth + 1) - 1 }
    churn = (4..max).step(2).sum { |depth| 2**(max - depth + 4) * nodes.(depth) }
    nodes.(max + 1) + churn + nodes.(max)
  end

  def self.awfy(name, stem, count, value)
    Benchmark.new(name: name, stem: stem, constant: 'innerIterations',
                  count: count, awfy: stem.capitalize, c_result: C_VALUE,
                  check: ->(_count) { value })
  end

  BENCHMARKS = [
    awfy('bounce', 'bounce', 200, 1331),
    awfy('list', 'list', 160, 65),
    awfy('permute', 'permute', 140, 720),
    awfy('queens', 'queens', 250, 20_884),
    awfy('storage', 'storage', 200, 22_420),
    awfy('towers', 'towers', 100, 8191),
    Benchmark.new(name: 'tak', stem: 'tak', constant: 'iterations', count: 1,
                  awfy: nil, c_result: C_VALUE, check: ->(_count) { 22 }),
    Benchmark.new(name: 'binary-trees', stem: 'binary_trees', constant: 'n',
                  count: 14, awfy: nil,
                  c_result: /\Asum of checks: (-?\d+)\z/,
                  check: method(:binary_trees_check))
  ].freeze

  # The programs a run uses; every path absolute.
  Tools = Data.define(:clang, :wasi_sysroot, :wasm_ld, :wasm3, :iwasm_fast,
                      :iwasm_classic, :wamrc, :lua, :luajit, :qjs, :smlmc,
                      :runners)

  # One process to time: its argv (never passed to a shell) and directory.
  Command = Data.define(:argv, :chdir)

  # Why a variant gives no time: it failed (a build or a run did) or it is
  # not run (nothing to run, such as a missing AWFY port).
  Failed = Data.define(:reason)
  NotRun = Data.define(:reason)

  # One implementation: its column in the table, how its output is read
  # (:c, :smlmicro or :awfy), the build artifact it runs and the command
  # of one run from that artifact.
  Impl = Data.define(:name, :reads, :artifact, :command)

  # A C build run with the count as its one argument: directly when engine
  # is nil, else by the Tools engine named (such as :wasm3).
  def self.c_impl(name, artifact, engine: nil)
    Impl.new(name: name, reads: :c, artifact: artifact,
             command: lambda { |tools, path, bench|
               prefix = engine ? [tools.public_send(engine)] : []
               Command.new(argv: [*prefix, path, bench.count.to_s], chdir: File.dirname(path))
             })
  end

  def self.awfy_impl(name, artifact, &program)
    Impl.new(name: name, reads: :awfy, artifact: artifact,
             command: lambda { |tools, dir, bench|
               Command.new(argv: [*program.(tools, dir), bench.awfy, '1',
                                  bench.count.to_s],
                           chdir: dir)
             })
  end

  IMPLS = [
    c_impl('c-native', :native),
    c_impl('wasm3', :wasm, engine: :wasm3),
    c_impl('iwasm-fast', :wasm, engine: :iwasm_fast),
    c_impl('iwasm-classic', :wasm, engine: :iwasm_classic),
    c_impl('wamr-aot', :aot, engine: :iwasm_fast),
    *STRATEGIES.map do |strategy|
      Impl.new(name: "smlmicro-#{strategy}", reads: :smlmicro, artifact: :image,
               command: lambda { |tools, image, _bench|
                 Command.new(argv: [tools.runners.fetch(strategy), image],
                             chdir: File.dirname(image))
               })
    end,
    awfy_impl('lua-5.4', :awfy_lua) { |tools, _dir| [tools.lua, 'harness.lua'] },
    awfy_impl('luajit-joff', :awfy_lua) { |tools, _dir| [tools.luajit, '-joff', 'harness.lua'] },
    awfy_impl('quickjs', :awfy_js) do |tools, dir|
      [tools.qjs, '--std', File.join(dir, '..', 'node_shim.js'), dir]
    end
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

  # The check value and fuel a passing run printed, or a Failed. Only
  # numbers parsed from the output reach a reason; the output itself stays
  # in the run's log.
  def judge(impl, bench, attempt)
    return Failed.new("timed out after #{attempt.seconds.round}s") unless attempt.status
    return Failed.new("exit status #{attempt.status.exitstatus || attempt.status}") unless attempt.status.success?

    return Failed.new("output above #{MAX_OUTPUT} bytes") unless attempt.stdout

    value, fuel = read_result(impl.reads, bench, attempt.stdout)
    want = bench.check.(bench.count)
    return Failed.new('no result line (a fault or halt, or other output)') if value.nil?
    return Failed.new("check value #{value}, expected #{want}") unless value == want

    Pass.new(seconds: attempt.seconds, fuel: fuel)
  end

  # The value (and fuel) in a run's output, nil when the line is missing.
  # SMLMicro's runner prints main's word in hexadecimal, read as a 32-bit
  # two's-complement integer. AWFY's harness prints its runtime line only
  # after verifying the result itself, so that line stands for the check
  # value.
  # Bytes that are not UTF-8 are replaced first, so they fail the match.
  def read_result(reads, bench, stdout)
    lines = stdout.dup.force_encoding(Encoding::UTF_8).scrub('?').lines.map(&:chomp)
    case reads
    in :c
      lines.reverse.find { |line| !line.empty? }&.match(bench.c_result)&.then { |m| [Integer(m[1], 10), nil] }
    in :smlmicro
      m = lines.first&.match(/\Areturned ([0-9a-f]{8}) fuel (\d+) /)
      m && [signed32(Integer(m[1], 16)), Integer(m[2], 10)]
    in :awfy
      prefix = "#{bench.awfy}: iterations=1 runtime: "
      lines.any? { |line| line.start_with?(prefix) } ? [bench.check.(bench.count), nil] : nil
    end
  end

  def signed32(word) = word >= 2**31 ? word - 2**32 : word

  # Runs argv to make output, logging beside it; output's path or a Failed.
  def build_step(argv, output, timeout:)
    result = attempt(Command.new(argv: argv, chdir: File.dirname(output)),
                     log: output, timeout: timeout)
    return output if result.status&.success? && File.file?(output)

    Failed.new("build of #{File.basename(output)} failed (log #{output}.err)")
  end

  # A copy of the SMLMicro program with the benchmark's count in place of
  # the count constant; raises unless that constant is defined exactly once.
  def counted_source(bench)
    source = File.read(File.join(REPO, 'bench', bench.name, "#{bench.stem}.sml"))
    definition = /^val #{bench.constant} = \d+$/
    matches = source.scan(definition).size
    raise Error, "#{bench.name}: #{matches} definitions of #{bench.constant}, expected one" unless matches == 1

    source.sub(definition, "val #{bench.constant} = #{bench.count}")
  end

  # Builds one benchmark's artifacts in dir: a path, a Failed or a NotRun
  # for each artifact an implementation names.
  def build_benchmark(bench, tools, dir, awfy_dir:, timeout:)
    FileUtils.mkdir_p(dir)
    c_source = File.join(REPO, 'bench', bench.name, "#{bench.stem}.c")
    out = ->(suffix) { File.join(dir, "#{bench.stem}#{suffix}") }
    sml = out.('.sml')
    File.write(sml, counted_source(bench))
    wasm = build_step([tools.clang, '--target=wasm32-wasip1', "--sysroot=#{tools.wasi_sysroot}",
                       '-O2', "-fuse-ld=#{tools.wasm_ld}", '-o', out.('.wasm'), c_source],
                      out.('.wasm'), timeout: timeout)
    no_port = NotRun.new('no AWFY port')
    {
      native: build_step([tools.clang, '-O2', '-o', out.('.native'), c_source],
                         out.('.native'), timeout: timeout),
      wasm: wasm,
      aot: wasm.is_a?(String) ? build_step([tools.wamrc, '--size-level=0', '-o', out.('.aot'), wasm],
                                           out.('.aot'), timeout: timeout) : wasm,
      image: build_step([tools.smlmc, 'build', sml, out.('.img')], out.('.img'), timeout: timeout),
      awfy_lua: bench.awfy ? File.join(awfy_dir, 'benchmarks', 'Lua') : no_port,
      awfy_js: bench.awfy ? File.join(awfy_dir, 'benchmarks', 'JavaScript') : no_port
    }
  end

  # Unpacks the AWFY archive into dir after checking its SHA-256, writes
  # the QuickJS shim beside it, and returns the unpacked tree.
  def unpack_awfy(archive, dir, timeout:)
    digest = Digest::SHA256.file(archive).hexdigest
    raise Error, "#{archive}: SHA-256 #{digest}, expected #{AWFY_SHA256}" unless digest == AWFY_SHA256

    FileUtils.rm_rf(dir)
    FileUtils.mkdir_p(dir)
    unpacked = attempt(Command.new(argv: ['tar', '-xzf', archive], chdir: dir),
                       log: File.join(dir, 'tar'), timeout: timeout)
    raise Error, "cannot unpack #{archive} (log #{dir}/tar.err)" unless unpacked.status&.success?

    File.write(File.join(dir, AWFY_TOP, 'benchmarks', 'node_shim.js'), NODE_SHIM)
    File.join(dir, AWFY_TOP)
  end

  # The warm-up run and then runs timed runs, stopping at the first
  # failure: an array of Pass, or a Failed. SMLMicro's fuel is a function
  # of the program alone, so runs that spend different fuel fail.
  def measure(impl, bench, tools, artifact, runs:, timeout:, log_dir:)
    return artifact unless artifact.is_a?(String)

    command = impl.command.(tools, artifact, bench)
    passes = (0..runs).each_with_object([]) do |index, timed|
      run = judge(impl, bench, attempt(command, log: File.join(log_dir, "#{impl.name}-#{index}"),
                                                timeout: timeout))
      return run if run.is_a?(Failed)

      timed << run unless index.zero?
    end
    fuels = passes.map(&:fuel).uniq
    fuels.size == 1 ? passes : Failed.new("fuel differs between runs: #{fuels.join(', ')}")
  end

  def summary(result)
    case result
    in Failed | NotRun
      { status: result.is_a?(Failed) ? 'failed' : 'not run', reason: result.reason }
    in Array
      times = result.map(&:seconds).sort
      middle = times.size / 2
      median = times.size.odd? ? times[middle] : (times[middle - 1] + times[middle]) / 2
      { status: 'ok', min: times.first, median: median, max: times.last,
        fuel: result.first.fuel, seconds: result.map(&:seconds) }
    end
  end

  def cell(summary)
    case summary
    in { status: 'ok', median: } then format('%.3f', median)
    in { status: } then status
    end
  end

  # SMLMicro's best median over the strategies, divided by a baseline's.
  def ratio(cells, baseline)
    best = STRATEGIES.filter_map { |s| cells["smlmicro-#{s}"] }.select { |c| c[:status] == 'ok' }
                     .map { |c| c[:median] }.min
    base = cells[baseline]
    best && base[:status] == 'ok' ? format('%.2f', best / base[:median]) : 'n/a'
  end

  def table(results)
    names = IMPLS.map(&:name)
    rows = results.map { |r| [r[:name], r[:count].to_s, *names.map { |n| cell(r[:cells][n]) }] }
    fuel = results.map { |r| [r[:name], smlmicro_fuel(r[:cells])] }
    ratios = results.map { |r| [r[:name], *%w[wasm3 iwasm-fast c-native].map { |b| ratio(r[:cells], b) }] }
    [markdown(['benchmark', 'count', *names], rows),
     markdown(%w[benchmark smlmicro-fuel], fuel),
     markdown(['benchmark', 'smlmicro/wasm3', 'smlmicro/iwasm-fast', 'smlmicro/c-native'], ratios)]
      .join("\n")
  end

  def markdown(header, rows)
    [header, header.map { '---' }, *rows].map { |row| "| #{row.join(' | ')} |\n" }.join
  end

  # The fuel of the passing SMLMicro strategies; more than one value, which
  # the strategies should never give, shows as all of them.
  def smlmicro_fuel(cells)
    fuels = STRATEGIES.map { |s| cells["smlmicro-#{s}"] }.select { |c| c[:status] == 'ok' }.map { |c| c[:fuel] }
    fuels.empty? ? 'n/a' : fuels.uniq.join(' / ')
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

  def tool_digests(tools)
    executables = tools.to_h.except(:wasi_sysroot, :runners).merge(tools.runners.transform_keys(&:to_sym))
    executables.transform_values do |path|
      raise Error, "#{path} is not an executable file" unless File.file?(path) && File.executable?(path)

      { path: path, sha256: Digest::SHA256.file(path).hexdigest }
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
    opts = { runs: 5, timeout: 600, only: BENCHMARKS.map(&:name), wasm_ld: 'wasm-ld', wasm3: 'wasm3',
             lua: 'lua', luajit: 'luajit', qjs: 'qjs' }
    parser = OptionParser.new do |o|
      o.banner = 'Usage: ruby bench/run.rb --build DIR --out DIR --clang PATH --wasi-sysroot DIR ' \
                 '--wamr-bin DIR --awfy ARCHIVE [options]'
      %i[build out clang wasi_sysroot wamr_bin awfy wasm_ld wasm3 lua luajit qjs].each do |key|
        o.on("--#{key.to_s.tr('_', '-')} PATH", String) { |v| opts[key] = v }
      end
      o.on('--runs N', Integer, 'timed runs after the warm-up (default 5)') { |v| opts[:runs] = v }
      o.on('--timeout SECS', Integer, 'deadline of each run (default 600)') { |v| opts[:timeout] = v }
      o.on('--only NAMES', Array, 'benchmarks to run (default all)') { |v| opts[:only] = v }
    end
    parser.parse!(argv)
    missing = %i[build out clang wasi_sysroot wamr_bin awfy].reject { |key| opts[key] }
    raise Error, "#{parser.banner}\nmissing: #{missing.join(', ')}" unless missing.empty? && argv.empty?
    raise Error, '--runs must be at least 1' unless opts[:runs] >= 1
    raise Error, '--timeout must be at least 1' unless opts[:timeout] >= 1

    opts
  end

  def program(name)
    return File.expand_path(name) if name.include?('/')

    found = ENV.fetch('PATH', '').split(':').map { |d| File.join(d, name) }
               .find { |path| File.file?(path) && File.executable?(path) }
    found or raise Error, "#{name} not found on PATH"
  end

  def tools(opts)
    build = File.expand_path(opts[:build])
    wamr = File.expand_path(opts[:wamr_bin])
    Tools.new(clang: program(opts[:clang]), wasi_sysroot: File.expand_path(opts[:wasi_sysroot]),
              wasm_ld: program(opts[:wasm_ld]), wasm3: program(opts[:wasm3]),
              iwasm_fast: File.join(wamr, 'iwasm-fast'), iwasm_classic: File.join(wamr, 'iwasm-classic'),
              wamrc: File.join(wamr, 'wamrc'), lua: program(opts[:lua]), luajit: program(opts[:luajit]),
              qjs: program(opts[:qjs]), smlmc: File.join(build, 'bin', 'smlmc'),
              runners: STRATEGIES.to_h { |s| [s, File.join(build, 'runtime', 'plain', 'test', "bench_runner_#{s}")] })
  end

  def main(argv)
    opts = options(argv)
    benches = opts[:only].map { |n| BENCHMARKS.find { |b| b.name == n } or raise Error, "no benchmark #{n}" }
    work = File.join(File.expand_path(opts[:build]), 'bench-run')
    out = File.expand_path(opts[:out])
    [work, out].each { |dir| outside_tree!(dir) }
    measured = commit
    tools = tools(opts)
    digests = tool_digests(tools)
    awfy_dir = unpack_awfy(File.expand_path(opts[:awfy]), File.join(work, 'awfy'), timeout: opts[:timeout])
    results = benches.map do |bench|
      dir = File.join(work, bench.name)
      artifacts = build_benchmark(bench, tools, dir, awfy_dir: awfy_dir, timeout: opts[:timeout])
      cells = IMPLS.to_h do |impl|
        warn "#{bench.name} #{impl.name}"
        cell = summary(measure(impl, bench, tools, artifacts.fetch(impl.artifact),
                               runs: opts[:runs], timeout: opts[:timeout], log_dir: dir))
        [impl.name, cell.merge(checked_by: CHECKED_BY.fetch(impl.reads))]
      end
      { name: bench.name, count: bench.count, check: bench.check.(bench.count), cells: cells }
    end
    File.write(File.join(out, 'results.json'),
               JSON.pretty_generate(commit: measured, runs: opts[:runs], timeout: opts[:timeout],
                                    awfy_sha256: AWFY_SHA256, tools: digests, benchmarks: results))
    File.write(File.join(out, 'table.md'), table(results))
    puts table(results)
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
