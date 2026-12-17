# frozen_string_literal: true

# The end-to-end test of smlmc build: each program of this directory built
# twice, by smlmc staged beside smlm-verify as a release lays them out
# (design 21), into two output directories.  Each build must exit 0 with
# nothing on either stream, which it does only when smlm-verify admitted
# the two sections it wrote; and the two builds of a program must write
# the same bytes (design 8, determinism).
#
#   ruby run.rb SMLMC PROGRAM_DIR OUTPUT_DIR
#
# Run by `make check-end-to-end`, which stages the tools.  Prints one line
# per failure and exits 1 if there was any.

require "fileutils"
require "open3"

module EndToEnd
  Build = Data.define(:program, :functions, :code, :status, :stdout, :stderr) do
    def clean? = status.success? && stdout.empty? && stderr.empty?

    def bytes = [File.binread(functions), File.binread(code)]
  end

  module_function

  def build(smlmc:, program:, into:)
    FileUtils.mkdir_p(into)
    base = File.join(into, File.basename(program, ".sml"))
    functions = "#{base}.functions"
    code = "#{base}.code"
    FileUtils.rm_f([functions, code])
    stdout, stderr, status =
      Open3.capture3(smlmc, "build", program, functions, code, stdin_data: "")
    Build.new(program:, functions:, code:, status:, stdout:, stderr:)
  end

  def failures(first, second)
    return ["#{first.program}: #{first.stderr.inspect} (#{first.status})"] unless first.clean?
    return ["#{second.program}: #{second.stderr.inspect} (#{second.status})"] unless second.clean?
    return ["#{first.program}: the two builds differ"] unless first.bytes == second.bytes

    []
  end

  def run(smlmc:, programs:, output:)
    sources = Dir.glob(File.join(programs, "*.sml")).sort
    abort("end-to-end: no programs in #{programs}") if sources.empty?
    sources.flat_map do |program|
      builds = %w[first second].map { |round| build(smlmc:, program:, into: File.join(output, round)) }
      failures(*builds)
    end
  end
end

smlmc, programs, output = ARGV
abort("usage: ruby run.rb SMLMC PROGRAM_DIR OUTPUT_DIR") unless output && ARGV.size == 3
failures = EndToEnd.run(smlmc:, programs:, output:)
failures.each { |failure| warn("end-to-end: #{failure}") }
puts("end-to-end: #{Dir.glob(File.join(programs, '*.sml')).size} programs built twice, admitted, identical") if failures.empty?
exit(failures.empty? ? 0 : 1)
