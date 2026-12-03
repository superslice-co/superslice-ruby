require "test_helper"
require "openssl"

class WebhooksTest < Minitest::Test
  SECRET = "whsec_test".freeze
  BODY = '{"event":"slice.completed","event_id":"evt_1","created_at":"x","data":{"id":"job_1"}}'.freeze

  def sign(body, t, secret = SECRET)
    OpenSSL::HMAC.hexdigest("SHA256", secret, "#{t}.#{body}")
  end

  def now = Time.now.to_i

  def test_valid_signature_returns_event
    t = now
    event = Superslice::Webhooks.verify(SECRET, "t=#{t},v1=#{sign(BODY, t)}", BODY)
    assert_equal "slice.completed", event[:event]
    assert_equal "job_1", event[:data][:id]
  end

  def test_tampered_body
    t = now
    assert_raises(Superslice::SignatureError) do
      Superslice::Webhooks.verify(SECRET, "t=#{t},v1=#{sign(BODY, t)}", BODY.sub("job_1", "job_2"))
    end
  end

  def test_wrong_secret
    t = now
    assert_raises(Superslice::SignatureError) do
      Superslice::Webhooks.verify(SECRET, "t=#{t},v1=#{sign(BODY, t, 'other')}", BODY)
    end
  end

  def test_old_timestamp
    t = now - 301
    assert_raises(Superslice::SignatureError) { Superslice::Webhooks.verify(SECRET, "t=#{t},v1=#{sign(BODY, t)}", BODY) }
  end

  def test_tolerance_is_configurable
    t = now - 301
    assert Superslice::Webhooks.verify(SECRET, "t=#{t},v1=#{sign(BODY, t)}", BODY, tolerance_seconds: 600)
  end

  def test_future_timestamp_rejected
    t = now + 400
    assert_raises(Superslice::SignatureError) { Superslice::Webhooks.verify(SECRET, "t=#{t},v1=#{sign(BODY, t)}", BODY) }
  end

  def test_two_v1_values_either_may_match
    t = now
    good = sign(BODY, t)
    assert Superslice::Webhooks.verify(SECRET, "t=#{t},v1=#{'0' * 64},v1=#{good}", BODY)
    assert Superslice::Webhooks.verify(SECRET, "t=#{t}, v1=#{good}, v1=#{'0' * 64}", BODY)
  end

  def test_missing_or_malformed_header
    [nil, "", "v1=abc", "t=abc,v1=abc", "t=#{now}"].each do |h|
      assert_raises(Superslice::SignatureError) { Superslice::Webhooks.verify(SECRET, h, BODY) }
    end
  end

  def test_raw_bytes_binary_body
    body = "{\"name\":\"café\"}".b
    t = now
    assert_equal "café", Superslice::Webhooks.verify(SECRET, "t=#{t},v1=#{sign(body, t)}", body)[:name]
  end

  def test_reachable_from_client
    c = Superslice::Client.new(api_key: "k")
    t = now
    assert c.webhooks.verify(SECRET, "t=#{t},v1=#{sign(BODY, t)}", BODY)
  end
end
