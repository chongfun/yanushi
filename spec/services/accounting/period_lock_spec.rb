require "rails_helper"

RSpec.describe Accounting::PeriodLock do
  let(:entity) { create(:entity) }

  describe ".acquire_exclusive!" do
    it "acquires the transaction-scoped exclusive advisory lock and returns nil" do
      Entity.transaction do
        expect(described_class.acquire_exclusive!(entity.id)).to be_nil
      end
    end
  end

  describe ".lock_shared_and_load" do
    it "bypasses the ActiveRecord query cache and loads the latest entity state" do
      Entity.cache do
        cached = Entity.find(entity.id)
        expect(cached.books_closed_through).to be_nil

        Entity.where(id: entity.id).update_all(books_closed_through: Date.new(2025, 12, 31))

        loaded = Entity.transaction do
          described_class.lock_shared_and_load(entity.id)
        end

        expect(loaded.books_closed_through).to eq(Date.new(2025, 12, 31))
      end
    end
  end
end
