require "test_helper"

# Runs only when SUPERSLICE_API_KEY and SUPERSLICE_BASE_URL are set (rake live).
# Expects cube.stl in the directory named by CUBE_STL (default test/live/cube.stl).
class LiveSmokeTest < Minitest::Test
  def setup
    skip "set SUPERSLICE_API_KEY and SUPERSLICE_BASE_URL" unless ENV["SUPERSLICE_API_KEY"] && ENV["SUPERSLICE_BASE_URL"]
    @client = Superslice::Client.new(base_url: ENV["SUPERSLICE_BASE_URL"])
  end

  def test_smoke
    engines = @client.engines.list[:data]
    refute_empty engines
    release = engines.find { |e| e[:slicer] == "bambu-studio" && e[:status] == "active" }
    refute_nil release
    printers = @client.engines.printers(release[:id])[:data]
    refute_empty printers
    assert_kind_of Array, @client.slices.list[:data]

    assert_raises(Superslice::NotFoundError) { @client.slices.get("job_does_not_exist") }

    # The catalogue lists every release; slicing only works on releases the org allows.
    allowed = @client.slicers.list[:data].find { |x| x[:slicer] == "bambu-studio" }[:default_engine_release]
    release = { id: allowed }
    printers = @client.engines.printers(allowed)[:data]
    printer = printers.find { |x| x[:name] == "Bambu Lab A1 0.4 nozzle" } || printers.first
    # A catalogue printer names its own default process and filament, which fit together.
    plates = @client.engines.plate_types(allowed, printer[:name])[:data]
    settings = { slicer: "bambu-studio", engine_release: allowed, printer: printer[:name],
                 process: printer[:default_process], filament: printer[:default_filament] }
    settings[:plate_type] = "Textured PEI Plate" if plates.include?("Textured PEI Plate")
    refute_empty @client.engines.processes(allowed, printer[:name])[:data]
    refute_empty @client.engines.filaments(allowed, printer[:name])[:data]

    cube = ENV["CUBE_STL"] || File.expand_path("cube.stl", __dir__)
    slice = @client.slices.create(settings, file: cube, idempotency_key: "ruby-smoke-#{Time.now.to_i}")
    assert_match(/\Ajob_/, slice[:id])
    assert_includes %w[queued processing succeeded], slice[:status]
    assert_equal slice[:id], @client.slices.get(slice[:id])[:id]
  end
end
