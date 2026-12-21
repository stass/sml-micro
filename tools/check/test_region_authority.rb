require "minitest/autorun"
require "fileutils"
require "tmpdir"
require_relative "region_authority"

# Seeded faults: a planted maker of a supply or a planted copy of a region
# outside its sites is found; the sites themselves and tests are not.
class TestRegionAuthority < Minitest::Test
  # Kept apart so this file's fixtures read as the words they plant.
  SUPPLY = "program_names"
  COPY = "region_copy"
  EXIT = "Ssa_region.exit"

  def tree(files)
    Dir.mktmpdir do |root|
      files.each do |path, text|
        FileUtils.mkdir_p(File.join(root, File.dirname(path)))
        File.write(File.join(root, path), text)
      end
      yield root
    end
  end

  def found(files)
    tree(files) do |root|
      RegionAuthority.files(root).flat_map do |path|
        RegionAuthority.findings(path, File.read(File.join(root, path)))
      end
    end
  end

  def test_planted_callers_are_found
    planted = {
      "compiler/lib/core/match_compile.ml" => "let names, authority = Core_name.#{SUPPLY} ()\n",
      "compiler/lib/ssa/ssa_build.ml" => "let x = 1\nlet r = Core_name.#{COPY} names r\n",
      "compiler/lib/ssa/select.ml" => "open Core_name\nlet names = #{SUPPLY} ()\n",
      "compiler/lib/ssa/switch_folding.ml" => "let forged b = Ssa_ir.Exit (#{EXIT} b ~target:0 [])\n",
    }
    assert_equal [
      "compiler/lib/core/match_compile.ml:1: #{SUPPLY} outside its sites: " \
      "let names, authority = Core_name.#{SUPPLY} ()",
      "compiler/lib/ssa/select.ml:2: #{SUPPLY} outside its sites: let names = #{SUPPLY} ()",
      "compiler/lib/ssa/ssa_build.ml:2: #{COPY} outside its sites: let r = Core_name.#{COPY} names r",
      "compiler/lib/ssa/switch_folding.ml:1: #{EXIT} outside its sites: " \
      "let forged b = Ssa_ir.Exit (#{EXIT} b ~target:0 [])",
    ], found(planted)
  end

  def test_sites_and_tests_are_not_found
    allowed = {
      "compiler/lib/driver/driver.ml" => "let names, authority = Core_name.#{SUPPLY} ()\n",
      "compiler/lib/core/core_ir.ml" => "let fresh = Core_name.#{COPY} names region\n",
      "compiler/lib/core/core_name.mli" => "val #{SUPPLY} : unit -> supply * authority\n",
      "compiler/test/test_core.ml" => "let names, authority = Core_name.#{SUPPLY} ()\n",
      "compiler/lib/core/other.ml" => "let #{SUPPLY}s_count = 0\n",
      "compiler/lib/ssa/ssa_build.ml" => "let x = Exit (#{EXIT} opened ~target arguments)\n",
      "compiler/lib/ssa/ssa_ir.mli" => "  | Exit of #{EXIT}\n",
      "compiler/lib/ssa/slots.ml" => "let leaves = Ssa_region.exits\n",
    }
    assert_empty found(allowed)
  end
end
