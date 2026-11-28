RSpec.describe Loba::Internal::Run::Visits::SiteVisits::Window do
  let(:cap) { 500 }

  describe "#count_call" do
    it "lets calls through up to the cap" do
      window = described_class.new(started_at: 100.0)

      cap.times { window.count_call }

      expect(window).not_to be_skipping
    end

    it "skips the call that crosses the cap" do
      window = described_class.new(started_at: 100.0)
      cap.times { window.count_call }

      window.count_call

      expect(window).to be_skipping
    end

    it "counts each skipped call", :aggregate_failures do
      window = described_class.new(started_at: 100.0)
      expect(window.skipped).to eq(0)

      (cap + 3).times { window.count_call }

      expect(window.skipped).to eq(3)
    end
  end

  describe "#at_cap?" do
    it "is true once the call that reaches the cap is counted", :aggregate_failures do
      window = described_class.new(started_at: 100.0)
      (cap - 1).times { window.count_call }
      expect(window).not_to be_at_cap

      window.count_call

      expect(window).to be_at_cap
    end

    it "is false once a call past the cap is counted" do
      window = described_class.new(started_at: 100.0)
      (cap + 1).times { window.count_call }

      expect(window).not_to be_at_cap
    end
  end

  describe "#reached_limit?" do
    it "is false while fewer calls than the cap have been counted" do
      window = described_class.new(started_at: 100.0)
      (cap - 1).times { window.count_call }

      expect(window.reached_limit?).to be(false)
    end

    it "is true once the call that reaches the cap is counted, with nothing skipped" do
      window = described_class.new(started_at: 100.0)
      cap.times { window.count_call }

      expect(window.reached_limit?).to be(true)
    end

    it "stays true once calls past the cap are skipped" do
      window = described_class.new(started_at: 100.0)
      (cap + 1).times { window.count_call }

      expect(window.reached_limit?).to be(true)
    end
  end

  describe "#over?" do
    it "is false until the window's length has passed since it started" do
      window = described_class.new(started_at: 100.0)

      expect(window.over?(now: 159.9)).to be(false)
    end

    it "is true from the moment the window's length has passed" do
      window = described_class.new(started_at: 100.0)

      expect(window.over?(now: 160.0)).to be(true)
    end
  end
end
