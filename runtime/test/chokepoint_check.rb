# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The container chokepoint: only the container reader reads an image's
# header and directory (design 10, "Container version 1"; runtime/src/
# container.h). A C source that names a field or the size of either layout,
# a generated name SMLM_IMAGE_HEADER_* or SMLM_IMAGE_DIRECTORY_RECORD_*,
# decodes one, so every C-family source of the tree but the reader's is
# refused for naming one. What the check sees is names: a source that reads
# a field at a literal offset passes it, and review is what refuses that.
#
#   ruby chokepoint_check.rb ROOT ALLOWED EXEMPT...
#
# Every .c, .h, .inc and .def file under ROOT is scanned (directories whose
# names start with a dot are not: .git, .claude), but ALLOWED, the one
# source that may name the fields, and the files under each EXEMPT
# directory, the tests, which write images. Paths are relative to ROOT.
# ALLOWED must exist, so a renamed reader fails the check instead of
# emptying it. Exit 0 when no other source names a field; exit 1 listing
# each source and the first name it uses otherwise.
module ChokepointCheck
  NAME = /\bSMLM_IMAGE_(?:HEADER|DIRECTORY_RECORD)_[A-Z0-9_]+/

  def self.offenders(root, allowed, exempt)
    Dir.glob("**/*.{c,h,inc,def}", base: root).sort
       .reject { _1 == allowed }
       .reject { |path| exempt.any? { path.start_with?("#{_1}/") } }
       .filter_map do |path|
         name = File.read(File.join(root, path))[NAME]
         "#{path}: names #{name}" if name
       end
  end

  def self.main(argv)
    root, allowed, *exempt = argv
    if allowed.nil?
      warn "usage: chokepoint_check.rb ROOT ALLOWED EXEMPT..."
      return 2
    end
    unless File.file?(File.join(root, allowed))
      warn "chokepoint_check.rb: the reader #{allowed} does not exist"
      return 1
    end
    found = offenders(root, allowed, exempt)
    found.each do
      warn "only #{allowed} reads the image header and directory; #{_1}"
    end
    found.empty? ? 0 : 1
  end
end

exit ChokepointCheck.main(ARGV) if $PROGRAM_NAME == __FILE__
