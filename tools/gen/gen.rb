#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The table generator: renders the tables of spec/isa, spec/image,
# spec/trace, spec/codec, spec/budget, spec/bluetooth, spec/sched, spec/run
# and spec/slot (SOURCES in tables.rb) for one language into a directory it
# owns; spec/sched, spec/run and spec/slot only in C.
#
#   ruby tools/gen/gen.rb c DIR       smlm_isa.h, smlm_image.h, smlm_trace.h,
#                                     smlm_codec.h, smlm_sched.h, smlm_run.h,
#                                     smlm_slot.h, smlm_budget.h,
#                                     smlm_bluetooth.h,
#                                     smlm_ops.h, with which a test writes a
#                                     program by hand, and smlm_loop.h, the
#                                     loop that the Arm ports time
#   ruby tools/gen/gen.rb ocaml DIR   isa_types.mli, isa.mli, isa.ml and
#                                     image_types.mli, image.mli, image.ml and
#                                     trace_types.mli, trace.mli, trace.ml and
#                                     codec_types.mli, codec.mli, codec.ml and
#                                     budget_types.mli, budget.mli, budget.ml and
#                                     bluetooth_types.mli, bluetooth.mli,
#                                     bluetooth.ml
#
# Afterwards DIR holds exactly those files and a .gitignore (`*`, after a
# line naming this generator, which marks DIR as its own): a file whose
# text is unchanged is left alone, any other file is deleted. A DIR that
# exists, is not empty and lacks that .gitignore, or holds a directory, is
# refused. A specification with findings prints them and exits 1, and DIR
# is left as it was.

$LOAD_PATH.unshift(File.expand_path("../strata/lib", __dir__))
require "fileutils"
require_relative "c"
require_relative "c_loop"
require_relative "c_ops"
require_relative "ocaml"

module Gen
  RENDERERS = { "c" => [C, COps, CLoop], "ocaml" => [OCaml] }.freeze
  OWNED = "# Owned by tools/gen/gen.rb, which deletes any other file here.\n*\n"

  # Every file of language, by name, rendered from the specifications
  # under root.
  def self.files(language, root:)
    SOURCES.select { _1.languages.include?(language) }.flat_map do |source|
      tables = Reader.read(source, source.program(root))
      RENDERERS.fetch(language).map { _1.render(tables) }
    end.reduce({}, :merge)
  end

  # The marker goes first, so an interrupted run leaves a directory the
  # next run still recognizes as its own.
  def self.write(dir, files)
    ignore = File.join(dir, ".gitignore")
    owned = File.file?(ignore) && File.binread(ignore) == OWNED
    if Dir.exist?(dir) && !Dir.empty?(dir) && !owned
      raise Error, "#{dir} is not empty and is not owned by gen.rb; " \
                   "refusing to replace its contents"
    end

    FileUtils.mkdir_p(dir)
    stale = Dir.children(dir).map { File.join(dir, _1) }
    stale.select { File.directory?(_1) }.each do |path|
      raise Error, "#{path} is a directory; gen.rb writes none"
    end

    files = { ".gitignore" => OWNED }.merge(files)
    files.each { |name, text| replace(File.join(dir, name), text) }
    (stale - files.keys.map { File.join(dir, _1) }).each { File.delete(_1) }
  end

  # The setup and the steps, a line each, of the scenario that
  # spec/tla/run.sh exported to dir under the name of its row.
  def self.scenario(dir, row)
    text = File.binread(File.join(dir, "#{row}.trace"))
    raise Error, "#{row}: not ASCII" unless text.ascii_only?

    kind, *lines, last = text.lines(chomp: true)
    raise Error, "#{row}: not a whole scenario" unless kind == "kind scenario" && last == "end" && lines.size > 1

    lines
  end

  def self.replace(path, text)
    return if File.file?(path) && File.binread(path) == text

    File.binwrite("#{path}.tmp", text)
    File.rename("#{path}.tmp", path)
  end

  def self.main(argv, root:, err:)
    language, dir = argv
    unless argv.size == 2 && RENDERERS.key?(language)
      err.puts "usage: gen.rb {#{RENDERERS.keys.join('|')}} DIR"
      return 2
    end

    write(dir, files(language, root:))
    0
  rescue Strata::Rejected => e
    e.findings.each { err.puts(_1) }
    1
  rescue Error, Strata::Error, SystemCallError => e
    err.puts "gen.rb: #{e.message}"
    1
  end
end

if $PROGRAM_NAME == __FILE__
  exit Gen.main(ARGV, root: File.expand_path("../..", __dir__), err: $stderr)
end
