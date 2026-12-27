# Allows individual examples or contexts tagged with `truncation: true` to run
# outside Active Record's transactional fixture wrapper so multi-threaded
# specs acquire distinct PostgreSQL connections and exercise real row locks.
module TruncationExampleSupport
  def run_in_transaction?
    return false if RSpec.current_example&.metadata&.[](:truncation)

    super
  end
end

RSpec::Rails::FixtureSupport.prepend(TruncationExampleSupport)

RSpec.configure do |config|
  config.after(:each, truncation: true) do
    ActiveRecord::Tasks::DatabaseTasks.truncate_all
  end
end
