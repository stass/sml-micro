#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# How often each instruction of a tuning program starts:
#   ruby bench/starts.rb BUILD OUT [NAME...]
# Each program named, or every tuning program, is built at the smallest
# count its harness line allows and run by the bench counter, whose result
# must be the program's check value. OUT/NAME.starts then holds the counter's
# listing, one line for each instruction of the image in the order of the PC:
#   PC MNEMONIC A B IMM FIELD STARTS
# BUILD is make's build directory, holding what make image-tools builds.
# A held-out program is refused, since its instructions are never counted.

require_relative 'images'

module BenchStarts
  # One line of the listing; an operand the opcode does not have is 0.
  Instruction = Data.define(:pc, :mnemonic, :a, :b, :imm, :field, :starts) do
    def to_s = "#{to_h.values.join(' ')}\n"
  end

  LINE = /\A(\d+) ([A-Z][A-Z0-9]*) (\d+) (\d+) (-?\d+) (\d+) (\d+)\n\z/

  module_function

  # The programs named, or every tuning program when none is, where group_of
  # gives each program's group. A held-out name is refused here, since the
  # selection would advise to run its whole group.
  def programs(names, group_of)
    refused = names.select { |name| group_of[name] == 'held-out' }
    raise BenchRun::Error, "held out, so never counted: #{refused.join(', ')}" unless refused.empty?

    BenchRun.selected_programs({ group: ['tuning'], only: names.empty? ? nil : names }, group_of)
  end

  # The instructions of the listing of the program name, whose starts must
  # add up to steps.
  def read(name, listing, steps)
    instructions = listing.lines.map do |line|
      fields = LINE.match(line)&.captures or raise BenchRun::Error, "#{name}: a malformed line: #{line.inspect}"
      pc, mnemonic, *rest = fields
      Instruction.new(Integer(pc, 10), mnemonic, *rest.map { Integer(_1, 10) })
    end
    listed = instructions.sum(&:starts)
    raise BenchRun::Error, "#{name}: #{listed} starts listed, not the #{steps} steps of the run" unless listed == steps

    instructions
  end

  # What count runs, in make's build directory.
  def tools(build)
    { smlmc: File.join(build, 'bin', 'smlmc'), counter: File.join(build, 'runtime', 'plain', 'test', 'bench_counter') }
  end

  # The instructions of bench's image with their starts, from a run of it
  # built into dir.
  def count(bench, tools, dir)
    run = BenchImages.counted(bench, bench.workload.smallest, tools, dir, '--starts')
    read(bench.name, run.listing, run.steps)
  end

  def main(argv)
    build, out, *names = argv
    raise BenchRun::Error, 'usage: ruby bench/starts.rb BUILD OUT [NAME...]' unless out

    benches = programs(names, BenchRun.groups(File.read(BenchRun::LIST))).map { BenchRun.benchmark(_1) }
    build, out = [build, out].map { File.expand_path(_1) }
    BenchRun.outside_tree!(out)
    tools = tools(build)
    files = benches.to_h { |bench| [bench, File.join(out, "#{bench.name}.starts")] }
    FileUtils.rm_f(files.values)
    files.each do |bench, file|
      instructions = count(bench, tools, out)
      File.write(file, instructions.join)
      puts "#{bench.name}: #{instructions.size} instructions, #{instructions.sum(&:starts)} starts"
    end
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    BenchStarts.main(ARGV)
  rescue BenchRun::Error => e
    warn "bench/starts.rb: #{e.message}"
    exit 2
  end
end
