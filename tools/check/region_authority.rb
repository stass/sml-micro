# Only lowering makes a region, a placement or a passed region: each takes
# the authority that comes with the program's one supply of names.  A pass
# that made a supply of its own would get an authority that works on the
# program's regions too, so this check holds who makes a supply: under
# compiler/lib, the word program_names stands only in the driver, which
# hands the authority to lowering, and in Core_name, which defines it.
# Core_name.region_copy makes a region without the authority, for the copy
# of a region block that renames what the copy places in it; the word
# stands only in Core_ir, whose copy of a region block is its one caller,
# and in Core_name.  An SSA region exit passes the leave of its region the
# values that region gives, and only SSA building, which reads the core
# region block, makes one: the word Ssa_region.exit stands only in
# Ssa_build and in Ssa_ir, whose terminator holds it (Ssa_region, which
# defines it, does not name itself).  Tests sit outside compiler/lib and
# make supplies and exits of their own; compiler/bin and compiler/host make
# none and are not read.
#
# A word search, not a parse: a comment naming the word outside its sites
# is a finding too, which keeps the sites easy to find.
#
# Usage: ruby tools/check/region_authority.rb [ROOT]
# Prints each finding as FILE:LINE: TEXT and exits 1 when there is one.
module RegionAuthority
  DEFINER = %w[compiler/lib/core/core_name.ml compiler/lib/core/core_name.mli].freeze
  SITES = {
    "program_names" => DEFINER + %w[compiler/lib/driver/driver.ml],
    "region_copy" => DEFINER + %w[compiler/lib/core/core_ir.ml],
    "Ssa_region.exit" => %w[compiler/lib/ssa/ssa_build.ml compiler/lib/ssa/ssa_ir.mli],
  }.freeze
  EXTENSIONS = %w[.ml .mli .mll .mly].freeze

  # The OCaml sources under compiler/lib, relative to [root], sorted.
  def self.files(root)
    Dir.glob("compiler/lib/**/*", base: root)
       .select { |path| EXTENSIONS.include?(File.extname(path)) }
       .sort
  end

  # The findings in [text], the contents of [path] (relative to the root).
  def self.findings(path, text)
    text.each_line.with_index(1).flat_map do |line, number|
      SITES.filter_map do |word, sites|
        next if sites.include?(path) || line !~ /\b#{Regexp.escape(word)}\b/
        "#{path}:#{number}: #{word} outside its sites: #{line.strip}"
      end
    end
  end

  def self.run(root)
    found = files(root).flat_map { |path| findings(path, File.read(File.join(root, path))) }
    found.each { |finding| puts finding }
    found.empty?
  end
end

exit(RegionAuthority.run(ARGV.fetch(0, ".")) ? 0 : 1) if $PROGRAM_NAME == __FILE__
