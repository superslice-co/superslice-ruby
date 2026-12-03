require "json"
require "openssl"

module Superslice
  module Webhooks
    module_function

    # Checks the Superslice-Signature header against the raw request body and
    # returns the parsed event (a Hash with symbol keys). Raises SignatureError
    # when the signature is missing, wrong, or older than +tolerance_seconds+.
    # Pass the raw bytes, not re-encoded JSON.
    def verify(secret, signature_header, raw_body, tolerance_seconds: 300, now: Time.now.to_i)
      t = nil
      signatures = []
      signature_header.to_s.split(",").each do |part|
        key, value = part.strip.split("=", 2)
        t = Integer(value, 10) if key == "t" && value =~ /\A\d+\z/
        signatures << value if key == "v1" && value && !value.empty?
      end
      raise SignatureError, "missing or malformed Superslice-Signature header" if t.nil? || signatures.empty?
      raise SignatureError, "timestamp outside the tolerance" if (now - t).abs > tolerance_seconds

      expected = OpenSSL::HMAC.hexdigest("SHA256", secret.to_s, "#{t}.".b + raw_body.to_s.b)
      ok = signatures.any? do |s|
        s.bytesize == expected.bytesize && OpenSSL.fixed_length_secure_compare(s, expected)
      end
      raise SignatureError, "no matching signature" unless ok

      JSON.parse(raw_body.to_s.dup.force_encoding("UTF-8"), symbolize_names: true)
    end

    class << self
      alias_method :unwrap, :verify
    end
  end
end
