require "rails_helper"

RSpec.describe Account, type: :model do
  let(:user) { create(:entity) }
  let(:account) { create(:account, entity: user, key: "cash_main", name: "Cash Main", account_type: "asset") }

  describe "associations" do
    it { is_expected.to belong_to(:entity) }
    it { is_expected.to have_many(:postings).dependent(:restrict_with_error) }
  end

  describe "validations" do
    subject { build(:account, entity: user) }

    it { is_expected.to validate_presence_of(:key) }
    it { is_expected.to validate_presence_of(:name) }
    it { is_expected.to validate_presence_of(:account_type) }

    it "validates uniqueness of key scoped to user" do
      create(:account, entity: user, key: "operating_cash")
      dup = build(:account, entity: user, key: "operating_cash")
      expect(dup).not_to be_valid
      expect(dup.errors[:key]).to include("has already been taken")
    end

    it "permits the same key for different users" do
      other_user = create(:entity)
      create(:account, entity: user, key: "operating_cash")
      other_account = build(:account, entity: other_user, key: "operating_cash")
      expect(other_account).to be_valid
    end

    it "validates key format allows lowercase letters, numbers, and underscores" do
      valid_account = build(:account, entity: user, key: "valid_key_123")
      expect(valid_account).to be_valid

      invalid_account = build(:account, entity: user, key: "Invalid-Key!")
      expect(invalid_account).not_to be_valid
      expect(invalid_account.errors[:key]).to include("must contain only lowercase letters, numbers, and underscores")
    end

    it "accepts all valid account types" do
      Account::ACCOUNT_TYPES.each do |type|
        acc = build(:account, entity: user, key: "type_#{type}", account_type: type)
        expect(acc).to be_valid
      end
    end

    it "rejects invalid account types" do
      acc = build(:account, entity: user, account_type: "invalid_type")
      expect(acc).not_to be_valid
      expect(acc.errors[:account_type]).to be_present
    end
  end

  describe "normalizations" do
    it "normalizes key and name" do
      acc = create(:account, entity: user, key: "  CUSTOM_CASH_1  ", name: "  My Cash Account  ")
      expect(acc.key).to eq("custom_cash_1")
      expect(acc.name).to eq("My Cash Account")
    end
  end

  describe "immutability on update" do
    let!(:persisted_account) { create(:account, entity: user, key: "test_immutability", account_type: "asset") }

    it "prevents changing user_id" do
      other_user = create(:entity)
      persisted_account.entity = other_user
      expect(persisted_account).not_to be_valid
      expect(persisted_account.errors[:entity_id]).to include("cannot be changed")
    end

    it "prevents changing key" do
      persisted_account.key = "new_key"
      expect(persisted_account).not_to be_valid
      expect(persisted_account.errors[:key]).to include("cannot be changed")
    end

    it "prevents changing account_type" do
      persisted_account.account_type = "liability"
      expect(persisted_account).not_to be_valid
      expect(persisted_account.errors[:account_type]).to include("cannot be changed")
    end

    it "allows changing name and active" do
      persisted_account.update!(name: "Updated Name", active: false)
      expect(persisted_account.reload.name).to eq("Updated Name")
      expect(persisted_account.active).to be(false)
    end
  end

  describe "deletion protection" do
    let(:journal_entry) { create(:journal_entry, entity: user) }

    it "cannot be destroyed when postings exist" do
      create(:posting, journal_entry: journal_entry, account: account, amount_cents: 5000)

      expect {
        account.destroy
      }.not_to change(Account, :count)
      expect(account.errors[:base]).to be_present
    end
  end

  describe "#accounting_entity" do
    it "returns the account owner" do
      expect(account.accounting_entity).to eq(user)
    end
  end

  describe "financial subtypes and helpers" do
    it "validates account_subtype matches account_type" do
      bad_cash = build(:account, entity: user, key: "bad_cash", account_type: "liability", account_subtype: "operating_cash")
      expect(bad_cash).not_to be_valid
      expect(bad_cash.errors[:account_type]).to include("must be asset for cash/escrow accounts")

      bad_escrow = build(:account, entity: user, key: "bad_escrow", account_type: "expense", account_subtype: "escrow_cash")
      expect(bad_escrow).not_to be_valid
      expect(bad_escrow.errors[:account_type]).to include("must be asset for cash/escrow accounts")

      bad_card = build(:account, entity: user, key: "bad_card", account_type: "asset", account_subtype: "credit_card")
      expect(bad_card).not_to be_valid
      expect(bad_card.errors[:account_type]).to include("must be liability for credit card accounts")
    end

    it "validates last_four format and normalizes blank values" do
      card = build(:account, :credit_card, entity: user, institution_name: "  Chase  ", last_four: "12a4")
      expect(card).not_to be_valid
      expect(card.errors[:last_four]).to include("must be 4 digits")

      card.last_four = " 4242 "
      expect(card).to be_valid
      card.save!
      expect(card.institution_name).to eq("Chase")
      expect(card.last_four).to eq("4242")
      expect(card.display_label).to eq("#{card.name} (••••4242)")

      blank_card = create(:account, :credit_card, entity: user, institution_name: "   ", last_four: "   ")
      expect(blank_card.institution_name).to be_nil
      expect(blank_card.last_four).to be_nil
      expect(blank_card.display_label).to eq(blank_card.name)
    end

    it "prevents changing account_subtype on update" do
      operating = create(:account, :operating_cash, entity: user)
      operating.account_subtype = "escrow_cash"
      expect(operating).not_to be_valid
      expect(operating.errors[:account_subtype]).to include("cannot be changed")
    end

    it "exposes financial?, cash_account?, and financial scopes" do
      operating = create(:account, :operating_cash, entity: user)
      escrow = create(:account, :escrow_cash, entity: user)
      card = create(:account, :credit_card, entity: user)
      inactive_card = create(:account, :credit_card, entity: user, active: false)
      system_acct = create(:account, entity: user, account_type: "expense", account_subtype: "system")

      expect(operating.financial?).to be(true)
      expect(operating.cash_account?).to be(true)
      expect(escrow.financial?).to be(true)
      expect(escrow.cash_account?).to be(true)
      expect(card.financial?).to be(true)
      expect(card.cash_account?).to be(false)
      expect(system_acct.financial?).to be(false)

      expect(user.accounts.financial).to include(operating, escrow, card, inactive_card)
      expect(user.accounts.financial).not_to include(system_acct)
      expect(user.accounts.cash_accounts).to include(operating, escrow)
      expect(user.accounts.cash_accounts).not_to include(card)
      expect(user.accounts.escrow_accounts).to contain_exactly(escrow)
      expect(user.accounts.payment_sources_for_expenses).to include(operating, escrow, card)
      expect(user.accounts.payment_sources_for_expenses).not_to include(inactive_card, system_acct)
      expect(user.accounts.payment_sources_for_cash).to include(operating, escrow)
      expect(user.accounts.payment_sources_for_cash).not_to include(card, inactive_card)

      expect(operating.select_label).to eq(operating.display_label)
      expect(inactive_card.select_label).to eq("#{inactive_card.display_label} (Inactive)")

      correction_list = described_class.for_correction_select(
        user.accounts.payment_sources_for_expenses,
        operating,
        inactive_card,
        nil
      )
      expect(correction_list.count { |a| a.id == operating.id }).to eq(1)
      expect(correction_list.last).to eq(inactive_card)
    end
  end
end
