# frozen_string_literal: true

require "open3"

module ParserLoop
  CommandResult = Data.define(:status, :stdout, :stderr, :seconds) do
    def ok? = !status.nil? && status.success?
    def timed_out? = status.nil?
    def tail(lines = 30) = (stdout + stderr).lines.last(lines).join
  end

  # Runs a command with a timeout and returns everything it printed.
  module Shell
    module_function

    def run(*cmd, chdir:, env: {}, stdin: nil, timeout: 600)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      Open3.popen3(env, *cmd, chdir:) do |input, out, err, wait|
        readers = [out, err].map { |io| Thread.new { io.read.to_s.force_encoding("UTF-8") } }
        input.write(stdin) if stdin
        input.close
        status = wait.join(timeout) ? wait.value : kill(wait.pid)
        seconds = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
        stdout, stderr = readers.map(&:value)
        stderr += "\n[killed after #{timeout}s]" if status.nil?
        CommandResult.new(status:, stdout:, stderr:, seconds: seconds.round(1))
      end
    end

    def kill(pid)
      if Gem.win_platform?
        system("taskkill", "/T", "/F", "/PID", pid.to_s, out: File::NULL, err: File::NULL)
      else
        Process.kill("TERM", pid)
      end
      nil
    rescue Errno::ESRCH
      nil
    end
  end
end
