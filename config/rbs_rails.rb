# Settings for `bin/rails rbs_rails:all`. The app itself doesn't load this file.
RbsRails.configure do |config|
  # The RBS collection already covers Active Storage's own models. Generating them as well defines
  # the same methods twice, and `steep check` fails.
  config.ignore_model_if { |klass| klass.name.start_with?("ActiveStorage::") }
end
