# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative "board_run"
require_relative "tool_run"

# The serial console: opened read-write without becoming the controlling
# terminal (opening asserts DTR), then set raw at BAUD by stty. A write
# that cannot finish within write_seconds raises IOError.
class SerialConsole
  BAUD = "115200"
  READ_BYTES = 4096
  WRITE_SECONDS = 2

  # tool: what runs stty, ToolRun's run or a caller's own over it.
  def self.open(path, tool: ToolRun.method(:run))
    io = File.open(path, File::RDWR | File::NOCTTY | File::NONBLOCK)
    flag = RUBY_PLATFORM.include?("linux") ? "-F" : "-f"
    outcome = tool.call(["stty", flag, path, BAUD, "raw", "-echo", "cs8", "-cstopb", "-parenb", "clocal"], 10)
    unless outcome.ok?
      io.close
      raise BoardRun::Refusal, "stty could not set the console #{path} raw at #{BAUD} baud"
    end
    new(io)
  end

  def initialize(io, write_seconds: WRITE_SECONDS)
    @io = io
    @write_seconds = write_seconds
  end

  # Bytes that arrived within seconds, "" when none did, nil when the
  # device went away.
  def read(seconds)
    return "".b unless @io.wait_readable(seconds)

    got = @io.read_nonblock(READ_BYTES, exception: false)
    got == :wait_readable ? "".b : got
  rescue SystemCallError, IOError
    nil
  end

  def write(bytes)
    ends = ToolRun.now + @write_seconds
    rest = bytes.b
    until rest.empty?
      wrote = @io.write_nonblock(rest, exception: false)
      if wrote == :wait_writable
        left = ends - ToolRun.now
        raise IOError, "the console took no bytes for #{@write_seconds} s" unless left.positive? && @io.wait_writable(left)
      else
        rest = rest.byteslice(wrote..)
      end
    end
  end

  # Closing a console that went away has nothing left to report.
  def close
    @io.close
  rescue SystemCallError, IOError
    nil
  end
end
