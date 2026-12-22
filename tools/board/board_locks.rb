# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require "etc"
require "fileutils"
require_relative "board_run"

# The locks a command holds on the devices it touches, one per device, from
# before its first operation until it and every process it started have
# exited. A lock is flock(2) on a file named after the device in one
# directory of the user's, so a second command that names the device,
# through whichever configuration, meets the same lock. The files are given
# to each process the command starts: a lock lasts until the last of them
# is closed, so a process that outlives a killed command still holds it.
#
# A lock file's content is the mark of a command that has begun to touch
# the device: begin writes it, and finish clears it once the command's
# report is written. A command killed between the two leaves it for the
# next holder of the lock to find.
module BoardLocks
  # From the user's account, not the environment, so every command agrees.
  DIR = File.join(Etc.getpwuid.dir, ".smlm-board")
  NAME = /\A[a-z]{1,16}-[0-9A-Za-z]{1,64}\z/

  module_function

  BEGUN = "begun\n"

  # Yields the open lock files of the named devices, in their order, or
  # refuses when another command holds one.
  def hold(devices, dir: DIR)
    FileUtils.mkdir_p(dir, mode: 0o700)
    files = []
    devices.each do |device|
      raise ArgumentError, "a lock named #{device.inspect}" unless device.match?(NAME)

      files << open(File.join(dir, device))
      raise BoardRun::Refusal, "another command holds the lock on #{device}" unless files.last.flock(File::LOCK_EX | File::LOCK_NB)
    end
    yield files
  ensure
    files&.each(&:close)
  end

  def open(path)
    File.open(path, File::RDWR | File::CREAT | File::NOFOLLOW, 0o600)
  rescue SystemCallError => e
    raise BoardRun::Refusal, "the lock file #{path} could not be opened: #{e.message}"
  end
  private_class_method :open

  def begun?(file) = !file.size.zero?

  def begin(file)
    file.pwrite(BEGUN, 0)
    file.fsync
  end

  def finish(file) = file.truncate(0)
end
