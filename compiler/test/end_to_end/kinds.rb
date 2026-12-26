# frozen_string_literal: true

# kinds.rb SMLMC RUNTIME_BUILD SAMPLES WORK COUNT SEED
#
# The C that smlmc kinds writes, compiled.  The declarations of kinds/ give the
# same bytes twice, with their files in the other order and with one of them
# declared in another order; the C compiles without a warning as a firmware's own
# toolchain would compile it, as C99 and C11 with clang and with the gcc that the
# runtime's build found, and as the runtime's C23; and kinds/firmware.c, linked
# with the runtime and the fake, runs.  kinds/radio.c reads the table of a kind
# with strings of bytes and of one that may be a setting; no engine is made of
# that table.  Then COUNT random declarations, which
# SAMPLES writes from SEED, are each written and compiled with clang as C99.
#
# A declaration that is refused, and one that a file to write would replace,
# leave the directory as it was.
#
# Run by `make check-end-to-end`, and by `make soak` over more declarations.
# Prints a line for each failure and exits 1 if there was any.

require "etc"
require "fileutils"
require "open3"

class KindsCheck
  ROOT = File.expand_path("../../..", __dir__)
  FIXTURES = File.join(__dir__, "kinds")
  INCLUDES = %w[runtime/include runtime/fake].map { |path| "-I#{File.join(ROOT, path)}" }
  WORKERS = [Etc.nprocessors / 2, 1].max
  WARNINGS = %w[-Wall -Wextra -Wpedantic -Wconversion -Wmissing-prototypes -Wundef -Werror].freeze
  FAKE = File.join(ROOT, "runtime/fake/smlm_fake.c")

  attr_reader :failures

  def compilers = [@clang, @gcc].compact.map { |path| File.basename(path) }.join(" and ")

  def initialize(smlmc:, runtime:, samples:, work:)
    @smlmc = smlmc
    @runtime = runtime
    @samples = samples
    @work = work
    cache = File.read(File.join(runtime, "CMakeCache.txt"))
    @clang = cache[/^CMAKE_C_COMPILER:\w+=(.+)$/, 1]
    @gcc = cache[/^SMLM_HEADER_GCC:\w+=(.+)$/, 1]
    @gcc = nil if @gcc.nil? || @gcc.end_with?("NOTFOUND") || run(@gcc, "--version").first.include?("clang")
    @failures = 0
  end

  def fixtures
    all = write("all", %w[bus names names_apart])
    same("twice", all, write("twice", %w[bus names names_apart]))
    same("the files in another order", all, write("files", %w[names_apart bus names]))
    same("a declaration in another order", all, write("reversed", %w[bus_reversed names names_apart]))
    compile("the kinds of the fixtures", all)
    program("firmware", all)
    radio = write("radio", %w[radio])
    compile("the kinds of the radio", radio)
    program("radio", radio)
  end

  # What is refused writes nothing, and replaces nothing: neither an input, the
  # link that names one included, nor a file of an earlier run.
  def refusals
    into = directory("refused")
    bad = File.join(@work, "refused.toml")
    File.write(bad, <<~TOML)
      structure = "X"
      [kind.a]
      ends = ["low", "low; int"]
      default_end = "low"
      operations = { set = { form = "call", price = 0 } }
    TOML
    refused("a refused declaration", into, bad, /\Asmlmc kinds: .*refused\.toml:3:1: \[kind\.a\] ends: /)
    inside = File.join(into, "smlm_kinds.h")
    FileUtils.cp(File.join(FIXTURES, "bus.toml"), inside)
    refused("a declaration that a file would replace", into, inside, /is one of KINDS/)
    FileUtils.mv(inside, "#{inside}.partial")
    refused("one that a partial file would replace", into, "#{inside}.partial", /is one of KINDS/)
    FileUtils.rm("#{inside}.partial")
    File.symlink(File.join(FIXTURES, "bus.toml"), inside)
    refused("one that a link names", into, inside, /is one of KINDS/)
    earlier = write("earlier", %w[bus])
    FileUtils.rm(File.join(earlier, "smlm_kinds_fake.c"))
    FileUtils.mkdir(File.join(earlier, "smlm_kinds_fake.c"))
    refused("a directory in a file's place", earlier, File.join(FIXTURES, "bus_reversed.toml"), /cannot write/)
  end

  def random(count, seed)
    from = directory("samples")
    message, ok = run(@samples, from, count.to_s, seed.to_s)
    return fail_with("the samples of seed #{seed}", message) unless ok

    # Each worker takes every WORKERS-th sample, in a directory of its own.
    refusals = Array.new(WORKERS) do |worker|
      Thread.new do
        worker.step(count - 1, WORKERS).filter_map do |number|
          message = sample_refused(directory("sample-#{worker}"), File.join(from, "#{number}.toml"))
          [number, message] if message
        end
      end
    end.flat_map(&:value)
    refusals.sort.each { |number, message| fail_with("sample #{number} of seed #{seed}", message) }
  end

  private

  def run(*command) = Open3.capture2e(*command, stdin_data: "").then { |text, status| [text, status.success?] }

  def fail_with(what, message)
    @failures += 1
    puts "#{what}: #{message.lines.first(12).join}"
  end

  def directory(name)
    path = File.join(@work, name)
    FileUtils.rm_rf(path)
    FileUtils.mkdir_p(path)
    path
  end

  def kinds(into, declarations)
    run(@smlmc, "kinds", *declarations.flat_map { |path| ["--kinds", path] }, into)
  end

  def write(name, declarations)
    into = directory(name)
    message, ok = kinds(into, declarations.map { |file| File.join(FIXTURES, "#{file}.toml") })
    fail_with(name, message) unless ok && message.empty?
    into
  end

  def contents(from)
    Dir.children(from).sort.to_h do |file|
      path = File.join(from, file)
      [file, File.file?(path) ? [File.lstat(path).ftype, File.binread(path)] : :no_file]
    end
  end

  def same(what, first, second)
    return if contents(first) == contents(second)

    fail_with(what, "other files")
  end

  def refused(what, into, declaration, expected)
    before = contents(into)
    message, ok = kinds(into, [declaration])
    fail_with(what, "not refused: #{message}") if ok || !message.match?(expected)
    fail_with(what, "the directory changed") unless contents(into) == before
  end

  # Each source, and each header by itself, with every compiler and standard.
  def compile(what, from)
    sources = Dir.glob(File.join(from, "*.{c,h}")) + [FAKE]
    [[@clang, "c99"], [@clang, "c11"], [@clang, "c23"], [@gcc, "c99"], [@gcc, "c11"]].each do |compiler, standard|
      next if compiler.nil?

      syntax("#{what}, #{File.basename(compiler)} #{standard}", compiler, standard, from, sources)
    end
  end

  # What smlmc kinds or clang says against DECLARATION, or nil.  Both sources,
  # which include every header, are compiled as one: a start of the compiler for
  # each declaration, and no name of one file met by another's.
  def sample_refused(into, declaration)
    message, ok = kinds(into, [declaration])
    return message unless ok

    one = File.join(into, "one.c")
    File.write(one, "#include \"smlm_kinds.c\"\n#include \"smlm_kinds_fake.c\"\n")
    message, ok = parse(@clang, "c99", into, [one])
    message unless ok
  end

  def syntax(what, compiler, standard, from, sources)
    message, ok = parse(compiler, standard, from, sources)
    fail_with(what, message) unless ok
  end

  def parse(compiler, standard, from, sources)
    run(compiler, "-std=#{standard}", *WARNINGS, "-fsyntax-only", *INCLUDES, "-I#{from}", "-x", "c", *sources)
  end

  # kinds/NAME.c with the C of its declarations, which answers 0.
  def program(name, from)
    program = File.join(@work, "#{name}.program")
    message, ok = run(@clang, "-std=c23", *WARNINGS, *INCLUDES, "-I#{from}",
                      File.join(FIXTURES, "#{name}.c"), FAKE,
                      *%w[smlm_kinds.c smlm_kinds_fake.c].map { |file| File.join(from, file) },
                      File.join(@runtime, "libsmlmicro.a"), "-o", program)
    message, ok = run(program) if ok
    fail_with("#{name}.c", message) unless ok
  end
end

abort "usage: kinds.rb SMLMC RUNTIME_BUILD SAMPLES WORK COUNT SEED" unless ARGV.size == 6
smlmc, runtime, samples, work, count, seed = ARGV
check = KindsCheck.new(smlmc:, runtime:, samples:, work:)
check.fixtures
check.refusals
check.random(Integer(count), Integer(seed))
exit 1 if check.failures.positive?
puts "kinds: the C of the fixtures compiles with #{check.compilers}, and that of #{count} random declarations with clang"
