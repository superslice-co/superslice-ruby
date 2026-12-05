require "test_helper"

class ClientBasicsTest < ClientTest
  def test_missing_key_fails_at_construction
    old = ENV.delete("SUPERSLICE_API_KEY")
    assert_raises(ArgumentError) { Superslice::Client.new }
  ensure
    ENV["SUPERSLICE_API_KEY"] = old if old
  end

  def test_key_from_environment
    ENV["SUPERSLICE_API_KEY"] = "sk_env"
    c = Superslice::Client.new(base_url: @server.url)
    @server.reply(200, { data: [] })
    c.engines.list
    assert_equal "Bearer sk_env", @server.requests[0][:headers]["authorization"]
  ensure
    ENV.delete("SUPERSLICE_API_KEY")
  end

  def test_auth_and_user_agent_headers
    @server.reply(200, { data: [] })
    @client.engines.list
    h = @server.requests[0][:headers]
    assert_equal "Bearer sk_test", h["authorization"]
    assert_equal "superslice-ruby/#{Superslice::VERSION}", h["user-agent"]
  end

  def test_release_with_at_and_plus_is_url_encoded
    @server.reply(200, { data: [] })
    @client.engines.printers("bambu-studio@02.09.01.70+02.09.00.74")
    assert_equal "/v1/engines/bambu-studio%4002.09.01.70%2B02.09.00.74/printers", @server.requests[0][:path]
  end

  def test_printer_query_is_encoded
    @server.reply(200, { data: [] })
    @client.engines.processes("r@1", "Bambu Lab A1 0.4 nozzle")
    assert_equal "/v1/engines/r%401/processes?printer=Bambu%20Lab%20A1%200.4%20nozzle", @server.requests[0][:path]
  end

  def test_json_slice_create
    @server.reply(202, { id: "job_1", status: "queued" })
    s = @client.slices.create({ slicer: "bambu-studio", model: { id: "mdl_1" } })
    req = @server.requests[0]
    assert_equal "job_1", s[:id]
    assert_equal "application/json", req[:headers]["content-type"]
    assert_equal({ "slicer" => "bambu-studio", "model" => { "id" => "mdl_1" } }, JSON.parse(req[:body]))
  end

  def test_multipart_slice_create
    File.write(File.join(Dir.tmpdir, "cube-test.stl"), "solid x\nendsolid x\n")
    @server.reply(202, { id: "job_1" })
    @client.slices.create({ slicer: "prusa-slicer", printer: "P" }, file: File.join(Dir.tmpdir, "cube-test.stl"))
    req = @server.requests[0]
    assert_match %r{\Amultipart/form-data; boundary=}, req[:headers]["content-type"]
    body = req[:body]
    assert_match(/name="file"; filename="cube-test.stl"/, body)
    assert_match(/solid x/, body)
    assert_match(/name="request"\r\nContent-Type: application\/json\r\n\r\n\{"slicer":"prusa-slicer","printer":"P"\}/, body)
  end

  def test_preset_create_sends_slicer_part
    @server.reply(201, { data: [] })
    @client.presets.create(StringIO.new("{}"), "bambu-studio", filename: "p.json")
    body = @server.requests[0][:body]
    assert_match(/filename="p.json"/, body)
    assert_match(/name="slicer"\r\n\r\nbambu-studio\r\n/, body)
  end

  def test_methods_and_paths
    8.times { @server.reply(200, {}) }
    @client.models.delete("mdl_1")
    @client.pricing.set({ enabled: true })
    @client.pricing.delete
    @client.presets.update("pst_1", name: "n")
    @client.slicers.update("bambu-studio", mode: "latest")
    @client.slicers.list
    @client.slicers.update("bambu-studio", mode: "pick", versions: [{ app_version: "02.09.01.70", presets: "latest" }])
    @client.engines.list(status: "all")
    got = @server.requests.map { |r| "#{r[:method]} #{r[:path]}" }
    assert_equal ["DELETE /v1/models/mdl_1", "PUT /v1/pricing", "DELETE /v1/pricing", "PATCH /v1/presets/pst_1",
                  "PUT /v1/slicers/bambu-studio", "GET /v1/slicers", "PUT /v1/slicers/bambu-studio",
                  "GET /v1/engines?status=all"], got
    assert_equal({ "mode" => "latest" }, JSON.parse(@server.requests[4][:body]))
    assert_equal({ "mode" => "pick", "versions" => [{ "app_version" => "02.09.01.70", "presets" => "latest" }] },
                 JSON.parse(@server.requests[6][:body]))
  end

  def test_empty_204_returns_nil
    @server.reply(204, nil)
    assert_nil @client.models.delete("mdl_1")
  end

  def test_unknown_fields_are_kept
    @server.reply(200, { id: "job_1", brand_new: { x: 1 } })
    assert_equal({ x: 1 }, @client.slices.get("job_1")[:brand_new])
  end
end

class ErrorMappingTest < ClientTest
  {
    400 => Superslice::InvalidRequestError, 413 => Superslice::InvalidRequestError,
    401 => Superslice::AuthenticationError, 402 => Superslice::PlanLimitError,
    403 => Superslice::PermissionError, 404 => Superslice::NotFoundError,
    409 => Superslice::ConflictError, 410 => Superslice::RetiredError
  }.each do |status, klass|
    define_method("test_#{status}_maps_to_#{klass.name.split('::').last}") do
      @server.reply(status, { type: "t", title: "bad thing", status: status, code: "some_code",
                              errors: [{ path: "printer", message: "required" }] })
      e = assert_raises(klass) { @client.slices.get("job_1") }
      assert_kind_of Superslice::SupersliceError, e
      assert_equal status, e.status
      assert_equal "some_code", e.code
      assert_equal "bad thing", e.title
      assert_equal [{ path: "printer", message: "required" }], e.errors
      assert_equal "some_code", e.body[:code]
      assert_equal 0, @server.requests.size - 1 # no retries
    end
  end

  def test_429_error_carries_retry_after_when_retries_exhausted
    c = Superslice::Client.new(api_key: "k", base_url: @server.url, max_retries: 0)
    @server.reply(429, { status: 429, code: "rate_limited", title: "slow" }, "Retry-After" => "7")
    e = assert_raises(Superslice::RateLimitError) { c.slices.get("x") }
    assert_equal 7.0, e.retry_after
  end

  def test_500_maps_to_server_error_after_retries
    3.times { @server.reply(500, { status: 500, code: "internal_error", title: "oops" }) }
    assert_raises(Superslice::ServerError) { @client.slices.get("x") }
    assert_equal 3, @server.requests.size
    assert_equal [0.5, 1.0], @sleeps
  end

  def test_non_json_error_body
    @server.reply(502, "<html>bad gateway</html>")
    c = Superslice::Client.new(api_key: "k", base_url: @server.url, max_retries: 0)
    e = assert_raises(Superslice::ServerError) { c.slices.get("x") }
    assert_equal 502, e.status
  end

  def test_connection_error
    port = @server.port
    @server.close
    c = Superslice::Client.new(api_key: "k", base_url: "http://127.0.0.1:#{port}", max_retries: 0)
    assert_raises(Superslice::ConnectionError) { c.slices.get("x") }
  end

  def test_timeout_error
    srv = TCPServer.new("127.0.0.1", 0)
    c = Superslice::Client.new(api_key: "k", base_url: "http://127.0.0.1:#{srv.addr[1]}", timeout: 0.2, max_retries: 0)
    assert_raises(Superslice::TimeoutError) { c.slices.get("x") }
  ensure
    srv.close
  end
end

class RetryTest < ClientTest
  def test_429_waits_retry_after_then_succeeds
    @server.reply(429, { status: 429, code: "rate_limited", title: "slow" }, "Retry-After" => "3")
    @server.reply(200, { id: "job_1" })
    assert_equal "job_1", @client.slices.get("job_1")[:id]
    assert_equal [3.0], @sleeps
  end

  def test_429_without_retry_after_waits_one_second
    @server.reply(429, { status: 429, code: "rate_limited", title: "slow" })
    @server.reply(200, { id: "job_1" })
    @client.slices.get("job_1")
    assert_equal [1], @sleeps
  end

  def test_network_error_retries_with_backoff
    @server.reply(:drop)
    @server.reply(:drop)
    @server.reply(200, { id: "job_1" })
    assert_equal "job_1", @client.slices.get("job_1")[:id]
    assert_equal [0.5, 1.0], @sleeps
  end

  def test_post_slices_not_retried_without_idempotency_key
    @server.reply(500, { status: 500, code: "internal_error", title: "oops" })
    @server.reply(202, { id: "job_1" })
    assert_raises(Superslice::ServerError) { @client.slices.create({ slicer: "bambu-studio" }) }
    assert_equal 1, @server.requests.size
  end

  def test_post_slices_retried_with_idempotency_key
    @server.reply(500, { status: 500, code: "internal_error", title: "oops" })
    @server.reply(202, { id: "job_1" })
    s = @client.slices.create({ slicer: "bambu-studio" }, idempotency_key: "order-42")
    assert_equal "job_1", s[:id]
    assert_equal 2, @server.requests.size
    assert_equal "order-42", @server.requests[0][:headers]["idempotency-key"]
    assert_equal "order-42", @server.requests[1][:headers]["idempotency-key"]
  end

  def test_delete_retries_freely
    @server.reply(503, { status: 503, code: "x", title: "x" })
    @server.reply(204, nil)
    @client.models.delete("mdl_1")
    assert_equal 2, @server.requests.size
  end
end

class SlicesTest < ClientTest
  def test_list_passes_limit_and_cursor
    @server.reply(200, { data: [], next_cursor: nil })
    page = @client.slices.list(limit: 5, cursor: "abc")
    assert_equal "/v1/slices?limit=5&cursor=abc", @server.requests[0][:path]
    assert_nil page[:next_cursor]
  end

  def test_list_all_follows_cursors
    @server.reply(200, { data: [{ id: "a" }, { id: "b" }], next_cursor: "c1" })
    @server.reply(200, { data: [{ id: "c" }], next_cursor: nil })
    ids = @client.slices.list_all(limit: 2).map { |s| s[:id] }
    assert_equal %w[a b c], ids
    assert_equal "/v1/slices?limit=2&cursor=c1", @server.requests[1][:path]
  end

  def test_list_all_is_lazy
    @server.reply(200, { data: [{ id: "a" }], next_cursor: "c1" })
    assert_equal ["a"], @client.slices.list_all.first(1).map { |s| s[:id] }
    assert_equal 1, @server.requests.size
  end

  def test_wait_polls_until_done
    @server.reply(200, { id: "j", status: "queued" })
    @server.reply(200, { id: "j", status: "processing" })
    @server.reply(200, { id: "j", status: "succeeded", result: { print_time_s: 10 } })
    s = @client.slices.wait("j", interval: 0.01, timeout: 5)
    assert_equal "succeeded", s[:status]
    assert_equal 3, @server.requests.size
  end

  def test_wait_returns_failed_slice_without_raising
    @server.reply(200, { id: "j", status: "failed", error: { code: "model_unreadable", message: "x" } })
    s = @client.slices.wait("j", interval: 0.01)
    assert_equal "model_unreadable", s[:error][:code]
  end

  def test_wait_times_out
    10.times { @server.reply(200, { id: "j", status: "queued" }) }
    assert_raises(Superslice::TimeoutError) { @client.slices.wait("j", interval: 0.05, timeout: 0.1) }
  end
end
