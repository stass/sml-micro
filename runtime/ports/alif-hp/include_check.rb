# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The HP port's check that its build compiles no header of Alif's device
# pack, nor any other from outside the inputs it names: every source and
# header that the compiler read for an object of the build lies under one
# of the allowed roots, which the caller gives: the runtime's own sources,
# CMSIS-Core's headers, the compiler's own headers and the generated
# sources.  Link inputs (scripts, libraries) are not checked here; the
# link's are named in the port's CMakeLists.txt alone.  The headers read are
# the compiler's record of them, as Ninja keeps it, not a reading of the
# sources' #include lines, so a header reached through any path, macro or
# include directory counts.
#
#   ruby include_check.rb NINJA BUILD (--except PREFIX | --only PREFIX) ROOT...
#
# NINJA is the ninja that built BUILD.  The objects checked are those of
# every target whose name does not start with PREFIX (--except), or only
# of those whose name does (--only), which is how a seed's object is
# checked apart from the build's.  Findings go to standard error, one per
# line, with exit 1.
module IncludeCheck
  OBJECT = %r{\A(\S*CMakeFiles/([^/]+)\.dir/\S+): #deps}

  # The headers each selected object read, from ninja -t deps.
  def self.deps(ninja, build, select)
    out = IO.popen([ninja, "-C", build, "-t", "deps"], &:read)
    abort "include_check.rb: #{ninja} -t deps failed in #{build}" unless $?.success?
    object = nil
    out.lines(chomp: true).each_with_object(Hash.new { |h, k| h[k] = [] }) do |line, deps|
      if (m = OBJECT.match(line))
        object = select.call(m[2]) ? m[1] : nil
      elsif object && !line.strip.empty?
        deps[object] << File.expand_path(line.strip, build)
      end
    end
  end

  def self.inside?(path, roots)
    real = File.realpath(path)
    roots.any? { |root| real == root || real.start_with?("#{root}/") }
  end

  def self.main(argv)
    ninja, build, mode, prefix, *roots = argv
    unless ninja && build && %w[--except --only].include?(mode) && prefix && !roots.empty?
      abort "usage: include_check.rb NINJA BUILD (--except PREFIX | --only PREFIX) ROOT..."
    end
    select = ->(target) { target.start_with?(prefix) == (mode == "--only") }
    roots = roots.map { |root| File.realpath(root) }
    deps = deps(ninja, build, select)
    abort "include_check.rb: no object of #{build} was selected" if deps.empty?
    found = deps.flat_map do |object, headers|
      headers.reject { |h| inside?(h, roots) }
             .map { |h| "#{object}: reads #{h}, outside the build's allowed include roots" }
    end
    found.each { |f| warn f }
    exit(found.empty? ? 0 : 1)
  end
end

IncludeCheck.main(ARGV) if $PROGRAM_NAME == __FILE__
