# frozen_string_literal: true

# SPDX-License-Identifier: BSD-2-Clause
#
# The code of a firmware that no engine and no interrupt reaches, and the
# constants that no other code reads: what runs only at the start, once an image,
# to check and load it, or between two runs of the engine.  A port that copies its
# code to RAM leaves these in flash.  Nothing declares them: they are what is left
# when everything is taken away that the functions named as running and every
# handler but the reset's can reach in the stack bound's graph (stack_bound.rb),
# which knows the targets of the calls through a pointer or refuses the firmware.
# So no code between two polls of a stop is fetched from flash.
#
# With --write it writes two parts of a memory script, which name the input
# section of each such function and constant of the firmware's archives.
# They come from a link that places all code in RAM, and serve every
# firmware of the port; the stack bound refuses one that runs any of the
# functions while an engine runs (running_from_flash).  With --placed it refuses a
# firmware that has such a function outside the sections named:
#
#   once_in_ram   a function that nothing running reaches lies in RAM.
#
# The graph is as good as the lines of the target file: one that leaves out a
# target of a call hides it from both checks.
#
# A constant stays in RAM when running code, or data that stays, holds its
# address.  One that the start hands to running code in a variable is left in
# flash and read there as an image's bytes are: no graph of calls shows it, and
# nothing refuses it.
#
# Not seen: the code of the firmware's own objects and of the run-time library,
# which stays in RAM, a function that shares its input section with one that runs,
# and the text that the linker merges.
#
# The map is the linker's, of the same link.  Every input is untrusted, as in the
# stack bound.
#
# Usage: once_code.rb --objdump PATH --mcpu CPU --nm PATH --vectors SYM
#   --code SECTION,... [--boundaries SYMBOL,...] [--targets FILE]...
#   [--archive FILE]... --running FUNCTION,... --map FILE
#   [--spared PREFIX,...]
#   (--write FILE --write-constants FILE | --placed SECTION,...) ELF [IR...]

require_relative "stack_bound"

module OnceCode
  # An input section as the linker placed it: the object of an archive it came
  # from, its name, and its addresses.
  Input = Data.define(:object, :name, :start, :size) do
    def cover?(address) = address >= start && address < start + size
    def constant? = name.start_with?(".rodata.")
    def pattern = "*:#{object}(#{name})"
  end

  # A line of the map: address, load address, size, alignment, and for an input
  # section its archive, object and name, here a function's or a constant's.
  LINE = /\A\s*(\h+)\s+\h+\s+(\h+)\s+\d+\s+(\S+)\(([\w.+-]+)\):\((\.(?:text|rodata)\.[\w.$]+)\)\s*\z/

  # The same for a section that holds the functions of a whole object.
  WHOLE = /\A\s*\h+\s+\h+\s+(\h+)\s+\d+\s+(\S+)\(([\w.+-]+)\):\(\.text\)\s*\z/

  # The sections of one function or constant each that the map places from
  # archives other than the run-time library's.
  def self.inputs(map, library)
    found = map.each_line.filter_map do |line|
      match = line.match(LINE) or next
      next if library.include?(match[3]) || match[2].to_i(16).zero?

      Input.new(object: match[4], name: match[5], start: match[1].to_i(16), size: match[2].to_i(16))
    end
    raise StackBound::Error, "the map places no function of an archive" if found.empty?

    whole = map.each_line.filter_map { |line| line.match(WHOLE) }.find { |m| m[1].to_i(16).positive? && !library.include?(m[2]) }
    raise StackBound::Error, "#{whole[3]} has one section for all its functions: a build directory configured with other flags?" if whole

    found.sort_by(&:start)
  end

  # The input section that holds an address, or nil.
  def self.holder(inputs, address)
    after = inputs.bsearch_index { |input| input.start > address } || inputs.size
    found = inputs[after - 1] if after.positive?
    found if found&.cover?(address)
  end

  # The sections of functions that nothing running reaches.
  def self.once(firmware, inputs, running)
    held = firmware.functions.group_by { |function| holder(inputs, function.start) }
    inputs.select { |input| held.key?(input) && held[input].none? { |function| running.key?(function.start) } }
  end

  # The sections of constants whose addresses nothing holds that stays in RAM:
  # running code, a constant that is held itself, or data of no archive's
  # constants, as a board's table in the firmware's own object.
  def self.unread(firmware, inputs, running)
    locate = StackBound.locator(firmware.functions)
    constants = inputs.select(&:constant?)
    held_by = Hash.new { |hash, key| hash[key] = [] }
    firmware.elf.relocations.each do |relocation|
      next unless relocation.kind == StackBound::ADDRESS_WORD
      next unless (constant = holder(constants, firmware.elf.resolved_word(relocation)))

      held_by[holder(constants, relocation.place) || locate.call(relocation.place)&.start || :data] << constant
    end
    read = held_by.flat_map { |place, held| place == :data || running.key?(place) ? held : [] }.uniq
    read.each { |constant| read.concat(held_by.fetch(constant, []) - read) }
    constants - read
  end

  def self.write(path, inputs)
    File.write(path, inputs.map(&:pattern).uniq.sort.map { |pattern| "#{pattern}\n" }.join)
  end

  def self.main(argv)
    options, elf, ir = StackBound.arguments(argv) do |o, given|
      o.on("--map FILE") { |v| given[:map] = v }
      o.on("--write FILE") { |v| given[:write] = v }
      o.on("--write-constants FILE") { |v| given[:write_constants] = v }
      o.on("--placed SECTIONS", Array) { |v| given[:placed] = v }
    end
    firmware = StackBound.firmware(options, elf, ir)
    unless firmware.findings.empty?
      warn firmware.findings.uniq.map { |finding| "#{elf}: #{finding}" }
      return 1
    end
    inputs = inputs(StackBound.read(options.fetch(:map)), options[:archives])
    running = StackBound.running(firmware, options)
    once = once(firmware, inputs, running)
    if options[:placed]
      in_ram = once.reject { |input| options[:placed].include?(firmware.elf.section_at(input.start)) }
      warn in_ram.map { |input| "#{elf}: once_in_ram: nothing that runs reaches #{input.pattern}, #{input.size} bytes" }
      return in_ram.empty? ? 0 : 1
    end
    write(options.fetch(:write), once)
    write(options.fetch(:write_constants), unread(firmware, inputs, running))
    0
  rescue StackBound::Error, OptionParser::ParseError, KeyError => e
    warn "#{elf || 'once_code.rb'}: #{e.message}"
    2
  end
end

exit OnceCode.main(ARGV) if $PROGRAM_NAME == __FILE__
