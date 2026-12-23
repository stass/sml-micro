# frozen_string_literal: true

# smlm-inspect as a program: its exit status and its two streams for an image
# it shows, one whose schema section is refused, one that is no image, a file
# that is not there, and no argument.
#
#   ruby inspect_tool.rb SMLM_INSPECT SCHEMAS_EVERY_HEX
#
# What the text says of each word is test_schema_text's.

require "open3"
require "tmpdir"
require "zlib"

CRC_AT = 28 # the header's CRC, over the image with the field zero

def with_crc(image)
  image = image.dup
  image[CRC_AT, 4] = [0].pack("V")
  image[CRC_AT, 4] = [Zlib.crc32(image)].pack("V")
  image
end

def expect(name, answer, status, out, err)
  got_out, got_err, got = answer
  return if got.exitstatus == status && out === got_out && err === got_err

  abort "#{name}: exit #{got.exitstatus}, output #{got_out.inspect}, error #{got_err.inspect}"
end

tool, fixture = ARGV
image = [File.readlines(fixture).map { _1.sub(/#.*/, "") }.join.delete(" \n")].pack("H*")
abort "the fixture's CRC is not its own" unless with_crc(image) == image

# The directory record of the schemas, the fifth, gives the section's offset;
# word 7 of the section is a leaf, and bit 8 of it no leaf's.
leaf_at = image[32 + (4 * 12) + 4, 4].unpack1("V") + (4 * 7)
faulted = image.dup
faulted.setbyte(leaf_at + 1, 1)

Dir.mktmpdir do |dir|
  path = File.join(dir, "image")
  run = lambda do |bytes|
    File.binwrite(path, bytes)
    Open3.capture3(tool, path)
  end
  expect("an image", run.call(image), 0, /\Amessage descriptors: 2\ndescriptor 0: .*^ {6}u16\n\z/m, "")
  expect("a refused section", run.call(with_crc(faulted)), 1, "",
         "smlm-inspect: the schema section, word 7: an unused field that is not zero\n")
  expect("a cut image", run.call(image[0, 200]), 1, "", /\Asmlm-inspect: not an image: /)
  expect("no file", Open3.capture3(tool, File.join(dir, "none\e")), 2, "", /\A[^\e]*none\\x1[bB][^\e]*\z/)
  expect("no argument", Open3.capture3(tool), 2, "", "usage: smlm-inspect IMAGE\n")
end
puts "smlm-inspect: 5 runs as expected"
