# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Runs one firmware ELF on a QEMU machine, mps3-an547 unless --machine
# names another, and reports what it did.
#
#   ruby qemu_run.rb [--qemu PROGRAM] [--machine NAME] [--timeout SECONDS]
#                    [--log FILE] [--expect-status N] ELF
#
# The firmware writes to the first serial port or through semihosting,
# which QEMU connects to this program's pipe, and ends the run through
# semihosting's exit call with its status.  The guest's output is untrusted text: it reaches this
# program's standard output and the log only through escape, which passes
# printable ASCII but the backslash, tab and newline, and writes every other
# byte as \xNN.
#
# The exit status is the guest's own, 0 to 255, when it ended itself.  When
# QEMU ends otherwise, or the deadline passes first, this program says which
# on standard error and exits with 125 (QEMU failed or was ended by a
# signal) or 124 (timed out, after killing QEMU), so neither is ever
# reported as a result of the guest.  QEMU that cannot start (no such ELF,
# no such machine) exits 1, as a guest may, so a test names the status it
# expects, 0 for success: with --expect-status N this program exits 0 when
# the run ended with N and 1 otherwise.  QEMU ignores SIGALRM, so the deadline
# is this program's: SIGTERM at the deadline, SIGKILL ten seconds later.

require "optparse"

module QemuRun
  TIMED_OUT = 124
  NOT_ENDED_BY_GUEST = 125
  GRACE = 10

  module_function

  def escape(bytes)
    bytes.each_byte.map do |b|
      if b == 0x09 || b == 0x0a || (b >= 0x20 && b <= 0x7e && b != 0x5c)
        b.chr
      else
        format("\\x%02X", b)
      end
    end.join
  end

  def command(qemu, elf, machine: "mps3-an547")
    [qemu, "-machine", machine, "-nographic", "-monitor", "none",
     "-serial", "stdio", "-semihosting-config", "enable=on,target=native",
     "-kernel", elf]
  end

  # Runs QEMU with its output on a pipe, relaying each chunk through escape
  # to out and log as it arrives.  Returns the status of QEMU, or nil when
  # the deadline passed and QEMU was killed.
  def run(argv, timeout, out, log)
    reader, writer = IO.pipe
    pid = Process.spawn(*argv, in: File::NULL, out: writer, err: writer,
                               pgroup: true)
    writer.close
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    status = nil
    begin
      status = wait(pid) unless relay(reader, deadline, out, log)
    ensure
      reader.close
      stop(pid) if status.nil?
    end
    status
  end

  def relay(reader, deadline, out, log)
    loop do
      left = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
      return true if left <= 0
      next unless reader.wait_readable(left)

      chunk = reader.read_nonblock(4096, exception: false)
      return false if chunk.nil?
      next if chunk == :wait_readable

      text = escape(chunk)
      out.write(text)
      log&.write(text)
    end
  end

  # QEMU has closed its output; it exits next, so the wait is short.
  def wait(pid)
    _, status = Process.wait2(pid)
    status
  end

  def stop(pid)
    Process.kill("TERM", -pid)
    GRACE.times do
      return if Process.wait(pid, Process::WNOHANG)

      sleep 1
    end
    Process.kill("KILL", -pid)
    Process.wait(pid)
  rescue Errno::ESRCH, Errno::ECHILD
    nil
  end

  def main(args)
    qemu = "qemu-system-arm"
    machine = "mps3-an547"
    timeout = 60
    log_path = nil
    expected = nil
    OptionParser.new do |o|
      o.banner = "usage: qemu_run.rb [--qemu PROGRAM] [--machine NAME] " \
                 "[--timeout SECONDS] [--log FILE] [--expect-status N] ELF"
      o.on("--qemu PROGRAM") { |v| qemu = v }
      o.on("--machine NAME") { |v| machine = v }
      o.on("--timeout SECONDS", Integer) { |v| timeout = v }
      o.on("--log FILE") { |v| log_path = v }
      o.on("--expect-status N", Integer) { |v| expected = v }
    end.parse!(args)
    abort("qemu_run.rb: name one ELF") unless args.size == 1
    abort("qemu_run.rb: the timeout must be positive") unless timeout.positive?

    log = log_path && File.open(log_path, "w")
    status = run(command(qemu, args[0], machine:), timeout, $stdout, log)
    log&.close
    code = report(status, timeout)
    return code if expected.nil?
    return 0 if code == expected

    warn("qemu_run.rb: expected status #{expected}, got #{code}")
    1
  end

  def report(status, timeout)
    if status.nil?
      warn("qemu_run.rb: timed out after #{timeout} s; QEMU killed")
      TIMED_OUT
    elsif status.exited?
      status.exitstatus
    else
      warn("qemu_run.rb: QEMU ended by signal #{status.termsig}")
      NOT_ENDED_BY_GUEST
    end
  end
end

exit(QemuRun.main(ARGV)) if $PROGRAM_NAME == __FILE__
