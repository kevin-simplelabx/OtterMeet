# rspec-rails has no example group for ActionCable::Connection, so wire Rails' own test behavior to
# spec/channels/*connection_spec.rb (type: :connection).
module ConnectionExampleGroup
  extend ActiveSupport::Concern

  include RSpec::Rails::RailsExampleGroup
  include ActionCable::Connection::TestCase::Behavior

  included do
    metadata[:type] = :connection
    tests ApplicationCable::Connection
  end
end

RSpec.configure do |config|
  config.include ConnectionExampleGroup, type: :connection
  config.include AuthHelpers, type: :connection
end
