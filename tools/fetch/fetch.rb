# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require "digest"
require "fileutils"
require "net/http"
require "openssl"
require "tmpdir"
require "uri"

# Fetches one pinned external input: the only step of the build that uses
# the network.  It downloads a tar archive, gzipped or xz, over HTTPS, checks the
# archive's SHA-256 against the pin before anything reads it, and unpacks
# it, without its top-level directory, into DIR.
#
#   ruby fetch.rb URL SHA256 DIR
#
# DIR's name must end in "-SHA256", so a changed pin always unpacks
# somewhere new.  DIR comes into existence only by renaming a directory
# into which a verified archive was fully unpacked, so an existing DIR is
# taken as done and nothing is downloaded.  Each run works in a temporary
# directory of its own beside DIR, removed whether the step passes or
# fails, so two runs sharing a build tree never touch each other's files;
# the one that renames second finds DIR done.  A failure is reported on
# standard error with exit 1.
#
# The bytes are untrusted until the hash matches: the download follows at
# most MAX_REDIRECTS redirects, each to HTTPS, stops past MAX_BYTES or
# DEADLINE_SECONDS, and tar reads the very bytes that were hashed, from
# the file this run still holds open.
module Fetch
  class Error < StandardError; end

  MAX_BYTES = 256 * 1024 * 1024
  XZ_MAGIC = "\xFD7zXZ\0".b
  MAX_REDIRECTS = 5
  DEADLINE_SECONDS = 600

  # Downloads url into dir unless dir exists; returns dir.
  def self.fetch(url, sha256:, into:)
    check_pin(sha256, into: into)
    return into if File.directory?(into)
    parent = File.dirname(into)
    FileUtils.mkdir_p(parent)
    Dir.mktmpdir(".fetch-", parent) do |work|
      archive = File.join(work, "archive.tar")
      File.open(archive, "w+b") do |file|
        download(parse(url), to: file)
        install(file, sha256: sha256, into: into, work: work)
      end
    end
    into
  rescue SystemCallError, SocketError => e
    raise Error, e.message
  end

  # Checks the open archive against sha256, then unpacks those same bytes
  # into dir.
  def self.install(file, sha256:, into:, work:)
    file.rewind
    actual = Digest::SHA256.new.update(file.read).hexdigest
    unless actual == sha256.downcase
      raise Error, "the archive's SHA-256 is #{actual}, but the pin is #{sha256}"
    end
    file.rewind
    form = compression(file)
    staging = File.join(work, "unpack")
    Dir.mkdir(staging)
    unless system("tar", "-x", form, "-f", "-", "-C", staging, "--strip-components=1", in: file)
      raise Error, "tar could not unpack the archive"
    end
    rename(staging, into)
  end

  # tar's option for the archive's compression, by its first bytes: not every
  # tar finds it out by itself on a pipe.
  def self.compression(file)
    file.read(XZ_MAGIC.bytesize) == XZ_MAGIC ? "-J" : "-z"
  ensure
    file.rewind
  end

  # The pin is checked before any network access, and DIR must be named
  # after it.
  def self.check_pin(sha256, into:)
    raise Error, "the pin #{sha256.inspect} is not a SHA-256 in hex" unless sha256.match?(/\A\h{64}\z/)
    return if File.basename(into).end_with?("-#{sha256.downcase}")
    raise Error, "#{into}: the directory's name must end in -#{sha256.downcase}"
  end

  # The redirect's target, or an Error past the limit.  The server's own
  # text (a malformed location, its reason phrase) is never repeated in a
  # diagnostic: only the status code, which Net::HTTP parsed as three
  # digits, and URIs that URI parsed, which hold no control bytes.
  def self.redirect(uri, response, hops)
    raise Error, "#{uri}: more than #{MAX_REDIRECTS} redirects" if hops >= MAX_REDIRECTS
    location = response["location"] or raise Error, "#{uri}: a redirect without a location"
    https(uri.merge(location))
  rescue URI::Error
    raise Error, "#{uri}: a redirect to a malformed location"
  end

  # Writes the chunks to file, refusing more than MAX_BYTES in all.
  def self.save(chunks, to:)
    chunks.each do |chunk|
      raise Error, "the archive is larger than #{MAX_BYTES} bytes" if to.pos + chunk.bytesize > MAX_BYTES
      to.write(chunk)
    end
  end

  def self.parse(url)
    https(URI(url))
  rescue URI::Error
    raise Error, "#{url.inspect} is not a URL"
  end
  private_class_method :parse

  def self.https(uri)
    raise Error, "#{uri}: not HTTPS" unless uri.is_a?(URI::HTTPS)
    uri
  end
  private_class_method :https

  # Follows redirects, each response closed before the next request, then
  # streams the one successful response into to.  One deadline bounds the
  # whole download; each read's timeout is what remains of it, and no
  # request is retried.
  def self.download(uri, to:)
    deadline = clock + DEADLINE_SECONDS
    saved = false
    (0..).each do |hops|
      get(uri, deadline: deadline) do |response|
        case response
        in Net::HTTPRedirection then uri = redirect(uri, response, hops)
        in Net::HTTPSuccess
          save(timed(response, uri: uri, deadline: deadline), to: to)
          saved = true
        else raise Error, "#{uri}: HTTP status #{response.code}"
        end
      end
      return if saved
    end
  end
  private_class_method :download

  def self.get(uri, deadline:, &)
    remaining = [deadline - clock, 1].max
    Net::HTTP.start(uri.hostname, uri.port, use_ssl: true, max_retries: 0,
                    open_timeout: remaining, read_timeout: remaining) do |http|
      http.request_get(uri, "Accept-Encoding" => "identity", &)
    end
  rescue Net::HTTPBadResponse
    raise Error, "#{uri}: a malformed response"
  rescue SystemCallError, IOError, SocketError, Timeout::Error,
         OpenSSL::SSL::SSLError => e
    raise Error, "#{uri}: #{e.message}"
  end
  private_class_method :get

  # The response's body as chunks, refusing to go on past the deadline.
  def self.timed(response, uri:, deadline:)
    Enumerator.new do |chunks|
      response.read_body do |chunk|
        raise Error, "#{uri}: longer than #{DEADLINE_SECONDS} s" if clock > deadline
        chunks << chunk
      end
    end
  end
  private_class_method :timed

  # Gives the staged directory its name; of two runs that fetched the same, the
  # second keeps the first's.
  def self.rename(staging, into)
    File.rename(staging, into)
  rescue Errno::ENOTEMPTY, Errno::EEXIST
    raise unless File.directory?(into)
  end

  def self.clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  private_class_method :clock

  def self.main(argv)
    abort "usage: ruby fetch.rb URL SHA256 DIR" unless argv.size == 3
    url, sha256, dir = argv
    puts "fetch: #{url} -> #{fetch(url, sha256: sha256, into: dir)}"
  rescue Error => e
    abort "fetch: #{e.message}"
  end
end

Fetch.main(ARGV) if $PROGRAM_NAME == __FILE__
