require_relative "lib/superslice/version"

Gem::Specification.new do |s|
  s.name = "superslice"
  s.version = Superslice::VERSION
  s.authors = ["Superslice"]
  s.email = ["hello@superslice.co"]
  s.summary = "Official Ruby library for the Superslice API"
  s.description = "Slice 3D models on the real Bambu Studio, Creality Print, ElegooSlicer, OrcaSlicer and PrusaSlicer engines and get print time, filament use and a price back."
  s.homepage = "https://docs.superslice.co"
  s.license = "MIT"
  s.required_ruby_version = ">= 3.0"
  s.metadata = {
    "source_code_uri" => "https://github.com/superslice-co/superslice-ruby",
    "documentation_uri" => "https://docs.superslice.co",
    "rubygems_mfa_required" => "true"
  }
  s.files = Dir["lib/**/*.rb"] + %w[README.md LICENSE]
  s.require_paths = ["lib"]
end
