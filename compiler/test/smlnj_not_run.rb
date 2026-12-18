# frozen_string_literal: true

# The status of make check-smlnj on a gate host without a qualifying
# SML/NJ (design 18, "Qualifying an installation" and "Tests").  Declared
# with SMLNJ_NOT_RUN on make's command line, check-smlnj compares nothing,
# prints "check-smlnj: not run: REASON" and succeeds, and make gate's
# summary names it apart from the suites that passed.  Undeclared (empty
# or blank), an SML/NJ that is not there fails check-smlnj, and the
# summary says nothing of a suite not run; under -i, where that failure
# would not stop make, the gate gives no summary and fails.  So
# check-smlnj succeeds only by comparing or by printing why it did not.
#
#   ruby smlnj_not_run.rb MAKE
#
# Run by `make check-smlnj-status`, which passes $(MAKE); the inner makes
# inherit BUILD, DUNE and RUBY from it.  Prints one line per failure and
# exits 1 if there was any.

require "open3"

module SmlnjNotRun
  REASON = "SML/NJ 2026.3 is not supported on this platform"
  ABSENT = "/nonexistent/sml"

  def self.failures(make_program)
    run = lambda do |*arguments|
      Open3.capture3(make_program, "-s", "--no-print-directory", *arguments, stdin_data: "")
    end
    found = []
    report = ->(name, out, err, status) { found << "#{name}: got #{status.exitstatus}: #{(out + err).inspect}" }

    # A gate of check-smlnj alone: the suite's line, then the summary,
    # where check-smlnj is not among the suites that passed.
    out, err, status = run.call("gate", "GATE=check-smlnj", "SMLNJ_NOT_RUN=#{REASON}", "SML=#{ABSENT}")
    declared = "check-smlnj: not run: #{REASON}\n" \
               "make gate: passed: \n" \
               "make gate: not run: check-smlnj: #{REASON}\n"
    passed = status.success? && out == declared && err.empty?
    report.call("declared", out, err, status) unless passed

    ["", " "].each do |value|
      out, err, status = run.call("check-smlnj", "SMLNJ_NOT_RUN=#{value}", "SML=#{ABSENT}")
      failed = !status.success? && err.include?("smlnj_level1: ") && !(out + err).include?("not run")
      report.call("undeclared #{value.inspect}, want a failure naming SML/NJ", out, err, status) unless failed
    end

    # help stands in for a suite: it succeeds at once.
    out, err, status = run.call("gate", "GATE=help", "SMLNJ_NOT_RUN=")
    passed = status.success? && out.end_with?("make gate: passed: help\n") &&
             !(out + err).include?("make gate: not run")
    report.call("undeclared gate summary", out, err, status) unless passed

    out, err, status = run.call("-i", "gate", "GATE=check-smlnj", "SMLNJ_NOT_RUN=", "SML=#{ABSENT}")
    refused = !status.success? && !out.include?("make gate: passed")
    report.call("gate under -i, want no summary", out, err, status) unless refused
    found
  end
end

failures = SmlnjNotRun.failures(ARGV.fetch(0))
failures.each { |failure| warn("smlnj-not-run: #{failure}") }
exit(failures.empty? ? 0 : 1)
