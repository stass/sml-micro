# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require "minitest/autorun"
require "rbconfig"
require "tmpdir"
require_relative "build"

# The Zephyr build's host side, on a host that has none of its inputs: it
# refuses by name and leaves nothing behind; the environment that Zephyr's
# build reads names the pinned inputs and no other; and every pin is one.
class TestZephyrBuild < Minitest::Test
  BUILD = File.join(__dir__, "build.rb")

  def arguments(external, out)
    ["--external", external, "--board", "some_board", "--app", "zephyr:samples/hello_world", "--out", out]
  end

  def test_without_its_inputs_it_names_them_and_builds_nothing
    Dir.mktmpdir do |root|
      run = ToolRun.run([RbConfig.ruby, BUILD, *arguments(File.join(root, "external"), File.join(root, "out/app"))], 60)
      assert_equal 1, run.status
      %w[zephyr cmsis_6 hal_nordic mbedtls tf-psa-crypto tf-psa-crypto-drivers segger make\ fetch-zephyr].each do |name|
        assert_includes run.output, name
      end
      assert_empty Dir.children(root)
    end
  end

  def test_the_environment_names_no_input_but_the_pinned
    options = ZephyrBuild.options(arguments("/external", "/out/app"))
    environment = ZephyrBuild.environment(options)
    assert_equal ZephyrInputs::ZEPHYR.dir("/external"), environment.fetch("ZEPHYR_BASE")
    assert_equal ZephyrInputs.toolchain.dir("/external"), environment.fetch("GNUARMEMB_TOOLCHAIN_PATH")
    ENV["EXTRA_DTC_OVERLAY_FILE"] = "/other.overlay"
    refute_includes ZephyrBuild.environment(options), "EXTRA_DTC_OVERLAY_FILE"
  rescue ZephyrInputs::Error => e
    skip e.message
  ensure
    ENV.delete("EXTRA_DTC_OVERLAY_FILE")
  end

  def test_a_directory_serves_one_configuration
    Dir.mktmpdir do |root|
      out = File.join(root, "app")
      kept = File.join(out, "CMakeCache.txt")
      ZephyrBuild.prepare(out, "one board\n")
      File.write(kept, "")
      ZephyrBuild.prepare(out, "one board\n")
      assert File.exist?(kept)
      ZephyrBuild.prepare(out, "another board\n")
      refute File.exist?(kept)
      File.write(File.join(root, "mine"), "")
      assert_raises(ZephyrBuild::Error) { ZephyrBuild.prepare(root, "one board\n") }
      assert File.exist?(File.join(root, "mine"))
    end
  end

  # With every input in its place the fetch step takes them as done, offline.
  def test_the_fetch_step_takes_what_is_there
    Dir.mktmpdir do |external|
      ZephyrInputs.all.each { FileUtils.mkdir_p(_1.dir(external)) }
      run = ToolRun.run([RbConfig.ruby, File.join(__dir__, "inputs.rb"), external], 60)
      assert_equal 0, run.status, run.output
      ZephyrInputs.all.each { assert_includes run.output, "fetch: #{_1.name} -> " }
    end
  rescue ZephyrInputs::Error => e
    skip e.message
  end

  def test_an_incomplete_command_is_refused
    assert_raises(ZephyrBuild::Error) { ZephyrBuild.options(["--board", "some_board"]) }
    assert_raises(ZephyrBuild::Error) { ZephyrBuild.options([*arguments("/external", "/out/app"), "more"]) }
    assert_equal ["-DX=y"], ZephyrBuild.options([*arguments("/external", "/out/app"), "--", "-DX=y"]).arguments
  end

  def test_every_archive_is_pinned_over_https
    archives = [ZephyrInputs::ZEPHYR, *ZephyrInputs::MODULES, *ZephyrInputs::TOOLCHAINS.keys.map { ZephyrInputs.toolchain(_1) }]
    archives.each do |archive|
      assert_match(/\A\h{64}\z/, archive.sha256)
      assert archive.url.start_with?("https://")
    end
    assert_equal archives.size, archives.map(&:sha256).uniq.size
  end

  def test_a_host_without_a_toolchain_is_refused
    assert_raises(ZephyrInputs::Error) { ZephyrInputs.toolchain(%w[Plan9 mips]) }
  end

  # The whole output reaches the log, past what the tool's run keeps.
  def test_a_step_that_fails_ends_with_its_log
    Dir.mktmpdir do |root|
      File.open(File.join(root, "app.log"), "wb") do |log|
        script = 'print "x" * 100_000, "\nthe \e]reason\n"; exit 3'
        error = assert_raises(ZephyrBuild::Error) { ZephyrBuild.step([RbConfig.ruby, "-e", script], 60, nil, log) }
        assert_includes error.message, "exit 3"
        assert_includes error.message, "the \\x1B]reason"
      end
      assert_operator File.size(File.join(root, "app.log")), :>, 100_000
    end
  end
end
