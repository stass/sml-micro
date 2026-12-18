# frozen_string_literal: true

# The end-to-end test of smlmc build: each program of this directory built
# twice, by smlmc staged beside smlm-verify as a release lays them out
# (design 21), into two output directories, each with its listing
# (design 17, "Build output").  Each build must exit 0 with nothing on
# either stream, which it does only when smlm-verify admitted the image it
# wrote: the runtime's container reader accepted it and gave the code and
# the function table that admission then admitted (design 10); and the two
# builds of a program must write the same bytes, image and listing alike
# (design 8, determinism).
#
# Each program of refused/ is built once and must be refused: exit 1,
# nothing on stdout, no image or listing written, and on stderr the text its first
# line names, `(* refused: TEXT *)`.  Every build runs under DEADLINE
# seconds and is killed past it, so a build that does not end (an
# evaluation that escapes its step bound) fails the test instead of
# hanging it.
#
#   ruby run.rb SMLMC PROGRAM_DIR OUTPUT_DIR
#
# Run by `make check-end-to-end`, which stages the tools.  Prints one line
# per failure and exits 1 if there was any.

require "fileutils"

module EndToEnd
  # Far above the few seconds the slowest refusal takes (the step bound
  # met by a loop), far below a hang.
  DEADLINE = 60

  Build = Data.define(:program, :image, :listing, :status, :stdout, :stderr) do
    def finished? = !status.nil?

    def clean? = finished? && status.success? && stdout.empty? && stderr.empty?

    def bytes = [File.binread(image), File.binread(listing)]

    def wrote? = [image, listing].any? { |path| File.exist?(path) }
  end

  module_function

  # [status] is nil when the build did not end by the deadline.
  def build(smlmc:, program:, into:)
    FileUtils.mkdir_p(into)
    base = File.join(into, File.basename(program, ".sml"))
    image = "#{base}.smlb"
    listing = "#{base}.listing"
    out = "#{base}.stdout"
    err = "#{base}.stderr"
    FileUtils.rm_f([image, listing])
    pid = Process.spawn(smlmc, "build", "--listing", listing, program, image,
                        in: File::NULL, out:, err:, pgroup: true)
    status = wait(pid)
    Build.new(program:, image:, listing:, status:, stdout: File.read(out), stderr: File.read(err))
  end

  def wait(pid)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + DEADLINE
    loop do
      _, status = Process.wait2(pid, Process::WNOHANG)
      return status if status
      break if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep(0.05)
    end
    Process.kill(:KILL, -pid)
    Process.wait(pid)
    nil
  end

  def describe(build)
    return "#{build.program}: did not end within #{DEADLINE} s" unless build.finished?

    "#{build.program}: #{build.stderr.inspect} (#{build.status})"
  end

  def failures(first, second)
    return [describe(first)] unless first.clean?
    return [describe(second)] unless second.clean?
    return ["#{first.program}: the two builds differ"] unless first.bytes == second.bytes

    []
  end

  def expected_refusal(program)
    File.open(program, &:gets).to_s[/\A\(\* refused: (.*) \*\)$/, 1] or
      abort("end-to-end: #{program} does not begin with (* refused: TEXT *)")
  end

  def refusal_failures(smlmc:, program:, output:)
    expected = expected_refusal(program)
    build = build(smlmc:, program:, into: output)
    refused = build.finished? && build.status.exitstatus == 1 && build.stdout.empty? &&
              build.stderr.include?(expected) && !build.wrote?
    refused ? [] : ["#{describe(build)}, expected a refusal naming #{expected.inspect}"]
  end

  def run(smlmc:, programs:, output:)
    sources = Dir.glob(File.join(programs, "*.sml")).sort
    abort("end-to-end: no programs in #{programs}") if sources.empty?
    built = sources.flat_map do |program|
      builds = %w[first second].map { |round| build(smlmc:, program:, into: File.join(output, round)) }
      failures(*builds)
    end
    refused = Dir.glob(File.join(programs, "refused", "*.sml")).sort.flat_map do |program|
      refusal_failures(smlmc:, program:, output: File.join(output, "refused"))
    end
    built + refused
  end
end

smlmc, programs, output = ARGV
abort("usage: ruby run.rb SMLMC PROGRAM_DIR OUTPUT_DIR") unless output && ARGV.size == 3
failures = EndToEnd.run(smlmc:, programs:, output:)
failures.each { |failure| warn("end-to-end: #{failure}") }
if failures.empty?
  puts("end-to-end: #{Dir.glob(File.join(programs, '*.sml')).size} programs built twice, admitted, identical; " \
       "#{Dir.glob(File.join(programs, 'refused', '*.sml')).size} refused")
end
exit(failures.empty? ? 0 : 1)
