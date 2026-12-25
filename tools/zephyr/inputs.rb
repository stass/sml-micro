# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require "digest"
require "etc"
require "fileutils"
require "tmpdir"
require_relative "../board/target_text"
require_relative "../board/tool_run"
require_relative "../fetch/fetch"

# The pinned inputs of the Zephyr builds: Zephyr with the modules of its
# manifest that a Bluetooth firmware on the nRF54L15 needs, each at the
# manifest's commit; the GNU toolchain that compiles Zephyr and the port's
# glue; and the Python packages that Zephyr's own build scripts import. Each
# lies in EXTERNAL in a directory named after its hash, so a changed pin is
# fetched anew.
#
#   ruby inputs.rb EXTERNAL
#
# fetches what is not there yet: the only step here that uses the network.
module ZephyrInputs
  class Error < StandardError; end

  # An archive: its name, the place it is fetched from and its hash.
  Archive = Data.define(:name, :url, :sha256) do
    def dir(external) = File.join(external, "#{name}-#{sha256}")
    def fetch(external) = Fetch.fetch(url, sha256:, into: dir(external))
  end

  def self.github(name, repository, commit, sha256)
    Archive.new(name:, url: "https://codeload.github.com/zephyrproject-rtos/#{repository}/tar.gz/#{commit}", sha256:)
  end
  private_class_method :github

  VERSION = "4.5.0"
  ZEPHYR = github("zephyr", "zephyr", "41d10b59730406bbab4ca9f1fbbe9e96aafb4966",
                  "fd25cc185d8d8fccd9d4cc2ae283b4a5e66263e2923d200eec004f9af2c2c68c")
  MODULES = [
    github("cmsis_6", "CMSIS_6", "1c1840af7a7e757d6e2fec3ddb0e5ce0dfcc93c8",
           "4ee154a85f45bdd27b35c7341ce4ac487a863a2c9c513d3baa19302f77934649"),
    github("hal_nordic", "hal_nordic", "c708b9fe1b7a36090c468374811a6e934b97e54a",
           "f764e758797fd541240516adcdcb77a5f86b2886b3d70b6af9b61f60c1ccfcd8"),
    github("mbedtls", "mbedtls", "c43f34b93797e81fd0257c30004dcd0ae332ae51",
           "68545f60ac5f18e4d32cf8f17057f2ae7969536ea70d5b6388cc70e1c6905975"),
    github("tf-psa-crypto", "tf-psa-crypto", "765af96a20a2b408474dcd950372ba9af4d26b62",
           "5ffd30eb38f556730dd4d8bf9759d739daa7a7d398ab69875165bf573339b5c6"),
    github("tf-psa-crypto-drivers", "tf-psa-crypto-drivers", "edb74a92e602cd21a218836aff41a0600229978c",
           "cbfed0a83a8500f7b8957b8e357a63e8339dbf7c1304f9c224176cac9b006011"),
    github("segger", "segger", "50892fdbcf2f570e67baa72b8894a66b16946f72",
           "c33603042787c3564695f0a922309e7d49f3afdc1501c838c46c9318a0dba5d7")
  ].freeze

  # Arm's GNU toolchain, one release with a build for each development host.
  TOOLCHAIN_RELEASE = "14.2.rel1"
  TOOLCHAINS = {
    %w[Darwin x86_64] => ["darwin-x86_64", "2d9e717dd4f7751d18936ae1365d25916534105ebcb7583039eff1092b824505"],
    %w[Darwin arm64] => ["darwin-arm64", "c7c78ffab9bebfce91d99d3c24da6bf4b81c01e16cf551eb2ff9f25b9e0a3818"],
    %w[Linux x86_64] => ["x86_64", "62a63b981fe391a9cbad7ef51b17e49aeaa3e7b0d029b36ca1e9c3b2a9b78823"],
    %w[Linux aarch64] => ["aarch64", "87330bab085dd8749d4ed0ad633674b9dc48b237b61069e3b481abd364d0a684"]
  }.freeze

  def self.toolchain(host = Etc.uname.values_at(:sysname, :machine))
    build, sha256 = TOOLCHAINS.fetch(host) do
      raise Error, "Arm's GNU toolchain #{TOOLCHAIN_RELEASE} has no build for #{host.join(' ')}"
    end
    file = "arm-gnu-toolchain-#{TOOLCHAIN_RELEASE}-#{build}-arm-none-eabi.tar.xz"
    Archive.new(name: "arm-gnu-toolchain", sha256:,
                url: "https://developer.arm.com/-/media/Files/downloads/gnu/#{TOOLCHAIN_RELEASE}/binrel/#{file}")
  end

  # The Python packages, by the hashes of python-packages.txt. Two of them are
  # compiled for one release of CPython, which the directory's name tells.
  class Packages
    LIST = File.join(__dir__, "python-packages.txt")
    RELEASES = %w[3.13 3.14].freeze
    SECONDS = 300

    def name = "python-packages"

    # The interpreter: the first of RELEASES on PATH.
    def python
      @python ||= RELEASES.reverse.map { "python#{_1}" }.find { ToolRun.run([_1, "--version"], 20).ok? } ||
                  raise(Error, "Zephyr's build scripts need CPython #{RELEASES.join(' or ')} on PATH")
    end

    def dir(external)
      File.join(external, "#{name}-#{python}-#{Digest::SHA256.file(LIST).hexdigest}")
    end

    def fetch(external)
      into = dir(external)
      return into if File.directory?(into)

      FileUtils.mkdir_p(external)
      Dir.mktmpdir(".fetch-", external) do |work|
        staged = File.join(work, "packages")
        pip = ToolRun.run([python, "-I", "-m", "pip", "--isolated", "--disable-pip-version-check", "install",
                           "--no-cache-dir", "--no-deps", "--no-compile", "--only-binary", ":all:",
                           "--require-hashes", "--index-url", "https://pypi.org/simple",
                           "--target", staged, "--requirement", LIST], SECONDS)
        raise Error, "pip #{pip.ending}: #{ToolRun.lines(pip.output).last(3).map { TargetText.new(_1).escaped }.join('; ')}" unless pip.ok?

        Fetch.rename(staged, into)
      end
      into
    end
  end

  PACKAGES = Packages.new

  def self.all = [ZEPHYR, *MODULES, toolchain, PACKAGES]

  # What external does not hold: the name of each input, or why this host can
  # have none of it.
  def self.missing(external)
    [ZEPHYR, *MODULES, method(:toolchain), PACKAGES].filter_map do |input|
      input = input.call if input.is_a?(Method)
      input.name unless File.directory?(input.dir(external))
    rescue Error => e
      e.message
    end
  end

  def self.main(argv)
    abort "usage: ruby inputs.rb EXTERNAL" unless argv.size == 1
    all.each { puts "fetch: #{_1.name} -> #{_1.fetch(argv[0])}" }
  rescue Error, Fetch::Error, ToolRun::Unreaped, SystemCallError => e
    abort "fetch: #{e.message}"
  end
end

ZephyrInputs.main(ARGV) if $PROGRAM_NAME == __FILE__
