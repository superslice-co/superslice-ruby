<p align="center">
  <a href="https://superslice.co"><img src=".github/banner.png" alt="Superslice for Ruby" width="100%"></a>
</p>

<p align="center">
  <a href="https://github.com/superslice-co/superslice-ruby/actions/workflows/ci.yml"><img src="https://github.com/superslice-co/superslice-ruby/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <img src="https://img.shields.io/badge/Ruby-3.0%2B-121314" alt="Ruby 3.0+">
  <img src="https://img.shields.io/badge/licence-MIT-97d9c2" alt="MIT licence">
</p>

<p align="center">
  <a href="https://docs.superslice.co">Docs</a> ·
  <a href="https://docs.superslice.co/api/post-slices">API reference</a> ·
  <a href="https://app.superslice.co/keys">Get an API key</a> ·
  <a href="https://status.superslice.co">Status</a>
</p>

# Superslice for Ruby

Superslice is a slicing API for 3D print quotes: send a model and get print time, filament use and a price from the real Bambu Studio, PrusaSlicer, Creality Print, ElegooSlicer or OrcaSlicer engine.

## Install

```sh
gem install superslice
```

Or in your Gemfile: `gem "superslice"`. Needs Ruby 3.0 or newer. No runtime dependencies.

## Quickstart

```ruby
require "superslice"

client = Superslice::Client.new(api_key: ENV["SUPERSLICE_API_KEY"])

slice = client.slices.create(
  { slicer: "bambu-studio",
    printer: "Bambu Lab A1 0.4 nozzle",
    process: "0.20mm Standard @BBL A1",
    filament: "Bambu PLA Basic @BBL A1",
    plate_type: "Textured PEI Plate",
    metadata: { order_id: "1042" } },
  file: "cube.stl"
)

slice = client.slices.wait(slice[:id])

if slice[:status] == "succeeded"
  puts slice[:result][:print_time_s]
  puts slice[:result][:filament_g]
  puts slice[:price][:total_minor] if slice[:price]
else
  puts slice[:error][:code]
end
```

Every response is a plain Hash with symbol keys, exactly as the API returns it (see the [API reference](https://docs.superslice.co/api/post-slices) for the shapes). Fields the library does not know about are kept, so new API fields never break parsing. Money is an integer in `price[:total_minor]`.

To slice a model you already uploaded, or one at a URL, send JSON instead of a file:

```ruby
client.slices.create({ slicer: "prusa-slicer", printer: "...", process: "...", filament: "...",
                       model: { id: "mdl_..." } })
client.slices.create({ slicer: "prusa-slicer", printer: "...", process: "...", filament: "...",
                       model: { source_url: "https://example.com/part.stl" } })
```

`file:` takes a path, a `Pathname` or an IO. For an IO without a path, add `filename: "part.stl"`.

Other calls: `slices.get(id)`, `slices.list(limit:, cursor:)` (returns `{ data:, next_cursor: }`), `slices.list_all` (an Enumerator over every slice), `slices.wait(id, interval: 2, timeout: 600)`, `models.get(id)`, `models.delete(id)`.

## Catalogue lookup

Preset names come from the catalogue. Releases contain `@` and `+`; the library encodes them for you.

```ruby
release = client.engines.list[:data].find { |e| e[:slicer] == "bambu-studio" && e[:status] == "active" }[:id]
printers = client.engines.printers(release)[:data]
name = printers.first[:name]
client.engines.processes(release, name)
client.engines.filaments(release, name)
client.engines.plate_types(release, name)
```

Presets, pricing and slicer settings:

```ruby
client.presets.create("shop-pla.json", "bambu-studio")
client.presets.list
client.presets.update("pst_...", name: "Shop PLA")
client.presets.delete("pst_...")

client.pricing.get
client.pricing.set({ enabled: true, currency: "USD", minimum: "2.00", lines: [] })
client.pricing.delete

client.slicers.list
client.slicers.update("bambu-studio", mode: "pick", versions: [
  { app_version: "02.09.01.70", presets: "latest" },     # follow new preset versions
  { app_version: "02.08.00.67", presets: "02.08.00.60" } # stay on this preset version
])
```

`client.engines.list(status: "all")` also returns retired releases, with their dates and the vendor's change notes. A slice's `engine_release` also accepts a bare slicer version such as `"02.09.02.62"`.

## Idempotency

Pass an idempotency key so a repeated request returns the same slice instead of slicing twice:

```ruby
client.slices.create(params, file: "cube.stl", idempotency_key: "order-1042-line-1")
```

Use one key per quote request, such as the order id plus the line item id, or a UUID you save with the line. A second file in the same order, or a shopper who changes the file or settings, needs a new key. The same key with a different file or settings raises `ConflictError` (`idempotency_conflict`).

## Errors

Every error is a `Superslice::SupersliceError` with `status`, `code`, `title`, `errors`, `retry_after` and the raw `body`.

| Class | When |
|---|---|
| `AuthenticationError` | 401 |
| `PlanLimitError` | 402 |
| `PermissionError` | 403 |
| `NotFoundError` | 404 |
| `ConflictError` | 409 |
| `RetiredError` | 410: the slicer version named, or every version the organisation picked, has retired |
| `InvalidRequestError` | 400, 413 |
| `RateLimitError` | 429 |
| `ServerError` | 5xx |
| `ConnectionError`, `TimeoutError` | transport problems, or `slices.wait` running out of time |
| `SignatureError` | callback verification failed |

```ruby
begin
  client.slices.get("job_missing")
rescue Superslice::NotFoundError => e
  puts e.code   # "not_found"
rescue Superslice::SupersliceError => e
  puts "#{e.status} #{e.code}: #{e.title}"
end
```

A slice that fails after it was accepted is not an exception. `slices.wait` returns it with `status: "failed"` and `error: { code:, message: }`.

## Retries

On 429 the client waits `Retry-After` seconds (1 second if absent). On 5xx and network errors it waits 0.5, 1 and 2 seconds. GET, PUT, PATCH and DELETE retry freely. `POST /v1/slices` retries only when you pass `idempotency_key`, because a retry without one could slice twice. The default is 2 retries; set `max_retries:` to change it.

## Callbacks

The library calls them webhooks, so the code is in `Superslice::Webhooks`.

Verify the `Superslice-Signature` header against the raw request body, before parsing. `verify` returns the parsed event or raises `Superslice::SignatureError`.

```ruby
# Rack or Sinatra style
post "/superslice" do
  raw = request.body.read
  event = Superslice::Webhooks.verify(ENV["SUPERSLICE_SIGNING_SECRET"],
                                      request.env["HTTP_SUPERSLICE_SIGNATURE"], raw)
  if event[:event] == "slice.completed"
    puts event[:data][:result][:print_time_s]
  end
  "ok"
rescue Superslice::SignatureError
  halt 400, "invalid signature"
end
```

Timestamps more than 300 seconds from now are rejected; change it with `tolerance_seconds:`. The same event can arrive twice, so ignore `event_id` values you have seen. `client.webhooks.verify` is the same function. `Webhooks.unwrap` is an alias.

## Configuration

```ruby
Superslice::Client.new(
  api_key: "...",                           # default: ENV["SUPERSLICE_API_KEY"]; missing key raises ArgumentError
  base_url: "https://api.superslice.co",    # default
  timeout: 60,                              # seconds, per request
  max_retries: 2
)
```

## Development

```sh
bundle install
bundle exec rake test        # unit tests, local mock server
SUPERSLICE_API_KEY=... SUPERSLICE_BASE_URL=http://localhost:8080 bundle exec rake live   # live smoke test
```

## Links

- Docs: https://docs.superslice.co
- API reference: https://docs.superslice.co/api/post-slices
- Status: https://status.superslice.co
- Support: hello@superslice.co

MIT licence.
