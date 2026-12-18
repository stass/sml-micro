# frozen_string_literal: true

# The admission test of the shape section: shape_image.exe writes the
# image of each program of this directory, its shapes as the compiler
# writes them, twice, into two output directories; the two runs must
# write the same files with the same bytes (design 8, determinism); the
# runtime's admission, through smlm-verify, must admit each image
# (design 10: the container reader, then the shape rules and the code)
# and refuse each faulted image, whose vectors name themselves in place
# of their arrays, with vector_names_no_array at the least vector's
# shape ID, the line NAME.faulted.expected states.  At least one program
# must have a faulted image, so the seeded fault is tried.
#
#   ruby admitted.rb SHAPE_IMAGE SMLM_VERIFY PROGRAM_DIR OUTPUT_DIR
#
# Run by `make check-end-to-end`, which builds the tools.  Prints one line
# per failure and exits 1 if there was any.

require "fileutils"
require "open3"

module Admitted
  module_function

  def written(tool, programs, output)
    FileUtils.rm_rf(output)
    FileUtils.mkdir_p(output)
    _out, err, status = Open3.capture3(tool, output, programs, stdin_data: "")
    return "#{tool}: #{err.strip}" unless status.success?

    nil
  end

  def images(directory) = Dir.children(directory).select { |name| name.end_with?(".img") }.sort

  def verdict(verifier, image)
    out, _err, status = Open3.capture3(verifier, "app", image, stdin_data: "")
    [status.exitstatus, out.strip]
  end

  def failures(tool, verifier, programs, output)
    first = File.join(output, "first")
    second = File.join(output, "second")
    errors = [written(tool, programs, first), written(tool, programs, second)].compact
    return errors unless errors.empty?

    names = images(first)
    return ["#{first}: no image written"] if names.empty?
    return ["the two runs wrote different files"] if Dir.children(first).sort != Dir.children(second).sort

    names.flat_map { |name| judged(verifier, first, second, name) } +
      (names.any? { |name| name.end_with?(".faulted.img") } ? [] : ["no faulted image written"])
  end

  def judged(verifier, first, second, name)
    path = File.join(first, name)
    return ["#{name}: the two runs wrote different bytes"] if File.binread(path) != File.binread(File.join(second, name))

    status, out = verdict(verifier, path)
    if name.end_with?(".faulted.img")
      fault = File.read(path.sub(/\.img\z/, ".expected")).strip
      status == 1 && out == fault ? [] : ["#{name}: expected #{fault}, got #{status}: #{out}"]
    else
      status.zero? && out == "admitted" ? [] : ["#{name}: expected admitted, got #{status}: #{out}"]
    end
  end
end

if ARGV.length != 4
  warn "usage: ruby admitted.rb SHAPE_IMAGE SMLM_VERIFY PROGRAM_DIR OUTPUT_DIR"
  exit 2
end

tool, verifier, programs, output = ARGV
failures = Admitted.failures(tool, verifier, programs, output)
failures.each { |failure| puts failure }
exit 1 unless failures.empty?

names = Admitted.images(File.join(output, "first"))
faulted = names.count { |name| name.end_with?(".faulted.img") }
puts "shape images: #{names.length - faulted} written twice, identical, admitted; " \
     "#{faulted} faulted refused"
