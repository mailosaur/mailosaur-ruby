module Mailosaur
  module Polling
    private

    def poll_delay(header, poll_count)
      entries = header.to_s.split(',', -1).map(&:strip)
      return 1000 if entries.empty?

      entry = entries[[poll_count, entries.length - 1].min]
      entry.match?(/\A\d+\z/) ? entry.to_i : 1000
    end

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end

  private_constant :Polling
end
