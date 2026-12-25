#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The images of the ports' blink test (test_blink.c) as constant data.
#
#   ruby blink_asked.rb --smlmc PROGRAM --writer PROGRAM --out DIR
#
# Builds runtime/test/device_apps/blink.sml with smlmc once for each ASKED
# below, whose pin, end policy and entry take the place of what the program's
# project file states. DIR/blink_images.c then holds these images beside those
# that are written by hand: the writer (runtime/test/blink_images.c) makes it.

require 'fileutils'
require 'optparse'
require_relative '../../../bench/images'

module BlinkAsked
  SECONDS = 120
  PROGRAM = File.join(BenchRun::REPO, 'runtime/test/device_apps/blink')

  # A pin, an end policy or NO_END for a line that states none, and an entry.
  Asked = Data.define(:pin, :ending, :entry) do
    def name = "blink_#{pin}_#{ending}_#{entry}"
    def line = ending == NO_END ? "led = \"#{pin}\"" : "led = { at = \"#{pin}\", end = \"#{ending}\" }"
  end
  NO_END = 'none'

  # The pin that blinks on each board (smlm_port_test_pin_name).
  PINS = %w[D7 LED0 D11_R].freeze
  # What the cases of test_blink.c run: each policy with an entry that returns and
  # one that faults, after a last level that the policy changes or must keep.
  ENDS = [
    [NO_END, 'main'],
    %w[release main], %w[low main], %w[high returnsOff], %w[hold main],
    %w[release faultsOn], %w[low faultsOn], %w[high faultsOff], %w[hold faultsOff]
  ].freeze
  # The last asks for a pin that no board has.
  ASKED = [*PINS.product(ENDS).map { |pin, ends| Asked.new(pin, *ends) }, Asked.new('D77', NO_END, 'main')].freeze

  module_function

  # The program's project file with the line of the pin and the entry of asked.
  def project(asked)
    lines = { /^led = .*$/ => asked.line, /^entry = .*$/ => "entry = \"#{asked.entry}\"" }
    lines.reduce(File.read("#{PROGRAM}.toml")) do |text, (stated, line)|
      raise BenchRun::Error, "#{PROGRAM}.toml: not one #{stated.source}" unless text.scan(stated).size == 1

      text.sub(stated, line)
    end
  end

  def built(asked, tools)
    manifest, image = %w[toml img].map { File.join(tools[:out], "#{asked.name}.#{_1}") }
    File.write(manifest, project(asked))
    made = BenchRun.build_step([tools[:smlmc], 'build', manifest, "#{PROGRAM}.sml", image], image, timeout: SECONDS)
    raise BenchRun::Error, "#{asked.name}: #{made.inspect}" unless made == image

    [asked.pin, asked.ending, asked.entry, image]
  end

  def main(argv)
    tools = {}
    OptionParser.new do |o|
      %i[smlmc writer out].each { |name| o.on("--#{name} VALUE") { tools[name] = File.expand_path(_1) } }
    end.parse!(argv)
    raise BenchRun::Error, 'give --smlmc, --writer and --out alone' unless tools.size == 3 && argv.empty?

    FileUtils.mkdir_p(tools[:out])
    path = File.join(tools[:out], 'blink_images.c')
    images = ASKED.flat_map { built(_1, tools) }
    written = system(tools[:writer], *images, out: "#{path}.new")
    raise BenchRun::Error, 'the writer of the images failed' unless written

    File.rename("#{path}.new", path)
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    BlinkAsked.main(ARGV)
  rescue BenchRun::Error, OptionParser::ParseError => e
    warn "blink_asked.rb: #{e.message}"
    exit 2
  end
end
