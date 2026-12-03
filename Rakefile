require "rake/testtask"

Rake::TestTask.new(:test) do |t|
  t.libs << "test" << "lib"
  t.pattern = "test/unit/*_test.rb"
end

# Needs SUPERSLICE_API_KEY and SUPERSLICE_BASE_URL; skips itself otherwise.
Rake::TestTask.new(:live) do |t|
  t.libs << "test" << "lib"
  t.pattern = "test/live/*_test.rb"
end

task default: :test
