require "minitest/autorun"
require "fileutils"
require "tmpdir"
require_relative "comment_references"

# Seeded faults: a reference planted in a comment of each syntax is found,
# and the allowed kinds and text outside comments are not.
class TestCommentReferences < Minitest::Test
  # The words a reference is made of, kept apart in this file so its own
  # fixtures are not findings of the check over the tree.
  D = "design"
  S = "section"
  P = "plan"
  G = "gate"

  def found(path, text) = CommentReferences.findings(path, text)

  def test_planted_references_are_found
    assert_equal ["a.c:2: * the ring's order (#{D} #{S} 14)."],
                 found("a.c", "/* The queue keeps\n * the ring's order (#{D} #{S} 14).\n */\nint x;\n")
    assert_equal ["a.ml:1: see #{D} 8"], found("a.ml", "let x = 1 (* see #{D} 8 *)\n")
    assert_equal ["a.rb:1: # #{P} M5.3 adds this"], found("a.rb", "x = 1 # #{P} M5.3 adds this\n")
    assert_equal ["a.dl:1: # docs/#{D}/09-vm.md"], found("a.dl", "# docs/#{D}/09-vm.md\nfact(x: 1).\n")
    assert_equal ["a.tla:1: \\* #{S} 11 says"], found("a.tla", "\\* #{S} 11 says\n")
    assert_equal ["a.jlinkscript:1: see #{D} 25"], found("a.jlinkscript", "/* see #{D} 25 */\nint x;\n")
    assert_equal ["Makefile:1: # (#{G} G8a)"], found("Makefile", "# (#{G} G8a)\nall:\n")
  end

  def test_allowed_kinds_and_code_are_not_found
    assert_empty found("a.ml", "(* The Definition, section 6.5. *)\n")
    assert_empty found("a.c", "/* the code section 30 units long */\n")
    assert_empty found("a.rb", "# Section 1 starts at 0 (doc-reference-ok).\n")
    assert_empty found("a.ml", "let p = {|(* #{D} 4 *)|}\n")
    assert_empty found("a.c", "const char *s = \"#{D} 4\";\n")
    assert_empty found("a.md", "#{D} 4\n")
  end

  def test_imported_code_is_not_scanned
    Dir.mktmpdir do |root|
      dir = File.join(root, "tools", "lib")
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "ORIGIN.md"), "imported\n")
      File.write(File.join(dir, "a.rb"), "# #{D} 4\n")
      File.write(File.join(root, "tools", "b.rb"), "# #{D} 4\n")
      assert_equal [File.join(root, "tools", "b.rb")], CommentReferences.files(root)
    end
  end
end
