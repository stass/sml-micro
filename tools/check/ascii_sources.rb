require_relative "comment_references"

# Sources we wrote are ASCII-only.  A byte above 0x7f in a source file
# (a typographic dash or quote pasted into a comment, an accented name, a
# symbol in a string) renders differently across editors, terminals and
# diff tools, breaks tools that read bytes as single-byte text, and is
# invisible in review.  This check fails on any such byte in our sources
# (C, assembly, OCaml, SML, Ruby, Strata, TLA+, configs, linker scripts,
# make, CMake, dune and shell), and names the file, line, column and byte.
# Where a character beyond ASCII is needed, the source writes an escape
# (\u00A7 in Ruby, \xC2\xA7 in C) so the file itself stays ASCII.
#
# Not scanned: Markdown (prose may hold any character); imported code (a
# directory with ORIGIN.md, which keeps upstream's bytes); and the files of a
# directory named fuzz, which are raw corpus inputs: arbitrary bytes by
# design, not text.  Generated files are build outputs in the build tree,
# never in the source tree, so scanning the source tree covers their
# generators instead.
#
# Usage: ruby tools/check/ascii_sources.rb [ROOT]
# Prints each finding as FILE:LINE:COLUMN: byte 0xNN and exits 1 when there
# is one.  The column counts bytes from 1.
module AsciiSources
  ROOTS = (CommentReferences::ROOTS + %w[docs]).freeze
  DATA_DIRS = %w[fuzz].freeze

  def self.scanned?(rel)
    parts = rel.split("/")
    return false if File.extname(rel) == ".md"
    (parts[0...-1] & DATA_DIRS).empty?
  end

  # One finding per line holding a high byte: the first such byte.
  def self.findings(path, bytes)
    bytes.b.each_line.with_index(1).filter_map do |line, n|
      i = line.index(/[\x80-\xff]/n) or next
      format("%s:%d:%d: byte 0x%02X", path, n, i + 1, line.getbyte(i))
    end
  end

  def self.run(root)
    all = CommentReferences.files(root, ROOTS).flat_map do |path|
      rel = path.delete_prefix("#{root}/")
      scanned?(rel) ? findings(rel, File.binread(path)) : []
    end
    all.each { puts _1 }
    all.empty?
  end
end

exit(AsciiSources.run(ARGV.fetch(0, ".")) ? 0 : 1) if $PROGRAM_NAME == __FILE__
