module Superslice
  # Base class for everything this library raises.
  class SupersliceError < StandardError
    attr_reader :status, :code, :title, :errors, :retry_after, :body

    def initialize(message = nil, status: nil, code: nil, title: nil, errors: nil, retry_after: nil, body: nil)
      super(message || title || code || "Superslice error")
      @status = status
      @code = code
      @title = title
      @errors = errors
      @retry_after = retry_after
      @body = body
    end
  end
  Error = SupersliceError

  class AuthenticationError < SupersliceError; end # 401
  class PlanLimitError < SupersliceError; end      # 402
  class PermissionError < SupersliceError; end     # 403
  class NotFoundError < SupersliceError; end       # 404
  class ConflictError < SupersliceError; end       # 409
  # 410: the slicer version named, or every version the organisation picked, has retired. Pick a newer version.
  class RetiredError < SupersliceError; end        # 410
  class InvalidRequestError < SupersliceError; end # 400, 413
  class RateLimitError < SupersliceError; end      # 429
  class ServerError < SupersliceError; end         # 5xx
  class ConnectionError < SupersliceError; end     # transport failure
  class TimeoutError < SupersliceError; end        # request or wait() timed out
  class SignatureError < SupersliceError; end      # webhook verification failed

  # Builds the error class for a problem+json response.
  def self.error_for(status, body, retry_after = nil)
    problem = body.is_a?(Hash) ? body : {}
    klass =
      case status
      when 400, 413 then InvalidRequestError
      when 401 then AuthenticationError
      when 402 then PlanLimitError
      when 403 then PermissionError
      when 404 then NotFoundError
      when 409 then ConflictError
      when 410 then RetiredError
      when 429 then RateLimitError
      when 500..599 then ServerError
      else SupersliceError
      end
    title = problem[:title]
    code = problem[:code]
    message = [title, code && "(#{code})"].compact.join(" ")
    message = "HTTP #{status}" if message.empty?
    klass.new(message, status: status, code: code, title: title, errors: problem[:errors],
                       retry_after: retry_after, body: body)
  end
end
