# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# One run of a host tool a board runner calls (probe-rs, stty): from an
# argument vector, never a shell, with stdin closed, under a deadline, and
# with its output kept up to a bound. A tool still running at its deadline
# gets SIGTERM, then SIGKILL after a grace period, sent to its process
# group; so does one still running when the caller is interrupted. run
# returns only after the process has exited and been reaped, so a caller
# that has its outcome knows the tool is gone; a tool that outlives
# SIGKILL by GRACE raises Unreaped instead.
#
# The output is the tool's, and some of it is about the device: it is
# kept as bytes and reaches a sink only as TargetText.
module ToolRun
  OUTPUT_BYTES = 65_536 # the most of one run's output kept
  GRACE = 10            # seconds from SIGTERM to SIGKILL, and from SIGKILL to giving up
  POLL = 0.05

  # status: the exit status, or nil when the tool was stopped at its
  # deadline or ended by a signal. missing: the program could not be
  # started. output: the first OUTPUT_BYTES of stdout and stderr together.
  Outcome = Data.define(:argv, :status, :timed_out, :missing, :output, :truncated) do
    def ok? = status&.zero? || false
  end

  # A tool that SIGKILL did not end within GRACE: it may still be using
  # the device.
  class Unreaped < StandardError; end

  module_function

  def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  def run(argv, seconds)
    reader, writer = IO.pipe
    begin
      # [program, argv0] keeps a one-element argv away from the shell.
      pid = Process.spawn([argv[0], argv[0]], *argv[1..], in: File::NULL, out: writer, err: writer, pgroup: true)
    rescue SystemCallError
      return Outcome.new(argv:, status: nil, timed_out: false, missing: true, output: "".b, truncated: false)
    ensure
      writer.close
    end
    deadline = now + seconds
    output, truncated = collect(reader, deadline)
    status, timed_out = reap(pid, deadline)
    pid = nil
    Outcome.new(argv:, status:, timed_out:, missing: false, output:, truncated:)
  rescue Unreaped => e
    pid = nil # stop has already given up on it
    raise Unreaped, "#{argv[0]}: #{e.message}"
  ensure
    stop(pid) if pid
    reader&.close
  end

  # The output until end of file or the deadline, kept up to OUTPUT_BYTES;
  # what comes past the bound is read and dropped, so the tool never blocks
  # on a full pipe.
  def collect(reader, deadline)
    kept = "".b
    truncated = false
    while (left = deadline - now).positive?
      next unless reader.wait_readable(left)

      chunk = reader.read_nonblock(4096, exception: false)
      break if chunk.nil?
      next if chunk == :wait_readable

      room = OUTPUT_BYTES - kept.bytesize
      kept << chunk.byteslice(0, room) if room.positive?
      truncated ||= chunk.bytesize > room
    end
    [kept, truncated]
  end

  # The exit status once the process has exited, stopping it at the
  # deadline; an exit by the deadline, looked for once more as it passes,
  # is no timeout. [status or nil, whether the deadline stopped it].
  def reap(pid, deadline)
    loop do
      _, status = Process.wait2(pid, Process::WNOHANG)
      return [status.exitstatus, false] if status
      break if now >= deadline

      sleep POLL
    end
    stop(pid)
    [nil, true]
  end

  # SIGTERM to the group, then SIGKILL after GRACE; returns once the
  # process is reaped.
  def stop(pid)
    signal(pid, "TERM")
    return if exited?(pid, now + GRACE)

    signal(pid, "KILL")
    raise Unreaped, "process #{pid} did not exit within #{GRACE} s of SIGKILL" unless exited?(pid, now + GRACE)
  end

  def exited?(pid, limit)
    loop do
      return true if Process.wait2(pid, Process::WNOHANG)
      return false if now >= limit

      sleep POLL
    end
  rescue Errno::ECHILD
    true
  end

  def signal(pid, name)
    Process.kill(name, -pid)
  rescue Errno::ESRCH
    nil
  end
end
