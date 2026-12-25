# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require "minitest/autorun"
require "tempfile"
require "tmpdir"
require_relative "fetch"

# The pin is checked before an archive is unpacked, a failure leaves no
# directory behind, and the bounds on what a server sends hold; none of
# these tests uses the network.  Seeded faults: an archive whose hash is
# not the pin, one redirect too many, a redirect to HTTP, and a body one
# byte past the cap are each refused.
class TestFetch < Minitest::Test
  def with_archive(form: "-z")
    Dir.mktmpdir do |root|
      top = File.join(root, "input-1.0")
      Dir.mkdir(top)
      File.write(File.join(top, "file.h"), "#define X 1\n")
      archive = File.join(root, "input.tar.gz")
      assert system("tar", "-c", form, "-f", archive, "-C", root, "input-1.0")
      work = File.join(root, "work")
      Dir.mkdir(work)
      File.open(archive, "rb") do |file|
        yield root, file, Digest::SHA256.file(archive).hexdigest, work
      end
    end
  end

  def test_verified_archive_is_unpacked_without_its_top_directory
    with_archive do |root, file, sha256, work|
      assert_equal "-z", Fetch.compression(file)
      dir = File.join(root, "input-#{sha256}")
      Fetch.install(file, sha256: sha256, into: dir, work: work)
      assert_equal "#define X 1\n", File.read(File.join(dir, "file.h"))
    end
  end

  def test_xz_archive_is_unpacked_too
    with_archive(form: "-J") do |root, file, sha256, work|
      assert_equal "-J", Fetch.compression(file)
      dir = File.join(root, "input-#{sha256}")
      Fetch.install(file, sha256: sha256, into: dir, work: work)
      assert_equal "#define X 1\n", File.read(File.join(dir, "file.h"))
    end
  end

  def test_archive_not_matching_the_pin_is_refused
    with_archive do |root, file, sha256, work|
      wrong = sha256.sub(/\A./) { |c| c == "0" ? "1" : "0" }
      dir = File.join(root, "input-#{wrong}")
      error = assert_raises(Fetch::Error) { Fetch.install(file, sha256: wrong, into: dir, work: work) }
      assert_match(/SHA-256 is #{sha256}, but the pin is #{wrong}/, error.message)
      refute File.exist?(dir)
    end
  end

  def test_pin_is_checked_before_the_network
    assert_raises(Fetch::Error) { Fetch.check_pin("abc", into: "/x/input-abc") }
    error = assert_raises(Fetch::Error) { Fetch.check_pin("0" * 64, into: "/x/input") }
    assert_match(/must end in -0{64}/, error.message)
  end

  def test_existing_directory_is_done
    Dir.mktmpdir do |root|
      dir = File.join(root, "input-#{'0' * 64}")
      Dir.mkdir(dir)
      assert_equal dir, Fetch.fetch("https://invalid.invalid/x.tar.gz", sha256: "0" * 64, into: dir)
    end
  end

  def test_url_that_is_not_https_is_refused
    Dir.mktmpdir do |root|
      dir = File.join(root, "input-#{'0' * 64}")
      error = assert_raises(Fetch::Error) { Fetch.fetch("http://example.com/x.tar.gz", sha256: "0" * 64, into: dir) }
      assert_match(/not HTTPS/, error.message)
      assert_empty Dir.children(root)
    end
  end

  def found(location)
    Net::HTTPFound.new("1.1", "302", "Found").tap { |response| response["location"] = location }
  end

  def test_redirects_are_bounded_and_stay_on_https
    from = URI("https://a.example/x")
    assert_equal URI("https://b.example/y"), Fetch.redirect(from, found("https://b.example/y"), Fetch::MAX_REDIRECTS - 1)
    assert_equal URI("https://a.example/z"), Fetch.redirect(from, found("/z"), 0)
    assert_raises(Fetch::Error) { Fetch.redirect(from, found("https://b.example/y"), Fetch::MAX_REDIRECTS) }
    assert_raises(Fetch::Error) { Fetch.redirect(from, found("http://b.example/y"), 0) }
  end

  def test_body_past_the_cap_is_refused
    chunk = "\0" * (Fetch::MAX_BYTES / 4)
    Tempfile.create("body") do |file|
      Fetch.save([chunk] * 4, to: file)
      assert_equal Fetch::MAX_BYTES, file.pos
      file.rewind
      assert_raises(Fetch::Error) { Fetch.save([chunk] * 4 + ["\0"], to: file) }
    end
  end
end
