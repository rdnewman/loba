# Value records: `Loba.val`

`Loba.val` records a value, along with the class, method, file, and line it was
called from, as one JSON object per line in the current run's sink.

```ruby
Loba.val :var_sym                     # a Symbol names something in the caller: a local, an instance variable, a method...
Loba.val some_value                   # anything else is recorded as given
Loba.val some_value, label: "Name"    # a label for a value that can't name itself
```

`Loba.val` is shorthand for `Loba.value`.

## Examples

Each example shows the fields that matter to it; every record also carries the
fields listed under [The record](#the-record).

### Example 1: a Symbol as the argument

```ruby
class HelloWorld
  def hello(name)
Loba.val :name       # put Loba statements at the far left to help remember to remove them
    "Hello, #{name}!"
  end
end
HelloWorld.new.hello("Charlie")
```

```json
{"type":"val","label":"name","file":"hello_world.rb","line":3,"class_name":"HelloWorld","method_name":"hello","method_type":"instance","value_type":"String","value":"Charlie"}
```

The label comes from the Symbol. A Symbol can also name an instance variable
(`Loba.val :@total`), a method (`Loba.val :current_user`), `:self`, or a constant.

A Symbol argument is always treated as a name, never as the value to record, so
a variable that holds a Symbol has to be passed by name (`Loba.val :status`), not
directly (`Loba.val status`).

### Example 2: an expression as a Symbol

An expression a bare Symbol can't spell works when written as a String and cast:

```ruby
Loba.val "my_hash[:name]".to_sym
```

It's evaluated in the caller, and the label is the expression itself
(`"label":"my_hash[:name]"`).

### Example 3: a value given directly, without a label

```ruby
Loba.val name
```

```json
{"label":null,"value_type":"String","value":"Charlie"}
```

A value given directly can't name itself, so `label` is `null`.

### Example 4: a value given directly, with a label

```ruby
Loba.val name, label: "Name"
```

```json
{"label":"Name","value_type":"String","value":"Charlie"}
```

## Where records go

Each process run writes to its own file, named for its run id:

- inside Rails: `tmp/loba/runs/<run_id>.jsonl` under `Rails.root`
- otherwise: `.loba/runs/<run_id>.jsonl` under the directory the run started in:
  the working directory at the process's first loba call

The `LOBA_SINK` environment variable overrides that path for the whole process
(an empty `LOBA_SINK` is ignored), and the `sink:` option overrides it for one
call, with a path (a String or `Pathname`) or any IO (such as `$stdout` or a
`StringIO`). A relative path is taken from the directory the run started in, so
a later `Dir.chdir` doesn't send the rest of the run's records to another file.
If the directory can't be created or written to, records go to
`$stdout` instead.

Records hold captured values as-is, so a file loba creates is readable and
writable only by its owner (mode `0600`), as are the directories it creates
for a run's own file (`0700`). Files and directories that already exist keep
their permissions. If anything, even a symlink, is already at a run's own file
path when the run first writes there, records go to `$stdout` instead.

The first time records go to `$stdout` instead of a path, the process says so
once on `$stderr`, naming the path and why it couldn't be used:

```
loba: can't use "/app/log/trace.jsonl" (its directory isn't writable); writing records to $stdout instead; later fallbacks in this process won't be reported
```

If a record still can't be written (a full disk, a read-only file, a closed
IO), it is skipped, and the first such failure in the process is reported once
on `$stderr`. The code being traced keeps running.

A skipped record shouldn't look like code that never ran, so the next record
that is written to the same sink notes what was missed, in `failed_writes`:

```json
{"seq":4,"type":"ts","failed_writes":{"count":2,"first_seq":2,"last_seq":3,"error":"Errno::EACCES: Permission denied @ rb_sysopen - /app/log/trace.jsonl"},"label":"after recovery"}
```

That record starts on a new line, so a write that failed partway can't run
into it. Before it, the file has a blank line where the failed writes left
nothing, or a partial line that isn't valid JSON where one left part of a line.
`jq` stops at a line it can't parse; `jq -R 'fromjson?'` skips both.

If no later record reaches that sink, the process reports the loss when it
exits instead (by any means but `exit!`, `exec`, or `kill -9`), on `$stderr`:

```text
loba: 2 records couldn't be written to "/app/log/trace.jsonl" (first error: Errno::EACCES: Permission denied @ rb_sysopen - /app/log/trace.jsonl)
```

All three messages are printed with `Kernel#warn`, so `ruby -W0` or
`$VERBOSE = nil` silences them. Records still note what was missed in
`failed_writes`, but a loss that only the exit report would have shown goes
unreported.

Inside Rails, the default is used only once the app has booted (`Rails.root` is
set); before that, records go under the directory the run started in.

A forked child process, such as a Puma or Unicorn worker, starts its own run and
file.

## The record

Fields come in this order on every line: what and where first, then what
describes the value, then the value (the one field with no size limit), then
bookkeeping that repeats from line to line.

| Field | Meaning |
|---|---|
| `seq` | Order of this record among all records in the run: the order calls reached loba. Lines can be out of `seq` order when one loba call runs inside another (a Symbol naming a method that calls loba, say) or calls run in several threads; sort by `seq` to read them in call order. |
| `type` | `"val"` |
| `failed_writes` | Present only when earlier records to this sink couldn't be written: their `count`, the `seq` of the first and last of them (`first_seq`, `last_seq`), and the first `error` (see [Where records go](#where-records-go)) |
| `label` | The given or inferred label, or `null` |
| `file`, `line` | Where `Loba.val` was called; `file` is the path Ruby loaded that file by, usually absolute inside an app |
| `class_name` | The caller's class, or the class or module itself inside one of its class methods or its `class << self` body; `"<anonymous class>"` for an unnamed one |
| `method_name` | The caller's method; outside any method, Ruby's name for the frame, as a backtrace shows it, such as `"<main>"` (a script's top level), `"singleton class"` (a `class << self` body), `"<top (required)>"` (a required file's, or irb's), `"<class:Foo>"`, `"<module:Foo>"` |
| `method_type` | `"instance"` or `"class"` |
| `site_seq` | Order of this record among records from the same call site (file and line) |
| `since_prev_at_site` | Seconds since the previous record from the same call site, exactly the difference between their `mono_time` values; `null` for the first. A record counting skipped calls doesn't count as a previous record. |
| `site_limit` | Present only on a call site's last record before its limit: the limit itself, `{"calls": 500, "seconds": 60}`, meaning any later calls from that site in the same minute are skipped and counted (see [Limits](#limits)) |
| `value_type` | The value's class name; for a subclass of String, Array, or Hash, that base class's name; `null` for an anonymous class |
| `rendered` | Present only when some part of the value is recorded as text instead of as itself: one `{"path", "as"}` per part, where `as` says why (see below). The text can look exactly like a real String; this says which parts aren't |
| `cut` | Present only when some part of the value was cut short: one `{"path", "omitted", "unit"}` per part, saying how many `"chars"`, `"entries"` (Array), or `"keys"` (Hash) were left out (see [Limits](#limits)) |
| `errors` | Present only when evaluating the Symbol, or rendering any part of the value, raised: one `{"path", "message"}` per failure. Without `value`, nothing could be recorded; with it, only part couldn't (see [Errors](#errors)). A `path`, here and in `rendered`, is the part's Array indexes and Hash keys from the top; `[]` is the whole value. An entry about a Hash key itself, not the value under it, also has `"key": true` |
| `collided` | Present only when Hash keys collide, meaning two keys JSON writes as the same text (`1` and `"1"`, `:a` and `"a"`). A JSON reader would keep only one pair, so `value` keeps the first, and this lists every colliding pair: one `{"path", "key", "kept", "dropped"}` per shared key, with `kept` the pair in `value` and `dropped` the others, each as `[key, value]` `#inspect` text, which shows why they collided (see below) |
| `value` | The value, as JSON (see below) |
| `wall_time` | Seconds since the epoch, when recorded |
| `mono_time` | A monotonic clock reading, unaffected by system clock changes |
| `run_id` | This process run, e.g. `20260926T210626Z-894825-b10f3e7a` |
| `schema` | Record format version, currently `1` |

Strings, numbers, `true`, `false`, `nil`, Arrays, and Hashes are recorded as
JSON, including inside each other; Symbols are recorded as JSON strings, and
Hash keys always become JSON strings. Anything else is rendered as text with
`#inspect` (or `#to_s`, with `inspect: false`), and `rendered` names it with
`as` `"inspect"` (or `"to_s"`). A key that is an Array or Hash is rendered
whole the same way, since JSON can hold a key only as text.

JSON can't hold some values exactly, so these are recorded as text too, and
named in `rendered`:

- A String that isn't text (binary data, or invalid UTF-8) is recorded as its
  `#inspect` text, e.g. `"\"\\xFF\\xFE\""`, with `as` `"not_utf8"`. A String in
  another encoding that converts to UTF-8 is recorded converted.
- A Symbol that isn't text (binary data, or bytes with no UTF-8 form in its
  encoding) is recorded the same way, e.g. `":\"k\\xFF\""`, with `as`
  `"not_utf8"`, as a Hash key too.
- `NaN` and `Infinity` are recorded as `"NaN"`, `"Infinity"`, and `"-Infinity"`,
  with `as` `"non_finite"`.
- A container nested more than 5 levels deep is rendered whole as text, with
  `as` `"too_deep"` (see [Limits](#limits)).

For example, `Loba.val :order` where `order` is
`{total: Float::NAN, note: "NaN", items: [1, Point.new(2)]}`:

```json
{"label":"order","value_type":"Hash","rendered":[{"path":["total"],"as":"non_finite"},{"path":["items",1],"as":"inspect"}],"value":{"total":"NaN","note":"NaN","items":[1,"#<struct Point x=2>"]}}
```

`"total"` and `"note"` look the same in `value`; `rendered` says only `"total"`
was a `NaN`.

Two keys that JSON writes as the same text would leave a duplicate key, and a
JSON reader keeps only one, so a pair would vanish without a trace. The first
pair stays in `value`, and `collided` lists it as `kept` and the others as
`dropped`, all as `#inspect` text, even with `inspect: false`, so a Symbol key
and a String key stay apart.
`Loba.val({id: 1, "id" => 2})` gives:

```json
{"value_type":"Hash","collided":[{"path":[],"key":"id","kept":[":id","1"],"dropped":[["\"id\"","2"]]}],"value":{"id":1}}
```

Nothing inside a pair left out of `value` appears in `rendered` or `errors`,
since it has no place in `value` to point to.

## Options

| Option | Default | Effect |
|---|---|---|
| `label:` | inferred from a Symbol | A label for the record. A String or Symbol; anything else gives no label. Converted to UTF-8; bytes that aren't valid UTF-8 become `�` (U+FFFD). |
| `inspect:` | `true` | For a value with no JSON form, `true` renders it with `#inspect`, `false` with `#to_s`. JSON-native values are unaffected. |
| `log:` | `false`, or `true` if `logger:` is given | `true` also writes the record to `Rails.logger` (or `logger:`). `false` never logs, even if `logger:` is given. |
| `logger:` | none | A `Logger` to also write the record to. When the call would log, anything other than a `Logger` raises `Loba::InvalidLoggerOptionError` (not with `log: false`, and not in production, where nothing is written). |
| `sink:` | this run's file | A path (String or `Pathname`) or IO to write to instead. |

```ruby
Loba.val name, label: "Name", inspect: false
Loba.val :name, log: true
Loba.val :name, logger: Logger.new($stderr)
```

A logged record is the same JSON as the one written to the sink, at `debug`
level, except that `failed_writes` appears only in the sink. The sink is always written; logging is an addition, not a replacement.
The record counting a capped site's skipped calls (see [Limits](#limits)) is
logged too, with the logging options of that site's latest call. Outside Rails
there is no default logger, so `log: true` logs nothing unless `logger:` is
also given.

An unknown option raises Ruby's `ArgumentError` at the call.

## Limits

These limits keep records bounded in size, and in number per call site. The size
limits apply to text that can grow with runtime data; names from your code
(labels, class and method names, file paths) are written whole.

- Strings longer than 500 characters are cut to 500, followed by
  `" [+N chars]"`. Symbols, and text from `#inspect` or `#to_s`, are cut the
  same way.
- An error message, in `errors`, in `failed_writes`, or in loba's warnings on
  `$stderr`, is cut the same way; the error's class name is not. The marker is
  the only sign of that cut: `cut` lists parts of the value only.
- Arrays and Hashes keep their first 50 entries. Nothing in `value` marks the
  cut; `cut` says where, and how many were left out.
- Nesting deeper than 5 levels is rendered as text.
- Each call site writes at most 500 records a minute. Calls past that write
  nothing, and skip evaluating and serializing their value. When a site reaches
  its limit, the first call to that site after the minute, or the process exiting
  (by any means but `exit!`, `exec`, or `kill -9`), writes one record noting how many calls
  were skipped, `0` if the site stopped at exactly 500:

  ```json
  {"seq":501,"type":"val","file":"app/models/order.rb","line":55,"suppressed":true,"suppressed_count":1246,"after_site_seq":500,"wall_time":1790526416.5963955,"mono_time":1061.0,"run_id":"20260927T162656Z-1108765-4c1d93a0","schema":1}
  ```

  It has the same `seq`, `type`, and closing fields as every record and takes
  the next `seq`, but has no `site_seq`, `label`, class or method fields, or value. Skipped calls
  take no numbers, so `seq` and `site_seq` never skip. `after_site_seq` is the
  `site_seq` of the site's record that reached the limit, so it names the minute
  the count belongs to.

  The site's last record before its limit, the 500th that minute, has
  `"site_limit": {"calls": 500, "seconds": 60}`, right after `since_prev_at_site`:
  any later calls from the site that minute are skipped and counted. So even if the record counting them is never
  written, the file shows the limit was reached. A `site_limit` record with no
  count record naming its `site_seq` in `after_site_seq` means one of three
  things: the count is still pending (the site hasn't been called since, and the
  process hasn't exited), it went to another sink (a count goes where the site's
  most recent call wrote), or it was lost.

  A process that ends without running its exit handlers (`kill -9`, `exit!`, or
  `exec`) loses that last count, and so do calls made from an exit handler that
  runs after loba's (below).

  Loba writes it from an exit handler registered when loba is loaded, and exit
  handlers run last-registered first. Some test runners run the tests from an
  exit handler of their own: Minitest, test-unit, and `rspec/autorun` (not the
  `rspec` command). Load loba before the runner, for example by requiring it
  first. If loba is loaded after the runner and called before the tests start,
  calls skipped during the tests aren't counted, and records that couldn't be
  written during them aren't summarized on `$stderr`.

`cut` lists every part these cut short, by path, so a cut value can't be
mistaken for a complete one: `Loba.val :order` with 53 items gives
`"cut":[{"path":["items"],"omitted":3,"unit":"entries"}]`, and `value` holds
the first 50.

The time to make a record isn't always bounded: text from `#inspect` or `#to_s`
is built in full before it's cut, and a value that repeats the same large part
many times is walked once per repeat.

## Errors

A Symbol that names nothing, isn't valid Ruby, or names a method that raises,
doesn't break the code being traced. The record keeps its call-site fields and label and records
the error in `errors` instead of a value. A `path` of `[]` means the whole
value:

```json
{"label":"usr","errors":[{"path":[],"message":"NameError: undefined local variable or method 'usr' for main"}]}
```

The same happens when the value can't be rendered as text: its `#inspect` (or
`#to_s`, with `inspect: false`) raises or returns something other than a String,
or it has none, like a `BasicObject`.
There is no fallback from one to the other.

```json
{"label":"invoice","errors":[{"path":[],"message":"NoMethodError: undefined method 'name' for nil"}]}
```

When only part of an Array or Hash can't be rendered, the rest is kept. Each
part that couldn't be is recorded as `"(unrenderable)"`, and has its own entry
in `errors`, whose `path` gives its position: Array indexes and Hash keys, from
the outside in.

```json
{"label":"items","value_type":"Array","errors":[{"path":[0],"message":"NoMethodError: undefined method 'inspect' for an instance of BasicObject"},{"path":[2],"message":"ArgumentError: boom"}],"value":["(unrenderable)",1,"(unrenderable)"]}
```

So `errors` is always the sign that something couldn't be rendered; a record
without it had nothing that couldn't be. (What was cut short, or lost to a
key collision, is listed in `cut` and `collided`.) Exceptions outside `StandardError`, such as
`Interrupt`, are not caught, except a `ScriptError` (such as `SyntaxError`) from
evaluating a Symbol.

Text describing the call or a failure doesn't break the traced code either. In
an error message, a class or method name, or a file path, bytes that aren't valid
UTF-8 become `�` (U+FFFD). An error whose `#message` raises is recorded with
`(unreadable message)` in place of its message.

## Environment notes

`Loba.val` does nothing in a production environment, and there is no override.
Inside Rails, that means `Rails.env.production?`; outside Rails, any of
`RACK_ENV`, `APP_ENV`, or `RAILS_ENV` set to `production`. A record is written
to a file meant to be read later, so in production it could persist secrets or
personal data indefinitely.

## Caution: what gets recorded

- A value is written as-is. Nothing is filtered or redacted, so be deliberate
  about tracing passwords, tokens, or personal data, and about who can read the
  sink.
- A Symbol argument is evaluated as code in the caller. Pass Symbols you wrote,
  never one built from outside input.
