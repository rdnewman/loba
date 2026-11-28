require "json"
require "logger"
require "stringio"

class LobaValIntegrationTestCase
  def call_val(**)
    loba_local_var = "traced value"
    _ = loba_local_var # for Ruby's -w: only Loba.value's eval reads it
    Loba.value(:loba_local_var, **)
  end

  LINE_OF_VAL_CALL = instance_method(:call_val).source_location[1] + 3
end

# One call site per caller context Loba.value has to reflect on correctly.
# Symbol arguments name locals that only Loba.value reads, through the caller's
# binding.
class LobaValCallerContexts
  def self.from_class_method(sink:)
    class_local = 7
    _ = class_local # for Ruby's -w: only Loba.value's eval reads it
    Loba.value(:class_local, sink:)
  end

  FROM_CLASS_METHOD_LINE = method(:from_class_method).source_location[1] + 3

  def with_instance_variable(sink:)
    @traced = "ivar value"
    Loba.value(:@traced, sink:)
  end

  def with_non_symbol(sink:)
    Loba.value("direct value", sink:)
  end

  def with_explicit_label(sink:)
    labeled_local = "labeled value"
    _ = labeled_local # for Ruby's -w: only Loba.value's eval reads it
    Loba.value(:labeled_local, label: "Custom label", sink:)
  end

  def with_inspect_disabled(sink:)
    @traced = "ivar value"
    Loba.value(:self, inspect: false, sink:)
  end

  def through_alias(sink:)
    Loba.val("aliased value", sink:)
  end

  def within_block(sink:)
    [1].each do |item| # rubocop:disable Lint/UnusedBlockArgument -- read via Loba.value's eval
      Loba.value(:item, sink:)
    end
  end

  WITHIN_BLOCK_LINE = instance_method(:within_block).source_location[1] + 2

  def within_lambda(sink:)
    tracer = lambda do
      lambda_local = "lambda value"
      _ = lambda_local # for Ruby's -w: only Loba.value's eval reads it
      Loba.value(:lambda_local, sink:)
    end
    tracer.call
  end

  WITHIN_LAMBDA_LINE = instance_method(:within_lambda).source_location[1] + 4

  def with_undefined_name(sink:)
    Loba.value(:undefined_name, sink:)
  end

  def with_raising_method(sink:)
    Loba.value(:raising_method, sink:)
  end

  def with_interrupting_method(sink:)
    Loba.value(:interrupting_method, sink:)
  end

  def with_binary_string(sink:)
    payload = "\xFF\xFE".b
    _ = payload # for Ruby's -w: only Loba.value's eval reads it
    Loba.value(:payload, sink:)
  end

  def with_nan(sink:)
    ratio = 0.0 / 0.0
    _ = ratio # for Ruby's -w: only Loba.value's eval reads it
    Loba.value(:ratio, sink:)
  end

  def with_basic_object(sink:)
    proxy = BasicObject.new
    _ = proxy # for Ruby's -w: only Loba.value's eval reads it
    Loba.value(:proxy, sink:)
  end

  def with_partly_unrenderable(sink:)
    items = [1, BasicObject.new, 3]
    _ = items # for Ruby's -w: only Loba.value's eval reads it
    Loba.value(:items, sink:)
  end

  def with_non_utf8_error(sink:, **)
    Loba.value(:non_utf8_raising_method, sink:, **)
  end

  def with_expression(sink:)
    greetings = { name: "Charlie" }
    _ = greetings # for Ruby's -w: only Loba.value's eval reads it
    Loba.value(:"greetings[:name]", sink:)
  end

  define_method("with_binary_name_\xFF".b) { |sink:| Loba.value(1, sink:) }

  def non_utf8_raising_method
    raise ArgumentError, "bad \xFF".b
  end

  def raising_method
    raise ArgumentError, "boom"
  end

  def interrupting_method
    raise Interrupt
  end

  # An error class whose own to_s raises.
  class UnnameableError < StandardError
    def self.to_s = raise("no name")
  end

  def with_unnameable_error(sink:)
    Loba.value(:raising_unnameable_error, sink:)
  end

  def raising_unnameable_error
    raise UnnameableError, "boom"
  end
end

class LobaValCallerContextsSubclass < LobaValCallerContexts; end

RSpec.describe Loba, ".value" do
  def written_record(sink)
    JSON.parse(sink.string, symbolize_names: true)
  end

  # Logger prefixes each line with its own severity and timestamp; the record
  # is the JSON object after that.
  def logged_record(log_output)
    JSON.parse(log_output.string[/\{.*\}/], symbolize_names: true)
  end

  # rubocop:disable-next RSpec/ExampleLength -- one call, one complete record;
  # splitting the field checks would hide that.
  it "writes a complete record reflecting the real call site", :aggregate_failures do
    stub_const("Rails", mock_rails(production: false))
    sink = StringIO.new

    LobaValIntegrationTestCase.new.call_val(sink:)

    record = written_record(sink)
    # The written line is also read raw (tail, grep, truncated output), so its
    # fields come in the same order on every line.
    expect(record.keys).to eq(
      [:seq, :type, :label, :file, :line, :class_name, :method_name, :method_type,
       :site_seq, :since_prev_at_site, :value_type, :value,
       :wall_time, :mono_time, :run_id, :schema]
    )
    expect(record[:file]).to end_with("value_spec.rb")
    expect(record[:line]).to eq(LobaValIntegrationTestCase::LINE_OF_VAL_CALL)
    expect(record[:class_name]).to eq("LobaValIntegrationTestCase")
    expect(record[:method_name]).to eq("call_val")
    expect(record[:method_type]).to eq("instance")
    expect(record[:label]).to eq("loba_local_var")
    expect(record[:value]).to eq("traced value")
    expect(record[:value_type]).to eq("String")
    expect(record[:schema]).to eq(1)
    expect(record[:type]).to eq("val")
    expect(record[:seq]).to eq(1)
    expect(record[:site_seq]).to eq(1)
    expect(record[:since_prev_at_site]).to be_nil
    expect(record[:run_id]).to eq(Loba::Internal::Run.current.id)
    expect(record[:wall_time]).to be_a(Float)
    expect(record[:mono_time]).to be_a(Float)
  end

  it "writes the record counting a capped site's skipped calls in a fixed field order" do
    sink = StringIO.new
    501.times { described_class.value("looped", sink:) }

    Loba::Internal::Run.send(:shut_down_current)

    suppression = JSON.parse(sink.string.lines.last, symbolize_names: true)
    expect(suppression.keys).to eq(
      [:seq, :type, :file, :line, :suppressed, :suppressed_count, :after_site_seq,
       :wall_time, :mono_time, :run_id, :schema]
    )
  end

  it "marks a site's last record before its cap, right after the site's numbering",
     :aggregate_failures do
    sink = StringIO.new

    500.times { described_class.value("looped", sink:) }

    last_record = JSON.parse(sink.string.lines.last, symbolize_names: true)
    expect(last_record.keys).to eq(
      [:seq, :type, :label, :file, :line, :class_name, :method_name, :method_type,
       :site_seq, :since_prev_at_site, :site_limit, :value_type, :value,
       :wall_time, :mono_time, :run_id, :schema]
    )
    expect(last_record).to include(site_seq: 500, site_limit: { calls: 500, seconds: 60 })
  end

  it "times a record exactly as the gap since its site's previous line's mono_time" do
    sink = StringIO.new
    test_case = LobaValIntegrationTestCase.new
    test_case.call_val(sink:)

    test_case.call_val(sink:)

    first, second = sink.string.lines.map { JSON.parse(_1, symbolize_names: true) }
    expect(second[:since_prev_at_site]).to eq(second[:mono_time] - first[:mono_time])
  end

  context "when capturing an instance variable by Symbol" do
    it "evaluates it on the calling instance" do
      sink = StringIO.new

      LobaValCallerContexts.new.with_instance_variable(sink:)

      expect(written_record(sink)).to include(
        label: "@traced", value: "ivar value",
        class_name: "LobaValCallerContexts", method_name: "with_instance_variable",
        method_type: "instance"
      )
    end
  end

  context "when called by its alias, Loba.val" do
    it "writes the same kind of record as Loba.value" do
      sink = StringIO.new

      LobaValCallerContexts.new.through_alias(sink:)

      expect(written_record(sink)).to include(value: "aliased value", method_name: "through_alias")
    end
  end

  context "when called without the Loba namespace" do
    it "is not available as a bare val" do
      expect { Object.new.instance_eval { val(:anything) } }
        .to raise_error(NoMethodError, /undefined method [`']val'/)
    end
  end

  context "when given an explicit label" do
    it "records that label instead of inferring one from the Symbol" do
      sink = StringIO.new

      LobaValCallerContexts.new.with_explicit_label(sink:)

      expect(written_record(sink)).to include(label: "Custom label", value: "labeled value")
    end
  end

  context "when given inspect: false" do
    it "renders a value it can't represent natively with #to_s instead of #inspect" do
      sink = StringIO.new
      caller_contexts = LobaValCallerContexts.new

      caller_contexts.with_inspect_disabled(sink:)

      expect(written_record(sink)).to include(label: "self", value: caller_contexts.to_s)
    end
  end

  context "when given a non-Symbol value" do
    it "records the value as-is, with no label" do
      sink = StringIO.new

      LobaValCallerContexts.new.with_non_symbol(sink:)

      expect(written_record(sink)).to include(
        label: nil, value: "direct value", method_name: "with_non_symbol"
      )
    end
  end

  context "when given an expression as a Symbol" do
    it "evaluates it in the caller, labeled with the expression itself" do
      sink = StringIO.new

      LobaValCallerContexts.new.with_expression(sink:)

      expect(written_record(sink)).to include(label: "greetings[:name]", value: "Charlie")
    end
  end

  context "when called inside a block within a method" do
    it "reads the block's own locals and reports the enclosing method" do
      sink = StringIO.new

      LobaValCallerContexts.new.within_block(sink:)

      expect(written_record(sink)).to include(
        label: "item", value: 1, method_name: "within_block",
        line: LobaValCallerContexts::WITHIN_BLOCK_LINE
      )
    end
  end

  context "when called inside a lambda within a method" do
    it "reads the lambda's own locals and reports the enclosing method" do
      sink = StringIO.new

      LobaValCallerContexts.new.within_lambda(sink:)

      expect(written_record(sink)).to include(
        label: "lambda_local", value: "lambda value", method_name: "within_lambda",
        line: LobaValCallerContexts::WITHIN_LAMBDA_LINE
      )
    end
  end

  context "when called from a class method" do
    it "reports the class itself and a :class method type" do
      sink = StringIO.new

      LobaValCallerContexts.from_class_method(sink:)

      expect(written_record(sink)).to include(
        class_name: "LobaValCallerContexts", method_name: "from_class_method",
        method_type: "class", value: 7, line: LobaValCallerContexts::FROM_CLASS_METHOD_LINE
      )
    end
  end

  context "when called from an inherited method on a subclass" do
    it "reports the subclass, not the class that defined the method" do
      sink = StringIO.new

      LobaValCallerContextsSubclass.new.with_non_symbol(sink:)

      expect(written_record(sink)).to include(class_name: "LobaValCallerContextsSubclass")
    end
  end

  context "when called from an instance of an anonymous class" do
    it "reports a placeholder class name" do
      sink = StringIO.new

      Class.new(LobaValCallerContexts).new.with_non_symbol(sink:)

      expect(written_record(sink)).to include(class_name: "<anonymous class>")
    end
  end

  # One call writes to the sink and mirrors to the logger: both, not either.
  context "when mirroring to a logger", :aggregate_failures do
    it "writes the same record to the sink and to the given logger" do
      sink = StringIO.new
      log_output = StringIO.new

      LobaValIntegrationTestCase.new.call_val(sink:, logger: Logger.new(log_output))

      expect(written_record(sink)).to include(value: "traced value")
      expect(logged_record(log_output)).to eq(written_record(sink))
    end

    # Otherwise a log reader would see a capped loop's records stop, as if the
    # loop had ended.
    it "also logs the record counting a capped site's skipped calls" do
      sink = StringIO.new
      log_output = StringIO.new
      logger = Logger.new(log_output)
      501.times { described_class.value("looped", sink:, logger:) }

      Loba::Internal::Run.send(:shut_down_current)

      last_logged = JSON.parse(log_output.string.lines.last[/\{.*\}/], symbolize_names: true)
      expect(last_logged).to include(suppressed: true, suppressed_count: 1)
    end

    it "writes to the sink and to Rails.logger when log: true inside Rails" do
      sink = StringIO.new
      rails_log_output = StringIO.new
      stub_const("Rails", mock_rails(logger: Logger.new(rails_log_output)))

      LobaValIntegrationTestCase.new.call_val(sink:, log: true)

      expect(written_record(sink)).to include(value: "traced value")
      expect(logged_record(rails_log_output)).to eq(written_record(sink))
    end

    it "writes only to the sink by default, even inside Rails" do
      sink = StringIO.new
      rails_log_output = StringIO.new
      stub_const("Rails", mock_rails(logger: Logger.new(rails_log_output)))

      LobaValIntegrationTestCase.new.call_val(sink:)

      expect(written_record(sink)).to include(value: "traced value")
      expect(rails_log_output.string).to be_empty
    end
  end

  # Run refuses the path and Sink falls back; the promise is the two together.
  context "when a symlink was planted at the run's own file" do
    it "leaves the link's target alone, and sends the record to stdout", :aggregate_failures do
      hide_const("Rails")
      Dir.mktmpdir do |dir|
        target = File.join(dir, "target")
        File.write(target, "someone else's file\n")

        output = output_with_symlink_at_run_file(target) { described_class.value("traced") }

        expect(File.read(target)).to eq("someone else's file\n")
        expect(JSON.parse(output[:stdout], symbolize_names: true)).to include(value: "traced")
        expect(output[:stderr]).to include("writing records to $stdout instead")
      end
    end
  end

  context "when in a production environment" do
    it "writes nothing" do
      stub_const("Rails", mock_rails(production: true))
      sink = StringIO.new

      LobaValIntegrationTestCase.new.call_val(sink:)

      expect(sink.string).to be_empty
    end
  end

  # A skipped record must not look like code that never ran.
  context "when a record can't be written" do
    it "warns instead of raising, and notes the missed record on the next one",
       :aggregate_failures do
      sink = StringIO.new
      failures = 1
      allow(sink).to receive(:write).and_wrap_original do |original, line|
        raise Errno::ENOSPC if (failures -= 1) >= 0

        original.call(line)
      end
      test_case = LobaValIntegrationTestCase.new

      expect { test_case.call_val(sink:) }.to output(/No space left on device/).to_stderr
      test_case.call_val(sink:)

      expect(written_record(sink)[:failed_writes]).to include(count: 1)
    end

    it "warns instead of raising when the sink's own #inspect raises too" do
      sink = Object.new
      def sink.write(_line) = raise(Errno::ENOSPC)
      def sink.inspect = raise("no inspect")

      expect { described_class.value("traced", sink:) }
        .to output(/No space left on device/).to_stderr
    end
  end

  # Misusing loba's own API fails loudly at the line just written.
  context "when misused" do
    it "raises for an option it doesn't take, such as production:" do
      expect { described_class.value(:total, production: true) }
        .to raise_error(ArgumentError, /unknown keyword: :production/)
    end

    it "raises when logger: is not a Logger" do
      expect { described_class.value(:total, logger: "not a logger", sink: StringIO.new) }
        .to raise_error(Loba::InvalidLoggerOptionError)
    end
  end

  # A tracing call must never break the code it traces.
  context "when evaluating a Symbol raises" do
    it "records the error in place of the value, without raising into the calling code",
       :aggregate_failures do
      sink = StringIO.new

      LobaValCallerContexts.new.with_undefined_name(sink:)

      record = written_record(sink)
      expect(record).to include(label: "undefined_name", method_name: "with_undefined_name")
      expect(record[:errors]).to contain_exactly(
        { path: [], message: start_with("NameError: ").and(include("undefined_name")) }
      )
      expect(record.keys).not_to include(:value, :value_type)
    end

    it "records a traced method's own error" do
      sink = StringIO.new

      LobaValCallerContexts.new.with_raising_method(sink:)

      expect(written_record(sink))
        .to include(errors: [{ path: [], message: "ArgumentError: boom" }])
    end

    it "records a traced error whose class's own to_s raises" do
      sink = StringIO.new

      LobaValCallerContexts.new.with_unnameable_error(sink:)

      expect(written_record(sink)).to include(
        errors: [{ path: [], message: "LobaValCallerContexts::UnnameableError: boom" }]
      )
    end

    it "lets exceptions outside StandardError, such as Interrupt, through" do
      sink = StringIO.new

      expect { LobaValCallerContexts.new.with_interrupting_method(sink:) }.to raise_error(Interrupt)
    end
  end

  # JSON text is UTF-8, and each of these once raised into the traced code while
  # writing the record's JSON line. Bytes that can't be read as UTF-8 become U+FFFD.
  context "when text describing the call or a failure isn't valid UTF-8" do
    it "records a traced method's error message" do
      sink = StringIO.new

      LobaValCallerContexts.new.with_non_utf8_error(sink:)

      expect(written_record(sink))
        .to include(errors: [{ path: [], message: "ArgumentError: bad \uFFFD" }])
    end

    it "records the calling method's name" do
      sink = StringIO.new

      LobaValCallerContexts.new.public_send("with_binary_name_\xFF".b, sink:)

      expect(written_record(sink)).to include(method_name: "with_binary_name_\uFFFD")
    end

    it "records the calling file's path" do
      sink = StringIO.new

      eval("Loba.value(1, sink:)", binding, "f\xFF.rb".b, 1) # rubocop:disable Style/EvalWithLocation -- names the file

      expect(written_record(sink)[:file]).to end_with("f\uFFFD.rb")
    end

    it "mirrors the same record to the logger", :aggregate_failures do
      sink = StringIO.new
      log_output = StringIO.new

      LobaValCallerContexts.new.with_non_utf8_error(sink:, logger: Logger.new(log_output))

      expect(logged_record(log_output))
        .to include(errors: [{ path: [], message: "ArgumentError: bad \uFFFD" }])
      expect(logged_record(log_output)).to eq(written_record(sink))
    end
  end

  # Unlike text about the call, these are the value itself, so the record says
  # they aren't what was given.
  context "when a Symbol in the value isn't text" do
    it "records a key as its #inspect text, and names it as a key", :aggregate_failures do
      sink = StringIO.new

      described_class.value({ "k\xFF".b.to_sym => 1 }, sink:)

      record = JSON.parse(sink.string)
      expect(record["value"]).to eq(":\"k\\xFF\"" => 1)
      expect(record["rendered"])
        .to eq([{ "path" => [":\"k\\xFF\""], "as" => "not_utf8", "key" => true }])
    end
  end

  # Each of these once raised while writing the record's JSON line.
  context "when the value has no exact JSON form" do
    # The text can look exactly like a real String, so the record names it.
    it "names each part recorded as text, and why, before the value", :aggregate_failures do
      sink = StringIO.new

      described_class.value({ total: Float::NAN, note: "NaN" }, sink:)

      record = written_record(sink)
      expect(record[:rendered]).to eq([{ path: ["total"], as: "non_finite" }])
      expect(record.keys.index(:rendered)).to be < record.keys.index(:value)
    end

    it "lists Hash keys that collide as JSON text, before the value", :aggregate_failures do
      sink = StringIO.new

      described_class.value({ id: 1, "id" => 2 }, sink:)

      record = written_record(sink)
      expect(record[:value]).to eq(id: 1)
      expect(record[:collided])
        .to eq([{ path: [], key: "id", kept: [":id", "1"], dropped: [["\"id\"", "2"]] }])
      expect(record.keys.index(:collided)).to be < record.keys.index(:value)
    end

    it "names each part cut short, and how much, before the value", :aggregate_failures do
      sink = StringIO.new

      described_class.value({ items: Array.new(53, 0) }, sink:)

      record = written_record(sink)
      expect(record[:cut]).to eq([{ path: ["items"], omitted: 3, unit: "entries" }])
      expect(record[:value][:items].size).to eq(50)
      expect(record.keys.index(:cut)).to be < record.keys.index(:value)
    end

    it "records binary data as its #inspect text" do
      sink = StringIO.new

      LobaValCallerContexts.new.with_binary_string(sink:)

      expect(written_record(sink)).to include(value: "\"\\xFF\\xFE\"")
    end

    it "records NaN as text" do
      sink = StringIO.new

      LobaValCallerContexts.new.with_nan(sink:)

      expect(written_record(sink)).to include(value: "NaN", value_type: "Float")
    end

    it "records an object that can't be rendered as an error" do
      sink = StringIO.new

      LobaValCallerContexts.new.with_basic_object(sink:)

      expect(written_record(sink)).to include(
        label: "proxy",
        errors: [{ path: [], message: match(/\ANoMethodError: undefined method [`']inspect'/) }]
      )
    end

    it "keeps what it can of a container and reports the part it couldn't" do
      sink = StringIO.new

      LobaValCallerContexts.new.with_partly_unrenderable(sink:)

      expect(written_record(sink)).to include(
        value: [1, "(unrenderable)", 3],
        errors: [{ path: [1], message: match(/\ANoMethodError: undefined method [`']inspect'/) }]
      )
    end
  end
end
