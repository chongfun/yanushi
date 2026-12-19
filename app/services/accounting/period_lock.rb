module Accounting
  # Coordinates accounting period closure (books_closed_through) with concurrent
  # ledger and tax writes using PostgreSQL transaction-scoped advisory locks.
  #
  # Advisory locks keep period-lock coordination orthogonal to unrelated row
  # updates on `entities` (such as `increment_inbox_revision!` in
  # `ImportedTransactions::ConfirmService`), preventing shared-to-write lock
  # upgrade deadlocks while strictly serializing close/reopen operations against
  # in-flight ledger and tax writes.
  #
  # Global lock order:
  #   domain rows -> Accounting::PeriodLock (advisory) -> entities row lock
  module PeriodLock
    KEY_PREFIX = "accounting_period_lock:".freeze

    def self.acquire_exclusive!(entity_id)
      lock_key = "#{KEY_PREFIX}#{Integer(entity_id)}"
      sql = ActiveRecord::Base.sanitize_sql_array(
        [ "SELECT pg_advisory_xact_lock(hashtextextended(?, 0))", lock_key ]
      )
      Entity.uncached { Entity.connection.execute(sql) }
      nil
    end

    def self.lock_shared_and_load(entity_id)
      lock_key = "#{KEY_PREFIX}#{Integer(entity_id)}"
      sql = ActiveRecord::Base.sanitize_sql_array(
        [ "SELECT pg_advisory_xact_lock_shared(hashtextextended(?, 0))", lock_key ]
      )
      Entity.uncached do
        Entity.connection.execute(sql)
        Entity.find(entity_id)
      end
    end
  end
end
