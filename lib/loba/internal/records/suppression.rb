require_relative "stamp"

module Loba
  module Internal
    module Records
      # Builds the fields of the record a capped call site writes to count the
      # calls it skipped.
      class Suppression
        # Builds the record's fields; shorthand for +new(...).fields+.
        #
        # @return (see #fields)
        def self.fields(...) = new(...).fields

        # @param site [Site] the call site that skipped the calls
        # @param suppressed_count [Integer] calls the site skipped
        # @param after_site_seq [Integer] the +site_seq+ of the record that
        #   reached the window's limit, naming the window the count belongs to
        # @param seq [Integer] this record's order among all the process's records
        def initialize(site:, suppressed_count:, after_site_seq:, seq:)
          @site = site
          @suppressed_count = suppressed_count
          @after_site_seq = after_site_seq
          @seq = seq
        end

        # @return [Hash{Symbol => Object}] the record's fields, in order
        def fields
          {
            seq:,
            type: site.type,
            file: site.file,
            line: site.line,
            suppressed: true,
            suppressed_count:,
            after_site_seq:,
            **Stamp.fields
          }
        end

      private

        attr_reader :site, :suppressed_count, :after_site_seq, :seq
      end
    end
  end
end
