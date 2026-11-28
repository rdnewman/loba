require "json"
require "stringio"

RSpec.describe Loba::Internal::Run::Visits::SiteVisits do
  subject(:site_visits) do
    site = Loba::Internal::Site.new(type: "val", file: "app/models/order.rb", line: 10)
    described_class.new(site)
  end

  let(:cap) { 500 }

  describe "#note" do
    it "numbers the site's first call 1, with no since_prev_at_site" do
      result = site_visits.note(now: 100.0, destination: destination_to(StringIO.new)) { 1 }

      expect(result).to eq(site_seq: 1, since_prev_at_site: nil)
    end

    it "numbers each later call in turn, with the time since the previous one" do
      destination = destination_to(StringIO.new)
      site_visits.note(now: 100.0, destination:) { 1 }

      result = site_visits.note(now: 100.25, destination:) { 1 }

      expect(result).to eq(site_seq: 2, since_prev_at_site: 0.25)
    end

    it "gives the call that reaches the cap the site's limit" do
      destination = destination_to(StringIO.new)
      (cap - 1).times { site_visits.note(now: 100.0, destination:) { 1 } }

      result = site_visits.note(now: 100.0, destination:) { 1 }

      expect(result)
        .to eq(site_seq: cap, since_prev_at_site: 0.0, site_limit: { calls: cap, seconds: 60 })
    end

    it "gives the limit as a frozen Hash, since every capped site shares it" do
      destination = destination_to(StringIO.new)
      (cap - 1).times { site_visits.note(now: 100.0, destination:) { 1 } }

      result = site_visits.note(now: 100.0, destination:) { 1 }

      expect(result[:site_limit]).to be_a(Hash).and be_frozen
    end

    it "suppresses a call past the cap, asking for no number", :aggregate_failures do
      sink = StringIO.new
      destination = destination_to(sink)
      cap.times { site_visits.note(now: 100.0, destination:) { 1 } }
      asked = false

      result = site_visits.note(now: 100.0, destination:) { asked = true }

      expect(result).to eq(:suppressed)
      expect(asked).to be(false)
      expect(sink.string).to be_empty
    end

    context "when the call ends a window that skipped calls" do
      it "first writes a record counting them, numbered on request, to the site's destination",
         :aggregate_failures do
        site_visits = described_class.new(
          Loba::Internal::Site.new(type: "ts", file: "app/models/order.rb", line: 10)
        )
        sink = StringIO.new
        destination = destination_to(sink)
        (cap + 2).times { site_visits.note(now: 100.0, destination:) { 1 } }

        result = site_visits.note(now: 160.0, destination:) { 42 }

        expect(JSON.parse(sink.string, symbolize_names: true)).to include(
          seq: 42, type: "ts", file: "app/models/order.rb", line: 10,
          suppressed: true, suppressed_count: 2, after_site_seq: cap
        )
        expect(result).to include(site_seq: cap + 1)
      end

      it "ties the record to its own window's capped record, not the first window's" do
        sink = StringIO.new
        destination = destination_to(sink)
        (cap + 1).times { site_visits.note(now: 100.0, destination:) { 1 } }
        (cap + 1).times { site_visits.note(now: 160.0, destination:) { 1 } }

        site_visits.note(now: 220.0, destination:) { 1 }

        expect(JSON.parse(sink.string.lines.last)).to include("after_site_seq" => cap * 2)
      end

      it "keeps numbering and timing from the site's last counted call" do
        sink = StringIO.new
        destination = destination_to(sink)
        (cap - 1).times { site_visits.note(now: 100.0, destination:) { 1 } }
        site_visits.note(now: 101.0, destination:) { 1 }
        site_visits.note(now: 102.0, destination:) { 1 }

        result = site_visits.note(now: 161.0, destination:) { 1 }

        expect(result).to eq(site_seq: cap + 1, since_prev_at_site: 60.0)
      end

      it "writes the record to the latest destination given, even if this call gives none" do
        first_destination = destination_to(StringIO.new)
        latest_sink = StringIO.new
        cap.times { site_visits.note(now: 100.0, destination: first_destination) { 1 } }
        site_visits.note(now: 100.0, destination: destination_to(latest_sink)) { 1 }

        site_visits.note(now: 160.0, destination: nil) { 1 }

        expect(JSON.parse(latest_sink.string)).to include("suppressed_count" => 1)
      end
    end

    context "when the call ends a window that reached its limit but skipped none" do
      it "writes a record counting 0 skipped calls, after the window's capped record" do
        sink = StringIO.new
        destination = destination_to(sink)
        cap.times { site_visits.note(now: 100.0, destination:) { 1 } }

        site_visits.note(now: 160.0, destination:) { 42 }

        expect(JSON.parse(sink.string, symbolize_names: true)).to include(
          seq: 42, suppressed: true, suppressed_count: 0, after_site_seq: cap
        )
      end
    end

    context "when the call ends a window that stayed below its limit" do
      it "writes nothing and asks for no number", :aggregate_failures do
        sink = StringIO.new
        destination = destination_to(sink)
        site_visits.note(now: 100.0, destination:) { 1 }
        asked = false

        site_visits.note(now: 160.0, destination:) { asked = true }

        expect(sink.string).to be_empty
        expect(asked).to be(false)
      end
    end

    describe "window timing" do
      it "ends the first window a minute after the site's first call, not a later one",
         :aggregate_failures do
        destination = destination_to(StringIO.new)
        site_visits.note(now: 100.0, destination:) { 1 }
        cap.times { site_visits.note(now: 150.0, destination:) { 1 } }

        still_skipping = site_visits.note(now: 159.9, destination:) { 1 }
        next_window = site_visits.note(now: 160.0, destination:) { 1 }

        expect(still_skipping).to eq(:suppressed)
        expect(next_window).to include(site_seq: cap + 1)
      end

      it "ends a window that stayed below its limit, timing the next from the call that ended it",
         :aggregate_failures do
        destination = destination_to(StringIO.new)
        site_visits.note(now: 100.0, destination:) { 1 }
        site_visits.note(now: 170.0, destination:) { 1 }
        cap.times { site_visits.note(now: 175.0, destination:) { 1 } }

        still_skipping = site_visits.note(now: 229.9, destination:) { 1 }
        next_window = site_visits.note(now: 230.0, destination:) { 1 }

        expect(still_skipping).to eq(:suppressed)
        expect(next_window).to include(site_seq: cap + 2)
      end

      it "gives the next window a fresh count after one that stayed below its limit" do
        destination = destination_to(StringIO.new)
        (cap - 1).times { site_visits.note(now: 100.0, destination:) { 1 } }
        (cap - 1).times { site_visits.note(now: 160.0, destination:) { 1 } }

        result = site_visits.note(now: 160.0, destination:) { 1 }

        expect(result).to include(site_seq: (cap * 2) - 1)
      end

      it "times the next window from the call that ended the last one", :aggregate_failures do
        destination = destination_to(StringIO.new)
        (cap + 1).times { site_visits.note(now: 100.0, destination:) { 1 } }
        site_visits.note(now: 170.0, destination:) { 1 }
        cap.times { site_visits.note(now: 175.0, destination:) { 1 } }

        still_skipping = site_visits.note(now: 229.9, destination:) { 1 }
        next_window = site_visits.note(now: 230.0, destination:) { 1 }

        expect(still_skipping).to eq(:suppressed)
        expect(next_window).to include(site_seq: (cap * 2) + 1)
      end
    end
  end

  describe "#flush" do
    it "writes a record counting the open window's skipped calls, numbered on request" do
      sink = StringIO.new
      destination = destination_to(sink)
      (cap + 1).times { site_visits.note(now: 100.0, destination:) { 1 } }

      site_visits.flush { 7 }

      expect(JSON.parse(sink.string, symbolize_names: true))
        .to include(seq: 7, type: "val", suppressed: true, suppressed_count: 1, after_site_seq: cap)
    end

    it "writes a record counting 0 skipped calls when the open window reached its limit" do
      sink = StringIO.new
      destination = destination_to(sink)
      cap.times { site_visits.note(now: 100.0, destination:) { 1 } }

      site_visits.flush { 7 }

      expect(JSON.parse(sink.string, symbolize_names: true))
        .to include(seq: 7, suppressed: true, suppressed_count: 0, after_site_seq: cap)
    end

    it "writes nothing, and asks for no number, when the open window stayed below its limit",
       :aggregate_failures do
      sink = StringIO.new
      destination = destination_to(sink)
      site_visits.note(now: 100.0, destination:) { 1 }
      asked = false

      site_visits.flush { asked = true }

      expect(sink.string).to be_empty
      expect(asked).to be(false)
    end
  end

  it "exposes only #note and #flush" do
    expect(described_class.public_instance_methods(false)).to contain_exactly(:note, :flush)
  end
end
