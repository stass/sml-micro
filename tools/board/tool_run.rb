# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# One run of a host tool a board runner calls (probe-rs, stty): from an
# argument vector, never a shell, with stdin closed, under a deadline, and
# with its output kept up to a bound. A tool still running at its deadline
# gets SIGTERM, then SIGKILL after a grace period, sent to its process
# group; so does one still running when the caller is interrupted. The tool
# is its process and every process left in its group: run returns only after
# the process has been reaped and the group is empty, so a caller that has
# its outcome knows the tool is gone; a tool that outlives SIGKILL by GRACE
# raises Unreaped instead. A process that left the group cannot be stopped
# here: one that keeps the output open makes the run a timeout, and one
# that closed it too goes unseen.
#
# The output is the tool's, and some of it is about the device: it is
# kept as bytes and reaches a sink only as TargetText.
module ToolRun
  OUTPUT_BYTES = 65_536 # the most of one run's output kept
  GRACE = 10            # seconds from SIGTERM to SIGKILL, and from SIGKILL to giving up
  POLL = 0.05
  LINES = 256           # the most lines of a tool's output read, and of a line's bytes
  LINE_BYTES = 512

  # status: the exit status, or nil when the tool was stopped at its
  # deadline or ended by a signal. missing: the program could not be
  # started. output: the first OUTPUT_BYTES of stdout and stderr together.
  Outcome = Data.define(:argv, :status, :timed_out, :missing, :output, :truncated) do
    def ok? = status&.zero? || false

    def ending
      return "not started" if missing
      return "stopped at its deadline" if timed_out

      "exit #{status.inspect}"
    end
  end

  # A tool that SIGKILL did not end within GRACE: it may still be using
  # the device.
  class Unreaped < StandardError; end

  module_function

  def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  # The output's first LINES lines, newline and a trailing carriage return
  # removed, those past LINE_BYTES dropped whole.
  def lines(output)
    output.b.each_line.first(LINES)
          .map { _1.delete_suffix("\n").delete_suffix("\r") }
          .select { _1.bytesize <= LINE_BYTES }
  end

  # inherit: open files the tool keeps too, so a lock held on one lasts as
  # long as the tool even when the caller is killed. chdir: the directory
  # the tool runs in, the caller's when nil. env: the tool's
  # whole environment, the caller's when nil. copy_to: a file that takes the
  # whole output, past what is kept too.
  def run(argv, seconds, inherit: [], chdir: nil, env: nil, copy_to: nil)
    options = inherit.to_h { [_1, _1] }
    options[:chdir] = chdir if chdir
    options[:unsetenv_others] = true if env
    reader, writer = IO.pipe
    begin
      # [program, argv0] keeps a one-element argv away from the shell.
      pid = Process.spawn(env || {}, [argv[0], argv[0]], *argv[1..], in: File::NULL, out: writer, err: writer, pgroup: true, **options)
    rescue SystemCallError
      return Outcome.new(argv:, status: nil, timed_out: false, missing: true, output: "".b, truncated: false)
    ensure
      writer.close
    end
    deadline = now + seconds
    output, truncated, ended = collect(reader, deadline, copy_to)
    status, timed_out = reap(pid, deadline)
    status, timed_out = nil, true unless ended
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
  # on a full pipe. [output, whether some was dropped, whether it ended].
  def collect(reader, deadline, copy_to = nil)
    kept = "".b
    truncated = false
    ended = false
    while (left = deadline - now).positive?
      next unless reader.wait_readable(left)

      chunk = reader.read_nonblock(4096, exception: false)
      break ended = true if chunk.nil?
      next if chunk == :wait_readable

      copy_to&.write(chunk)
      room = OUTPUT_BYTES - kept.bytesize
      kept << chunk.byteslice(0, room) if room.positive?
      truncated ||= chunk.bytesize > room
    end
    [kept, truncated, ended]
  end

  # The exit status once the tool is gone, stopping it at the deadline; an
  # exit by the deadline, looked for once more as it passes, is no timeout.
  # [status or nil, whether the deadline stopped it].
  def reap(pid, deadline)
    status = nil
    loop do
      status ||= Process.wait2(pid, Process::WNOHANG)&.last
      return [status.exitstatus, false] if status && !group_alive?(pid)
      break if now >= deadline

      sleep POLL
    end
    stop(pid)
    [nil, true]
  end

  # SIGTERM to the group, then SIGKILL after GRACE; returns once the tool
  # is gone.
  def stop(pid)
    signal(pid, "TERM")
    return if gone?(pid, now + GRACE)

    signal(pid, "KILL")
    raise Unreaped, "process #{pid} did not exit within #{GRACE} s of SIGKILL" unless gone?(pid, now + GRACE)
  end

  def gone?(pid, limit)
    loop do
      return true if reaped?(pid) && !group_alive?(pid)
      return false if now >= limit

      sleep POLL
    end
  end

  def reaped?(pid)
    !Process.wait2(pid, Process::WNOHANG).nil?
  rescue Errno::ECHILD
    true
  end

  # Whether the process group holds any process; one that may not be
  # signaled is there.
  def group_alive?(pid)
    Process.kill(0, -pid)
    true
  rescue Errno::EPERM
    true
  rescue Errno::ESRCH
    false
  end

  # A group that is gone, or whose last process has exited and waits to be
  # reaped (EPERM), takes no signal and needs none.
  def signal(pid, name)
    Process.kill(name, -pid)
  rescue Errno::ESRCH, Errno::EPERM
    nil
  end
end
