require_relative "site_visits/window"
require_relative "../../records/suppression"

module Loba
  module Internal
    class Run
      class Visits
        # The run's visits to one call site: neither the site's (a site is the
        # same in every run) nor the run's alone. Numbers and times the site's
        # records, remembers where they go, caps them through its own Window,
        # and writes the record counting any visits it skipped.
        class SiteVisits
          # @param site [Site] the call site
          def initialize(site)
            @site = site
            @destination = nil
            @site_seq = 0
            @last_mono_time = nil
            @window = nil
          end

          # Handles one call at the site. If the call ends a window that
          # reached its limit, first writes a record counting the calls it
          # skipped, possibly 0. Then counts the call against the cap and,
          # unless it's skipped, numbers it.
          #
          # @param now [Float] a monotonic clock reading
          # @param destination [Destination, nil] where the site's records go;
          #   +nil+ keeps the last destination given
          # @yieldreturn [Integer] the +seq+ for a record counting skipped calls;
          #   asked for only when one is written
          # @return [Hash{Symbol => Integer, Float, Hash, nil}, :suppressed]
          #   +:suppressed+ if the call is skipped; otherwise:
          #   * +:site_seq+ [Integer] - the call's order among the site's records
          #   * +:since_prev_at_site+ [Float, nil] - seconds since the site's previous numbered
          #     record (a record counting skipped calls doesn't count), or +nil+
          #     for its first
          #   * +:site_limit+ [Hash{Symbol => Integer}] - the window's limit,
          #     +{calls:, seconds:}+, present only when the call is the last its
          #     window lets through; later calls in the window are skipped and
          #     counted
          def note(now:, destination:, &)
            remember_destination(destination)
            roll(now:, &)
            window.count_call
            return :suppressed if window.skipping?

            advance(now)
          end

          # Writes a record counting the calls the open window has skipped,
          # possibly 0, if it reached its limit; for when the process exits.
          #
          # @yieldreturn (see #note)
          # @return [void]
          def flush(&)
            write_suppression(&)
          end

        private

          attr_reader :site, :destination, :window

          def remember_destination(destination)
            return unless destination

            @destination = destination
          end

          def roll(now:, &)
            @window ||= Window.new(started_at: now)
            return unless window.over?(now:)

            write_suppression(&)
            @window = Window.new(started_at: now)
          end

          def advance(now)
            @site_seq += 1
            { site_seq: @site_seq, since_prev_at_site: advance_diff(now), **cap_fields }
          end

          def cap_fields
            if window.at_cap?
              { site_limit: Window::LIMIT }
            else
              {}
            end
          end

          # Skipped calls take no site_seq, so @site_seq is still the number of
          # the record that reached the window's limit.
          def write_suppression
            return unless window.reached_limit?

            fields = Records::Suppression.fields(
              site:, suppressed_count: window.skipped, after_site_seq: @site_seq, seq: yield
            )
            destination.write(fields)
          end

          def advance_diff(now)
            diff = if @last_mono_time
                     now - @last_mono_time
                   end
            @last_mono_time = now
            diff
          end
        end
      end
    end
  end
end
