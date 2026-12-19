require "minitest/autorun"
require "fileutils"
require "tmpdir"
require_relative "ascii_sources"

# Seeded faults: a non-ASCII byte planted in a source of each language is
# found with its position; Markdown, imported code and raw corpus inputs
# are not scanned.
class TestAsciiSources < Minitest::Test
  DASH = "\xE2\x80\x94".b # a UTF-8 em dash

  def found(path, text) = AsciiSources.findings(path, text.b)

  def test_planted_bytes_are_found
    assert_equal ["a.c:2:5: byte 0xE2"], found("a.c", "int x;\n/* a#{DASH} */\n")
    assert_equal ["a.ml:1:11: byte 0xE2"], found("a.ml", "(* a dash #{DASH} *)\n")
    assert_equal ["a.rb:1:6: byte 0xE2"], found("a.rb", "x = \"#{DASH}\"\n")
    assert_equal ["a.dl:3:3: byte 0xC3"], found("a.dl", "\n\n# \xC3\xA9\n")
  end

  def test_ascii_text_is_clean
    assert_empty found("a.c", "int x = 0x7f; /* \\u00A7 */\n")
  end

  def test_markdown_imported_code_and_corpus_are_not_scanned
    Dir.mktmpdir do |root|
      write = lambda do |rel|
        path = File.join(root, rel)
        FileUtils.mkdir_p(File.dirname(path))
        File.binwrite(path, DASH)
      end
      %w[tools/a.rb tools/b.md tools/lib/ORIGIN.md tools/lib/c.rb
         runtime/test/fuzz/admission/input].each { write.(_1) }
      File.write(File.join(root, "tools", "lib", "ORIGIN.md"), "imported\n")
      out, = capture_io { refute AsciiSources.run(root) }
      assert_equal "tools/a.rb:1:1: byte 0xE2\n", out
    end
  end
end
