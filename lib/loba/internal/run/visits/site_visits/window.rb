module Loba
  module Internal
    class Run
      class Visits
        class SiteVisits
          # One window of time at a call site: how many calls it has counted,
          # and how many it has skipped since reaching its cap. Once a window
          # skips a call, it skips every call until it's over.
          class Window
            # Calls one window may count before skipping.
            CAP = 500

            # Length of a window, in seconds.
            LENGTH = 60

            private_constant :CAP, :LENGTH

            # The limit a window enforces, as a record states it. Every capped
            # site's record shares this one Hash, so it's frozen.
            LIMIT = { calls: CAP, seconds: LENGTH }.freeze

            # @return [Integer] calls skipped in this window
            attr_reader :skipped

            # @param started_at [Float] a monotonic clock reading
            def initialize(started_at:)
              @started_at = started_at
              @count = 0
              @skipped = 0
            end

            # @param now [Float] a monotonic clock reading
            # @return [Boolean] +true+ once the window's length has passed since it started
            def over?(now:)
              now - @started_at >= LENGTH
            end

            # Counts one call against the cap, skipping it if the cap is reached.
            #
            # @return [void]
            def count_call
              @count += 1
              return unless @count > CAP

              @skipped += 1
            end

            # @return [Boolean] +true+ when the call just counted is the last the
            #   window lets through
            def at_cap?
              @count == CAP
            end

            # @return [Boolean] +true+ once the window has counted the call that
            #   reaches the cap, whether or not it has skipped any since
            def reached_limit?
              @count >= CAP
            end

            # @return [Boolean] +true+ once the window has skipped a call
            def skipping?
              skipped.positive?
            end
          end
        end
      end
    end
  end
end
