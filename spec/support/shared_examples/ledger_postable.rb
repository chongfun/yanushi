# Shared contract tests for models adopting `LedgerPostable`.
# Expects callers to define:
# - `build_draft(**attrs)` returning an unpersisted valid instance accepting optional lifecycle attribute overrides
# - `immutable_update_attributes` returning a Hash of immutable attributes to change after posting
RSpec.shared_examples "a ledger postable record" do |service_namespace:, correctable: true|
  describe "LedgerPostable contract" do
    it "tracks lifecycle predicates, scopes, and lifecycle_status consistently" do
      draft = build_draft.tap(&:save!)
      posted_record = build_draft.tap(&:save!).mark_posted!
      voided_record = build_draft.tap(&:save!).mark_posted!(1.day.ago).mark_voided!

      expect(draft).not_to be_posted
      expect(draft).not_to be_voided
      expect(draft).not_to be_active
      expect(draft.lifecycle_status).to eq(:draft)

      expect(posted_record).to be_posted
      expect(posted_record).not_to be_voided
      expect(posted_record).to be_active
      expect(posted_record.lifecycle_status).to eq(:posted)

      expect(voided_record).to be_posted
      expect(voided_record).to be_voided
      expect(voided_record).not_to be_active
      expect(voided_record.lifecycle_status).to eq(:voided)

      expect(described_class.posted).to include(posted_record, voided_record)
      expect(described_class.posted).not_to include(draft)

      expect(described_class.voided).to include(voided_record)
      expect(described_class.voided).not_to include(draft, posted_record)

      expect(described_class.active).to include(posted_record)
      expect(described_class.active).not_to include(draft, voided_record)
      expect(described_class.where(id: voided_record.id).active).to be_empty
      expect(described_class.where(id: posted_record.id).active).to contain_exactly(posted_record)

      if correctable
        replacement = build_draft.tap(&:save!).mark_posted!
        superseded_record = build_draft.tap(&:save!).mark_posted!(1.day.ago).mark_superseded!(replacement)
        replacement_two = build_draft.tap(&:save!).mark_posted!
        superseded_by_id_record = build_draft.tap(&:save!).mark_posted!(1.day.ago).mark_superseded!(replacement_two.id)

        expect(superseded_record).to be_superseded
        expect(superseded_by_id_record).to be_superseded
        expect(superseded_record.lifecycle_status).to eq(:superseded)
        expect(described_class.superseded).to include(superseded_record, superseded_by_id_record)
        expect(described_class.superseded).not_to include(draft, posted_record, voided_record)
      else
        expect(posted_record).not_to be_superseded
        expect { posted_record.mark_superseded!(posted_record) }.to raise_error(ArgumentError, /does not support supersession/)
      end
    end

    it "rejects direct assignment of lifecycle timestamps on create and update" do
      created_posted = build_draft(posted_at: Time.current)
      expect(created_posted).not_to be_valid
      expect(created_posted.errors[:posted_at].first).to include("#{service_namespace}::CreateService")

      created_voided = build_draft(voided_at: Time.current)
      expect(created_voided).not_to be_valid
      expect(created_voided.errors[:voided_at].first).to include("#{service_namespace}::VoidService")

      draft = build_draft.tap(&:save!)
      expect(draft.update(posted_at: Time.current)).to be(false)
      expect(draft.errors[:posted_at].first).to include("#{service_namespace}::CreateService")

      draft.reload
      expect(draft.update(voided_at: Time.current)).to be(false)
      expect(draft.errors[:voided_at].first).to include("#{service_namespace}::VoidService")

      if correctable
        rep = build_draft.tap(&:save!)
        created_superseded = build_draft(superseded_by_id: rep.id)
        expect(created_superseded).not_to be_valid
        expect(created_superseded.errors[:superseded_by_id].first).to include("#{service_namespace}::CorrectService")

        posted_record = build_draft.tap(&:save!).mark_posted!
        expect(posted_record.update(superseded_by_id: rep.id)).to be(false)
        expect(posted_record.errors[:superseded_by_id].first).to include("#{service_namespace}::CorrectService")
      end
    end

    it "prevents mutating financial attributes after posting while allowing draft edits" do
      draft = build_draft.tap(&:save!)
      expect(draft.update(immutable_update_attributes)).to be(true)

      posted_record = build_draft.tap(&:save!).mark_posted!
      expect(posted_record.update(immutable_update_attributes)).to be(false)
      changed_attr = immutable_update_attributes.keys.first
      expect(posted_record.errors[changed_attr].first).to include("cannot be modified after")
    end

    it "prevents destroying posted records or unposted records with journal entries" do
      draft = build_draft.tap(&:save!)
      expect { expect(draft.destroy).to be_truthy }.to change(described_class, :count).by(-1)

      posted_record = build_draft.tap(&:save!).mark_posted!
      expect { expect(posted_record.destroy).to be(false) }.not_to change(described_class, :count)
      expect(posted_record.errors[:base]).to be_present

      unposted_with_entry = build_draft.tap(&:save!)
      create(:journal_entry, entity: unposted_with_entry.accounting_entity, source: unposted_with_entry)
      expect { expect(unposted_with_entry.destroy).to be(false) }.not_to change(described_class, :count)
      expect(unposted_with_entry.errors[:base]).to be_present
    end
  end
end
