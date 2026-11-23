# `sql_queries { ... }` returns the SQL statements the block ran (no schema lookups or transaction bookkeeping), for
# specs that pin how many queries a hot path costs.
module SqlQueries
  IGNORED = /\A(BEGIN|COMMIT|ROLLBACK|SAVEPOINT|RELEASE)/

  def sql_queries
    queries = []
    counter = lambda do |*, payload|
      queries << payload[:sql] unless payload[:name] == "SCHEMA" || payload[:sql].match?(IGNORED)
    end
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    queries
  end
end

RSpec.configure { |config| config.include SqlQueries }
