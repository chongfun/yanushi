FactoryBot.define do
  factory :user do
    sequence(:email) { |n| "user#{n}@example.com" }
    password { "password" }
  end

  factory :entity do
    sequence(:name) { |n| "Entity #{n}" }
    entity_type { "individual" }
    timezone { "UTC" }
  end

  factory :membership do
    association :user
    association :entity
    role { "owner" }
  end

  factory :tenant_portal_access do
    association :entity
    party { association :party, entity: entity }
    invited_by_user { nil }
    sequence(:invited_email) { |n| "tenant#{n}@example.com" }
    invited_at { Time.current }
    expires_at { 7.days.from_now }
    token_digest { TenantPortalAccess.digest_token(SecureRandom.urlsafe_base64(32)) }

    trait :accepted do
      user { association :user, email: invited_email, skip_default_entity_provisioning: true }
      accepted_at { Time.current }
      token_digest { nil }
    end

    trait :revoked do
      revoked_at { Time.current }
      token_digest { nil }
    end

    trait :expired do
      invited_at { 10.days.ago }
      expires_at { 3.days.ago }
    end
  end

  factory :session do
    association :user
    current_entity { user.default_entity }
    ip_address { "127.0.0.1" }
    user_agent { "TestAgent" }
  end

  factory :property do
    association :entity
    sequence(:address) { |n| "#{n} Main St" }
    asset_type { "single_family" }
    square_footage { 1500 }
  end

  factory :rentable_unit do
    association :property
    # Specs name their own units "Unit 2" or "Unit A", and a property cannot
    # have two units with the same name.
    sequence(:name) { |n| "Generated unit #{n}" }
    sequence(:unit_identifier) { |n| "#{100 + n}" }
    square_footage { 1200 }
    active { true }
  end

  factory :party do
    association :entity
    sequence(:display_name) { |n| "Party #{n}" }
    party_type { "individual" }
    mailing_address { "123 Street" }
    phone_number { "555-5555" }
    email_address { "party@example.com" }
  end

  factory :party_alias do
    association :party
    sequence(:alias_name) { |n| "Alias #{n}" }
  end

  factory :tenancy do
    association :rentable_unit
    agreement_type { "fixed_term" }
    commencement_date { Date.current }
    termination_date { Date.current + 1.year }
    late_period_days { 5 }

    trait :month_to_month do
      agreement_type { "month_to_month" }
      termination_date { nil }
    end
  end

  factory :tenancy_party do
    association :tenancy
    party { association :party, entity: tenancy.rentable_unit.property.entity }
    role { "tenant" }
    effective_from { tenancy&.commencement_date || Date.current }
    effective_until { tenancy&.termination_date }
  end

  factory :rent_term do
    association :tenancy
    amount_cents { 120_000 }
    due_day { 1 }
    frequency { "monthly" }
    effective_from { tenancy&.commencement_date || Date.current }
    effective_until { tenancy&.termination_date }
  end

  factory :receipt do
    association :tenancy
    entity { tenancy.rentable_unit.property.entity }
    payer_party { association :party, entity: entity }
    amount_cents { 120_000 }
    received_on { Date.current }
    payment_method { "check" }
    sequence(:external_reference) { |n| "REC#{n}" }

    trait :posted do
      after(:create) { |receipt| receipt.mark_posted! }
    end

    trait :voided do
      after(:create) do |receipt|
        receipt.mark_posted!(1.day.ago)
        receipt.mark_voided!
      end
    end

    trait :superseded do
      after(:create) do |receipt|
        replacement = create(:receipt, :posted, tenancy: receipt.tenancy, entity: receipt.entity, payer_party: receipt.payer_party)
        receipt.mark_posted!(1.day.ago)
        receipt.mark_superseded!(replacement)
      end
    end
  end

  factory :expense do
    association :property
    expense_kind { "repairs" }
    amount_cents { 10_000 }
    paid_on { Date.current }
    description { "Fixing faucet" }
    vendor_name { "Plumbing Pros" }
    external_reference { "INV-1001" }

    trait :property_wide do
      rentable_unit { nil }
    end

    trait :unit_scoped do
      rentable_unit { association :rentable_unit, property: property }
    end

    trait :posted do
      after(:create) { |expense| expense.mark_posted! }
    end

    trait :voided do
      after(:create) do |expense|
        expense.mark_posted!(1.day.ago)
        expense.mark_voided!
      end
    end

    trait :superseded do
      after(:create) do |expense|
        replacement = create(:expense, :posted, property: expense.property)
        expense.mark_posted!(1.day.ago)
        expense.mark_superseded!(replacement)
      end
    end
  end

  factory :source_document do
    association :entity
    document_type { "unknown" }
    attachment_filename { "receipt.pdf" }
    attachment_content_type { "application/pdf" }
    status { "processing" }

    transient do
      sequence(:attachment_file) { |n| "%PDF-1.4\nattachment_file_#{n}" }
    end

    after(:build) do |doc, evaluator|
      if !doc.file.attached? && evaluator.attachment_file.present?
        doc.file.attach(
          io: StringIO.new(evaluator.attachment_file),
          filename: doc.attachment_filename || "receipt.pdf",
          content_type: doc.attachment_content_type || "application/pdf"
        )
      end
    end
  end

  factory :document_attachment do
    association :entity
    attachable do
      prop = association(:property, entity: entity)
      association(:expense, entity: entity, property: prop)
    end
    category { "receipt" }
    description { "Vendor receipt" }
    filename { "receipt.pdf" }
    content_type { "application/pdf" }
    byte_size { 15 }
    sha256 { Digest::SHA256.hexdigest("%PDF-1.4 receipt") }

    transient do
      file_bytes { "%PDF-1.4 receipt" }
    end

    after(:build) do |attachment, evaluator|
      if !attachment.file.attached? && evaluator.file_bytes.present?
        attachment.file.attach(
          io: StringIO.new(evaluator.file_bytes),
          filename: attachment.filename || "receipt.pdf",
          content_type: attachment.content_type || "application/pdf"
        )
      end
    end
  end

  factory :opening_balance do
    association :entity
    account { entity.accounts.find_by(key: "cash") || association(:account, :operating_cash, entity: entity) }
    direction { "debit" }
    amount_cents { 100_000 }
    occurred_on { Date.current }
    memo { "Day-0 balance" }
  end

  factory :vendor_rule do
    association :entity
    sequence(:match_pattern) { |n| "vendor_#{n}" }
    vendor_name { "Sample Vendor" }
    expense_kind { "repairs" }
  end

  factory :imported_transaction do
    association :entity
    source_document { association :source_document, entity: entity }
    source { "pdf_upload" }
    transaction_kind { "unknown" }
    status { "pending" }

    trait :tenant_receipt do
      transaction_kind { "tenant_receipt" }
      payment_method { "zelle" }
    end

    trait :security_deposit do
      transaction_kind { "security_deposit" }
      payment_method { "zelle" }
    end

    trait :matched do
      status { "matched" }
      matched_party { association :party, entity: entity }
      matched_tenancy do
        property = association(:property, entity: entity)
        unit = association(:rentable_unit, property: property)
        association(:tenancy, rentable_unit: unit)
      end
      amount_cents { 100_000 }
      occurred_on { Date.current }
    end

    trait :unmatched do
      status { "unmatched" }
      amount_cents { 100_000 }
      occurred_on { Date.current }
    end

    trait :ambiguous do
      status { "ambiguous" }
      amount_cents { 100_000 }
      occurred_on { Date.current }
    end

    trait :confirmed do
      confirmed_receipt
    end

    trait :confirmed_receipt do
      status { "confirmed" }
      transaction_kind { "tenant_receipt" }
      payment_method { "zelle" }
      amount_cents { 100_000 }
      occurred_on { Date.current }
      sequence(:external_reference) { |n| "ZEL-CONF-#{n}" }
      matched_party { association :party, entity: entity }
      matched_tenancy do
        property = association(:property, entity: entity)
        unit = association(:rentable_unit, property: property)
        association(:tenancy, rentable_unit: unit)
      end
      confirmed_source do
        association :receipt,
                    entity: entity,
                    tenancy: matched_tenancy,
                    payer_party: matched_party,
                    amount_cents: amount_cents,
                    received_on: occurred_on,
                    payment_method: payment_method,
                    external_reference: external_reference
      end
    end

    trait :confirmed_security_deposit do
      status { "confirmed" }
      transaction_kind { "security_deposit" }
      payment_method { "zelle" }
      amount_cents { 100_000 }
      occurred_on { Date.current }
      sequence(:external_reference) { |n| "DEP-CONF-#{n}" }
      matched_party { association :party, entity: entity }
      matched_tenancy do
        property = association(:property, entity: entity)
        unit = association(:rentable_unit, property: property)
        association(:tenancy, rentable_unit: unit)
      end
      confirmed_source do
        deposit = association(:security_deposit, tenancy: matched_tenancy, required_amount_cents: amount_cents)
        association :security_deposit_transaction,
                    security_deposit: deposit,
                    party: matched_party,
                    amount_cents: amount_cents,
                    transaction_kind: "received",
                    occurred_on: occurred_on,
                    external_reference: external_reference
      end
    end
  end

  factory :account do
    association :entity
    sequence(:key) { |n| "custom_account_#{n}" }
    sequence(:name) { |n| "Custom Account #{n}" }
    account_type { "asset" }
    account_subtype { "system" }
    active { true }

    trait :operating_cash do
      sequence(:key) { |n| "operating_bank_#{n}" }
      sequence(:name) { |n| "Operating Checking #{n}" }
      account_type { "asset" }
      account_subtype { "operating_cash" }
    end

    trait :escrow_cash do
      sequence(:key) { |n| "escrow_bank_#{n}" }
      sequence(:name) { |n| "Escrow Checking #{n}" }
      account_type { "asset" }
      account_subtype { "escrow_cash" }
    end

    trait :credit_card do
      sequence(:key) { |n| "credit_card_#{n}" }
      sequence(:name) { |n| "Business Card #{n}" }
      account_type { "liability" }
      account_subtype { "credit_card" }
    end
  end

  factory :journal_entry do
    association :entity
    source_type { "Expense" }
    sequence(:source_id) { |n| 1000 + n }
    event_type { "expense_posted" }
    occurred_on { Date.current }
    posted_at { Time.current }
    description { "Test journal entry" }
  end

  factory :posting do
    association :journal_entry
    entity { journal_entry&.entity || account&.entity }
    account { association :account, entity: journal_entry.entity }
    amount_cents { 10_000 }
  end

  factory :charge do
    association :tenancy
    charge_kind { "other" }
    amount_cents { 10_000 }
    charge_date { Date.current }
    due_on { Date.current }
    description { "General charge" }

    trait :rent do
      rent_charge
    end

    trait :rent_charge do
      charge_kind { "rent" }
      description { "Monthly Rent" }
      rent_term do
        association :rent_term,
          tenancy: tenancy,
          amount_cents: amount_cents,
          effective_from: tenancy.commencement_date,
          effective_until: tenancy.termination_date
      end
      service_period_start { tenancy.commencement_date || Date.current.beginning_of_month }
      service_period_end { tenancy.termination_date || (service_period_start + 1.month - 1.day) }
    end

    trait :late_fee_charge do
      charge_kind { "late_fee" }
      description { "Late Fee" }
    end

    trait :reimbursement do
      reimbursement_charge
    end

    trait :reimbursement_charge do
      charge_kind { "reimbursement" }
      description { "Utility Reimbursement" }
      source_expense do
        association :expense,
          property: tenancy.property || association(:property, entity: tenancy.accounting_entity)
      end
    end

    trait :other_charge do
      charge_kind { "other" }
      description { "Other Charge" }
    end

    trait :voided_charge do
      after(:create) do |charge|
        charge.mark_posted!(1.day.ago)
        charge.mark_voided!
      end
    end

    trait :posted do
      after(:create) { |charge| charge.mark_posted! }
    end
  end

  factory :security_deposit do
    association :tenancy
    required_amount_cents { 200_000 }
    due_on { tenancy&.commencement_date || Date.current }
  end

  factory :security_deposit_transaction do
    association :security_deposit
    transaction_kind { "received" }
    amount_cents { 200_000 }
    occurred_on { Date.current }
    party { association :party, entity: security_deposit.accounting_entity }

    trait :received do
      transaction_kind { "received" }
      party { association :party, entity: security_deposit.accounting_entity }
      charge { nil }
    end

    trait :refunded do
      transaction_kind { "refunded" }
      party { association :party, entity: security_deposit.accounting_entity }
      charge { nil }
    end

    trait :applied do
      transaction_kind { "applied" }
      party { nil }
      charge { association :charge, tenancy: security_deposit.tenancy }
    end

    trait :posted do
      after(:create) do |txn|
        txn.update_columns(posted_at: Time.current)
      end
    end

    trait :voided do
      after(:create) do |txn|
        txn.update_columns(posted_at: 1.day.ago, voided_at: Time.current)
      end
    end

    trait :superseded do
      after(:create) do |txn|
        rep = create(:security_deposit_transaction, :received, security_deposit: txn.security_deposit)
        txn.update_columns(posted_at: 1.day.ago, voided_at: Time.current, superseded_by_id: rep.id)
      end
    end
  end

  factory :property_tax_profile do
    property
    tax_year { Date.current.year }
    schedule_e_property_type { "single_family_residence" }
    other_description { nil }

    trait :other do
      schedule_e_property_type { "other" }
      other_description { "Warehouse storage" }
    end
  end

  factory :property_tax_review_resolution do
    property
    journal_entry do
      entry = association :journal_entry, entity: property.entity, occurred_on: Date.new(tax_year, 6, 1), event_type: "custom_income", source: property
      cash_acct = property.entity.accounts.find_by(key: "cash") || create(:account, entity: property.entity, key: "cash", account_type: "asset")
      equity_acct = property.entity.accounts.find_by(key: "opening_balance_equity") || create(:account, entity: property.entity, key: "opening_balance_equity", account_type: "equity")
      create(:posting, journal_entry: entry, property: property, amount_cents: 10_000, account: cash_acct)
      create(:posting, journal_entry: entry, property: property, amount_cents: -10_000, account: equity_acct)
      entry
    end
    tax_year { Date.current.year }
    treatment { "include_in_rents" }
    notes { "Security deposit retained for unpaid rent" }

    trait :map_to_schedule_e_category do
      treatment { "map_to_schedule_e_category" }
      schedule_e_category { "repairs" }
      notes { "Unmapped expense classified as repairs" }
      journal_entry do
        entry = association :journal_entry, entity: property.entity, occurred_on: Date.new(tax_year, 6, 1), event_type: "custom_expense", source: property
        expense_acct = property.entity.accounts.find_by(key: "custom_unmapped_expense") || create(:account, entity: property.entity, key: "custom_unmapped_expense", account_type: "expense")
        cash_acct = property.entity.accounts.find_by(key: "cash") || create(:account, entity: property.entity, key: "cash", account_type: "asset")
        create(:posting, journal_entry: entry, property: property, amount_cents: 10_000, account: expense_acct)
        create(:posting, journal_entry: entry, property: property, amount_cents: -10_000, account: cash_acct)
        entry
      end
    end

    trait :exclude do
      treatment { "exclude" }
      notes { "Tenant damage reimbursement, reported elsewhere" }
    end
  end

  factory :transfer do
    association :entity
    from_account { entity.default_operating_account || association(:account, :operating_cash, entity: entity) }
    to_account { association :account, :escrow_cash, entity: entity }
    amount_cents { 25_000 }
    occurred_on { Date.current }
    memo { "Escrow funding transfer" }
  end
end
