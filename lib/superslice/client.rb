require "erb"
require "json"
require "net/http"
require "openssl"
require "securerandom"
require "uri"

module Superslice
  # Responses are plain Hashes with symbol keys. Unknown fields are kept.
  class Client
    DEFAULT_BASE_URL = "https://api.superslice.co".freeze

    attr_reader :slices, :models, :engines, :presets, :pricing, :slicers, :webhooks

    def initialize(api_key: nil, base_url: DEFAULT_BASE_URL, timeout: 60, max_retries: 2, sleeper: nil)
      api_key ||= ENV["SUPERSLICE_API_KEY"]
      if api_key.nil? || api_key.empty?
        raise ArgumentError, "Superslice API key missing: pass api_key: or set SUPERSLICE_API_KEY"
      end

      @api_key = api_key
      @base_url = base_url.to_s.chomp("/")
      @timeout = timeout
      @max_retries = max_retries
      @sleeper = sleeper || ->(seconds) { sleep(seconds) }
      @slices = Slices.new(self)
      @models = Models.new(self)
      @engines = Engines.new(self)
      @presets = Presets.new(self)
      @pricing = Pricing.new(self)
      @slicers = Slicers.new(self)
      @webhooks = Webhooks
    end

    # Sends a request and returns the parsed JSON body (nil when empty).
    # +parts+ is a list of [name, value, filename_or_nil, content_type_or_nil] for multipart bodies.
    def request(method, path, query: nil, json: nil, parts: nil, headers: {}, retry_ok: true)
      uri = build_uri(path, query)
      req = Net::HTTP.const_get(method.to_s.capitalize).new(uri.request_uri)
      req["Authorization"] = "Bearer #{@api_key}"
      req["User-Agent"] = "superslice-ruby/#{VERSION}"
      req["Accept"] = "application/json"
      headers.each { |k, v| req[k] = v }
      if parts
        boundary = "superslice-#{SecureRandom.hex(16)}"
        req["Content-Type"] = "multipart/form-data; boundary=#{boundary}"
        req.body = multipart_body(parts, boundary)
      elsif json
        req["Content-Type"] = "application/json"
        req.body = JSON.generate(json)
      end

      attempt = 0
      loop do
        retryable = retry_ok && attempt < @max_retries
        begin
          res = perform(uri, req)
        rescue ConnectionError, TimeoutError
          raise unless retryable

          @sleeper.call(0.5 * (2**attempt))
          attempt += 1
          next
        end
        status = res.code.to_i
        return parse(res.body) if status < 400

        retry_after = res["Retry-After"] && Float(res["Retry-After"], exception: false)
        if retryable && (status == 429 || status >= 500)
          @sleeper.call(status == 429 ? (retry_after || 1) : 0.5 * (2**attempt))
          attempt += 1
          next
        end
        raise Superslice.error_for(status, parse(res.body, tolerant: true), retry_after)
      end
    end

    # Reads a file argument (path, Pathname or IO) into [bytes, filename].
    def self.read_file(file, filename = nil)
      if file.respond_to?(:read)
        name = filename || (file.respond_to?(:path) && file.path ? File.basename(file.path) : "upload")
        [file.read, name]
      else
        path = file.to_s
        [File.binread(path), filename || File.basename(path)]
      end
    end

    private

    def build_uri(path, query)
      q = (query || {}).reject { |_, v| v.nil? }
                       .map { |k, v| "#{ERB::Util.url_encode(k.to_s)}=#{ERB::Util.url_encode(v.to_s)}" }.join("&")
      URI("#{@base_url}#{path}#{q.empty? ? '' : "?#{q}"}")
    end

    def perform(uri, req)
      Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https",
                                          open_timeout: @timeout, read_timeout: @timeout, write_timeout: @timeout) do |http|
        http.max_retries = 0 # retries are ours: Net::HTTP would silently replay idempotent requests
        http.request(req)
      end
    rescue Net::OpenTimeout, Net::ReadTimeout, Net::WriteTimeout => e
      raise TimeoutError, "request timed out: #{e.message}"
    rescue SocketError, SystemCallError, IOError, OpenSSL::SSL::SSLError => e
      raise ConnectionError, "connection failed: #{e.message}"
    end

    def parse(body, tolerant: false)
      return nil if body.nil? || body.empty?

      JSON.parse(body, symbolize_names: true)
    rescue JSON::ParserError
      raise unless tolerant

      nil
    end

    def multipart_body(parts, boundary)
      out = "".b
      parts.each do |name, value, filename, content_type|
        out << "--#{boundary}\r\n".b
        disposition = "Content-Disposition: form-data; name=\"#{name}\""
        disposition += "; filename=\"#{filename.gsub(/["\r\n]/, '_')}\"" if filename
        out << "#{disposition}\r\n".b
        out << "Content-Type: #{content_type}\r\n".b if content_type
        out << "\r\n".b << value.to_s.b << "\r\n".b
      end
      out << "--#{boundary}--\r\n".b
    end
  end

  class Resource
    def initialize(client)
      @client = client
    end

    private

    def enc(value)
      ERB::Util.url_encode(value.to_s)
    end
  end

  class Slices < Resource
    # Without +file+, +params+ is sent as JSON and +params[:model]+ is
    # { id: } or { source_url:, filename: }. With +file+ (path, Pathname or IO),
    # the file is uploaded and +params+ goes in the "request" part.
    # A POST is retried only when +idempotency_key+ is given.
    def create(params, file: nil, filename: nil, idempotency_key: nil)
      headers = idempotency_key ? { "Idempotency-Key" => idempotency_key } : {}
      retry_ok = !idempotency_key.nil?
      if file
        bytes, name = Client.read_file(file, filename)
        parts = [["file", bytes, name, "application/octet-stream"],
                 ["request", JSON.generate(params), nil, "application/json"]]
        @client.request(:post, "/v1/slices", parts: parts, headers: headers, retry_ok: retry_ok)
      else
        @client.request(:post, "/v1/slices", json: params, headers: headers, retry_ok: retry_ok)
      end
    end

    def get(id)
      @client.request(:get, "/v1/slices/#{enc(id)}")
    end

    # Returns { data: [...], next_cursor: String or nil }.
    def list(limit: nil, cursor: nil)
      @client.request(:get, "/v1/slices", query: { limit: limit, cursor: cursor })
    end

    # Enumerator over every slice, newest first, fetching pages as needed.
    def list_all(limit: nil)
      Enumerator.new do |y|
        cursor = nil
        loop do
          page = list(limit: limit, cursor: cursor)
          page[:data].each { |s| y << s }
          cursor = page[:next_cursor]
          break if cursor.nil?
        end
      end
    end

    # Polls until the slice is succeeded or failed and returns it; a failed
    # slice is returned, not raised. Raises TimeoutError when time runs out.
    def wait(id, interval: 2, timeout: 600)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      loop do
        slice = get(id)
        return slice if %w[succeeded failed].include?(slice[:status])
        if Process.clock_gettime(Process::CLOCK_MONOTONIC) + interval > deadline
          raise TimeoutError, "slice #{id} still #{slice[:status]} after #{timeout}s"
        end

        sleep(interval)
      end
    end
  end

  class Models < Resource
    def get(id) = @client.request(:get, "/v1/models/#{enc(id)}")

    def delete(id) = @client.request(:delete, "/v1/models/#{enc(id)}")
  end

  class Engines < Resource
    # list(status: "all") also returns retired releases
    def list(status: nil) = @client.request(:get, "/v1/engines", query: { status: status })

    def printers(release) = @client.request(:get, "/v1/engines/#{enc(release)}/printers")

    def processes(release, printer)
      @client.request(:get, "/v1/engines/#{enc(release)}/processes", query: { printer: printer })
    end

    def filaments(release, printer)
      @client.request(:get, "/v1/engines/#{enc(release)}/filaments", query: { printer: printer })
    end

    def plate_types(release, printer)
      @client.request(:get, "/v1/engines/#{enc(release)}/plate-types", query: { printer: printer })
    end
  end

  class Presets < Resource
    # +file+ is a path, Pathname or IO; +slicer+ is needed except for .ini files.
    def create(file, slicer = nil, filename: nil)
      bytes, name = Client.read_file(file, filename)
      parts = [["file", bytes, name, "application/octet-stream"]]
      parts << ["slicer", slicer] if slicer
      @client.request(:post, "/v1/presets", parts: parts)
    end

    def list = @client.request(:get, "/v1/presets")

    def get(id) = @client.request(:get, "/v1/presets/#{enc(id)}")

    def update(id, name:) = @client.request(:patch, "/v1/presets/#{enc(id)}", json: { name: name })

    def delete(id) = @client.request(:delete, "/v1/presets/#{enc(id)}")
  end

  class Pricing < Resource
    def get = @client.request(:get, "/v1/pricing")

    def set(rules) = @client.request(:put, "/v1/pricing", json: rules)

    def delete = @client.request(:delete, "/v1/pricing")
  end

  class Slicers < Resource
    def list = @client.request(:get, "/v1/slicers")

    # update("bambu-studio", mode: "pick", versions: [{ app_version: "02.09.01.70", presets: "latest" }])
    def update(slicer, mode:, versions: nil)
      body = { mode: mode }
      body[:versions] = versions if versions
      @client.request(:put, "/v1/slicers/#{enc(slicer)}", json: body)
    end
  end
end
