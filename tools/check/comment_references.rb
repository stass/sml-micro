# Comments cite no design document.  A comment states its contract or
# invariant itself; a pointer to a design file, a section number, a plan
# item or a docs/ path goes stale when the document moves and leaves the
# reader without the rule.  This check fails on such a pointer in a
# comment of our sources (C, OCaml, SML, Ruby, Strata, TLA+, CMake, make,
# dune and shell).  Imported code (a directory with ORIGIN.md) and
# Markdown are not scanned.
#
# Allowed: a citation of the Definition of Standard ML (a line that names
# the Definition), whose rules the compiler implements by name; "section N"
# followed by a size in units, bytes or words (an image section); and a
# line marked "doc-reference-ok", for text that names another document on
# purpose (an image's numbered sections, an external manual).
#
# Usage: ruby tools/check/comment_references.rb [ROOT]
# Prints each finding as FILE:LINE: TEXT and exits 1 when there is one.
module CommentReferences
  REFERENCE = /
    \b[Dd]esign(?:\s+section)?\s+\d |
    \b[Ss]ections?\s+\d+(?![\d.]*\s+(?:units|bytes|words)\b) |
    \u00A7 |
    \b[Pp]lan\s+(?:item\s+|section\s+)?(?:M\d|\d) |
    \bdocs\/(?:design|implementation-plan|track) |
    \bgate\s+G\d
  /x
  ALLOWED = [/\bDefinition\b/, /doc-reference-ok/].freeze
  ROOTS = %w[compiler runtime basis spec tools examples bench Makefile dune dune-project].freeze
  SKIP_DIRS = %w[_build .git].freeze

  # The comment syntax of a file, or nil for a file this check does not
  # read.  :hash covers Ruby, shell, CMake, make and Strata; :semicolon dune.
  def self.syntax(path)
    base = File.basename(path)
    return :hash if %w[Makefile CMakeLists.txt].include?(base)
    return :semicolon if base == "dune" || base == "dune-project"
    case File.extname(path)
    when ".c", ".h", ".jlinkscript" then :c
    when ".ml", ".mli", ".mll", ".mly", ".sml", ".sig", ".fun" then :ml
    when ".tla" then :tla
    when ".rb", ".sh", ".cmake", ".dl", ".mk", ".cfg" then :hash
    end
  end

  # The comment text of each line, as [line number, text] pairs.  Comments
  # are found by their delimiters alone: a delimiter inside a string
  # literal is read as one, which errs toward scanning more text.
  def self.comments(text, syntax)
    depth = 0
    quoted = false
    out = []
    text.each_line.with_index(1) do |line, n|
      case syntax
      when :hash, :semicolon
        mark = syntax == :hash ? "#" : ";"
        i = line.index(mark)
        out << [n, line[i..]] if i
      else
        kept = +""
        rest = line
        open_re, close_re = syntax == :c ? [%r{/\*}, %r{\*/}] : [/\(\*/, /\*\)/]
        if syntax == :ml && depth.zero? && quoted
          close = rest.index("|}")
          rest = close ? rest[(close + 2)..] : ""
          quoted = false if close
        end
        if syntax == :ml && depth.zero? && !quoted && (q = rest.index("{|")) &&
           (!(o = rest.index("(*")) || q < o)
          close = rest.index("|}", q + 2)
          kept_before = rest[0...q]
          rest = close ? kept_before + rest[(close + 2)..] : kept_before
          quoted = true unless close
        end
        if syntax == :c && depth.zero? && (i = rest.index("//")) && !rest[0...i].include?("/*")
          kept << rest[i..]
          rest = rest[0...i]
        end
        if syntax == :tla && depth.zero? && (i = rest.index("\\*"))
          kept << rest[i..]
          rest = rest[0...i]
        end
        until rest.empty?
          if depth.zero?
            m = open_re.match(rest) or break
            depth = 1
            rest = m.post_match
          else
            o = syntax == :c ? nil : open_re.match(rest)
            c = close_re.match(rest)
            if c.nil?
              kept << rest
              break
            elsif o && o.begin(0) < c.begin(0)
              kept << rest[0...o.end(0)]
              depth += 1
              rest = o.post_match
            else
              kept << rest[0...c.begin(0)]
              depth -= 1
              rest = c.post_match
            end
          end
        end
        out << [n, kept] unless kept.empty?
      end
    end
    out
  end

  def self.findings(path, text)
    syn = syntax(path) or return []
    comments(text, syn).filter_map do |n, comment|
      next unless comment.match?(REFERENCE)
      next if ALLOWED.any? { comment.match?(_1) }
      "#{path}:#{n}: #{comment.strip}"
    end
  end

  def self.files(root, roots = ROOTS)
    roots.flat_map do |top|
      start = File.join(root, top)
      next [start] if File.file?(start)
      next [] unless File.directory?(start)
      walk(start)
    end
  end

  def self.walk(dir)
    return [] if File.exist?(File.join(dir, "ORIGIN.md"))
    Dir.children(dir).sort.flat_map do |name|
      path = File.join(dir, name)
      if File.directory?(path)
        SKIP_DIRS.include?(name) ? [] : walk(path)
      else
        [path]
      end
    end
  end

  def self.run(root)
    all = files(root).flat_map do |path|
      rel = path.delete_prefix("#{root}/")
      findings(rel, File.binread(path).force_encoding(Encoding::UTF_8).scrub)
    end
    all.each { puts _1 }
    all.empty?
  end
end

exit(CommentReferences.run(ARGV.fetch(0, ".")) ? 0 : 1) if $PROGRAM_NAME == __FILE__
