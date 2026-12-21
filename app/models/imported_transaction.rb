class ImportedTransaction < ApplicationRecord
  DIRECTIONS = %w[inflow outflow].freeze
  KINDS = %w[
    unknown
    tenant_receipt
    security_deposit
    security_deposit_received
    security_deposit_refunded
    expense
    transfer
    ignored
  ].freeze
  STATUSES = %w[pending matched unmatched ambiguous confirmed failed ignored].freeze
  STATEMENT_SOURCES = %w[csv_upload ofx_upload].freeze
  PAYMENT_METHOD_OPTIONS = [
    [ "All payment methods", "" ],
    [ "Zelle", "zelle" ],
    [ "Venmo", "venmo" ],
    [ "P2P", "p2p" ],
    [ "Check", "check" ],
    [ "Cash", "cash" ],
    [ "Bank transfer", "bank_transfer" ],
    [ "Credit card", "credit_card" ],
    [ "Other", "other" ]
  ].freeze

  enum :direction, {
    inflow: "inflow",
    outflow: "outflow"
  }, validate: true

  enum :transaction_kind, {
    unknown: "unknown",
    tenant_receipt: "tenant_receipt",
    security_deposit: "security_deposit",
    security_deposit_received: "security_deposit_received",
    security_deposit_refunded: "security_deposit_refunded",
    expense: "expense",
    transfer: "transfer",
    ignored: "ignored"
  }, validate: true

  enum :status, {
    pending: "pending",
    matched: "matched",
    unmatched: "unmatched",
    ambiguous: "ambiguous",
    confirmed: "confirmed",
    failed: "failed",
    ignored: "ignored"
  }, prefix: :status, validate: false

  def pending?
    status == "pending"
  end

  def matched?
    status == "matched"
  end

  def unmatched?
    status == "unmatched"
  end

  def ambiguous?
    status == "ambiguous"
  end

  def confirmed?
    status == "confirmed"
  end

  def failed?
    status == "failed"
  end

  def ignored_status?
    status == "ignored"
  end

  scope :pending, -> { where(status: "pending") }
  scope :matched, -> { where(status: "matched") }
  scope :unmatched, -> { where(status: "unmatched") }
  scope :ambiguous, -> { where(status: "ambiguous") }
  scope :confirmed, -> { where(status: "confirmed") }
  scope :failed, -> { where(status: "failed") }

  belongs_to :entity
  belongs_to :source_document
  belongs_to :matched_party, class_name: "Party", optional: true
  belongs_to :matched_tenancy, class_name: "Tenancy", optional: true
  belongs_to :matched_property, class_name: "Property", optional: true
  belongs_to :matched_rentable_unit, class_name: "RentableUnit", optional: true
  belongs_to :payment_account, class_name: "Account", optional: true
  belongs_to :counterparty_account, class_name: "Account", optional: true
  belongs_to :confirmed_source, polymorphic: true, optional: true

  validates :status, presence: true, inclusion: { in: STATUSES }

  normalizes :payment_method, with: ->(m) { m&.strip&.downcase }
  normalizes :external_reference, with: ->(r) { r.presence&.strip }

  validates :source, presence: true
  validates :status, presence: true
  validates :transaction_kind, presence: true
  validates :amount_cents, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true
  validates :external_reference, length: { maximum: 255 }, allow_blank: true
  validates :external_reference,
            uniqueness: {
              scope: [ :entity_id, :source, :payment_method ],
              allow_nil: true,
              allow_blank: true,
              message: "has already been imported for this payment method"
            },
            unless: :statement_source?
  # Statement references are only unique within one financial account.
  validates :external_reference,
            uniqueness: {
              scope: [ :entity_id, :source, :payment_method, :payment_account_id ],
              allow_nil: true,
              allow_blank: true,
              message: "has already been imported for this account and payment method"
            },
            if: :statement_source?

  validate :validate_parse_status
  validate :validate_confirmed_source_consistency
  validate :source_document_owned_by_entity
  validate :prevent_mutation_after_confirmed, on: :update

  before_destroy :prevent_destroy_if_confirmed

  scope :reviewable, -> { where(status: %w[matched unmatched ambiguous failed]) }

  def amount
    return nil if amount_cents.nil?

    BigDecimal(amount_cents.to_s) / 100
  end

  def amount=(value)
    if value.blank?
      self.amount_cents = nil
      @amount_error = nil
      return
    end

    val_str = value.is_a?(Numeric) ? value.to_s : value.to_s.strip
    unless val_str =~ /\A-?\d+(\.\d+)?\z/
      @amount_error = "is not a valid number"
      self.amount_cents = nil
      return
    end

    if val_str.include?(".")
      decimals = val_str.split(".").last
      if decimals.length > 2 && decimals[2..].to_i != 0
        @amount_error = "cannot have fractional cents"
        self.amount_cents = nil
        return
      end
    end

    cents = (BigDecimal(val_str) * 100).round
    if cents <= 0
      @amount_error = "must be greater than 0"
      self.amount_cents = nil
      return
    end

    @amount_error = nil
    self.amount_cents = cents
  end

  def security_deposit_inflow?
    security_deposit? || security_deposit_received?
  end

  def effective_payment_account_id
    explicit_payment_account_id || entity&.default_operating_account&.id
  end

  # The account chosen on this transaction or on its statement, without the
  # operating-account fallback. Security-deposit postings use this so the
  # ledger model can fall back to the escrow account instead.
  def statement_source?
    source.in?(STATEMENT_SOURCES)
  end

  def explicit_payment_account_id
    payment_account_id || source_document&.payment_account_id
  end

  def confirmable?
    return false if confirmed? || ignored_status?
    return true if ignored?

    cents = amount_cents
    return false if cents.nil? || cents <= 0
    return false if occurred_on.blank?
    return false if unknown?

    if tenant_receipt?
      return false unless inflow?
      return false if matched_party_id.blank? || matched_tenancy_id.blank? || payment_method.blank?

      true
    elsif security_deposit_inflow?
      return false unless inflow?
      return false if matched_party_id.blank? || matched_tenancy_id.blank?

      tenancy = matched_tenancy || Tenancy.find_by(id: matched_tenancy_id)
      tenancy&.security_deposit.present?
    elsif security_deposit_refunded?
      return false unless outflow?
      return false if matched_tenancy_id.blank?

      tenancy = matched_tenancy || Tenancy.find_by(id: matched_tenancy_id)
      tenancy&.security_deposit.present?
    elsif expense?
      return false unless outflow?
      return false if matched_property_id.blank?
      return false unless Expense::EXPENSE_KINDS.include?(suggested_expense_kind.to_s)

      true
    elsif transfer?
      from_id = effective_payment_account_id
      to_id = counterparty_account_id
      from_id.present? && to_id.present? && from_id != to_id
    else
      false
    end
  end

  def reviewable?
    status.in?(%w[matched unmatched ambiguous failed])
  end

  def accounting_entity
    entity
  end

  # Returns transactions from other documents with the same date, amount,
  # payment method and payer. A tenant can send two equal payments on one day,
  # so callers warn about these rather than skip them.
  def possible_duplicates
    payer_key = payer_name.to_s.squish.downcase.presence
    party_id = matched_party_id
    return ImportedTransaction.none if amount_cents.nil? || occurred_on.nil? || payment_method.blank?
    return ImportedTransaction.none if party_id.nil? && payer_key.nil?

    candidates = ImportedTransaction
      .where(entity_id: entity_id, amount_cents: amount_cents, occurred_on: occurred_on, payment_method: payment_method)
      .where.not(source_document_id: source_document_id)
    same_name_sql = "BTRIM(REGEXP_REPLACE(LOWER(imported_transactions.payer_name), '\\s+', ' ', 'g')) = ?"

    matches =
      if party_id && payer_key
        candidates.where(matched_party_id: party_id)
          .or(candidates.where(matched_party_id: nil).where(same_name_sql, payer_key))
      elsif party_id
        candidates.where(matched_party_id: party_id)
      else
        candidates.where(same_name_sql, payer_key)
      end
    matches.order(:id)
  end

  def proposed_alias_for(party = matched_party)
    return unless party

    if (name = payer_name) && party.alias_candidate?(name)
      name
    elsif (username = payer_username) && party.alias_candidate?(username)
      username
    end
  end

  private

    def validate_parse_status
      errors.add(:amount, @amount_error) if @amount_error.present?
    end

    def validate_confirmed_source_consistency
      if confirmed?
        if confirmed_source_type.blank? || confirmed_source_id.blank?
          errors.add(:confirmed_source, "must be present for confirmed transaction")
          return
        end

        if unknown?
          errors.add(:base, "Unknown transaction kind cannot be confirmed")
          return
        end

        if tenant_receipt?
          unless confirmed_source_type == "Receipt"
            errors.add(:confirmed_source, "must be a Receipt for tenant receipts")
            return
          end

          receipt = confirmed_source
          unless receipt.is_a?(Receipt)
            errors.add(:confirmed_source, "must reference an existing Receipt")
            return
          end

          errors.add(:confirmed_source, "accounting entity must match imported transaction entity") if receipt.entity_id != entity_id
          errors.add(:confirmed_source, "tenancy must match matched tenancy") if receipt.tenancy_id != matched_tenancy_id
          errors.add(:confirmed_source, "payer party must match matched party") if receipt.payer_party_id != matched_party_id
          errors.add(:confirmed_source, "amount must match imported transaction amount") if receipt.amount_cents != amount_cents
          errors.add(:confirmed_source, "received date must match imported transaction date") if receipt.received_on != occurred_on
          errors.add(:confirmed_source, "payment method must match imported transaction payment method") if receipt.payment_method != payment_method
          errors.add(:confirmed_source, "external reference must match imported transaction external reference") if receipt.external_reference != external_reference
        elsif security_deposit_inflow? || security_deposit_refunded?
          unless confirmed_source_type == "SecurityDepositTransaction"
            errors.add(:confirmed_source, "must be a SecurityDepositTransaction for security deposits")
            return
          end

          deposit_txn = confirmed_source
          unless deposit_txn.is_a?(SecurityDepositTransaction)
            errors.add(:confirmed_source, "must reference an existing SecurityDepositTransaction")
            return
          end

          deposit = deposit_txn.security_deposit
          deposit_entity_id = deposit&.tenancy&.property&.entity_id
          expected_kind = security_deposit_refunded? ? "refunded" : "received"

          errors.add(:confirmed_source, "accounting entity must match imported transaction entity") if deposit_entity_id.present? && deposit_entity_id != entity_id
          errors.add(:confirmed_source, "transaction kind must be #{expected_kind}") if deposit_txn.transaction_kind != expected_kind
          errors.add(:confirmed_source, "tenancy must match matched tenancy") if deposit&.tenancy_id != matched_tenancy_id
          errors.add(:confirmed_source, "party must match matched party") if security_deposit_inflow? && deposit_txn.party_id != matched_party_id
          errors.add(:confirmed_source, "amount must match imported transaction amount") if deposit_txn.amount_cents != amount_cents
          errors.add(:confirmed_source, "occurred date must match imported transaction date") if deposit_txn.occurred_on != occurred_on
          errors.add(:confirmed_source, "external reference must match imported transaction external reference") if deposit_txn.external_reference != external_reference
        elsif expense?
          unless confirmed_source_type == "Expense" && confirmed_source.is_a?(Expense)
            errors.add(:confirmed_source, "must reference an existing Expense")
            return
          end

          expense = confirmed_source
          errors.add(:confirmed_source, "accounting entity must match imported transaction entity") if expense.entity_id != entity_id
          errors.add(:confirmed_source, "amount must match imported transaction amount") if expense.amount_cents != amount_cents
          errors.add(:confirmed_source, "paid date must match imported transaction date") if expense.paid_on != occurred_on
        elsif transfer?
          unless confirmed_source_type == "Transfer" && confirmed_source.is_a?(Transfer)
            errors.add(:confirmed_source, "must reference an existing Transfer")
            return
          end

          transfer = confirmed_source
          errors.add(:confirmed_source, "accounting entity must match imported transaction entity") if transfer.entity_id != entity_id
          errors.add(:confirmed_source, "amount must match imported transaction amount") if transfer.amount_cents != amount_cents
          errors.add(:confirmed_source, "occurred date must match imported transaction date") if transfer.occurred_on != occurred_on
        end
      else
        if confirmed_source_type.present? || confirmed_source_id.present?
          errors.add(:confirmed_source, "must be blank for unconfirmed transaction")
        end
      end
    end

    def prevent_mutation_after_confirmed
      persisted_confirmed = persisted? && self.class.where(id: id, status: :confirmed).exists?
      return unless status_was == "confirmed" || persisted_confirmed

      changed = changes_to_save.keys - %w[updated_at]
      if changed.any?
        errors.add(:base, "Cannot modify a confirmed imported transaction")
      end
    end

    def source_document_owned_by_entity
      return unless entity_id && source_document
      return if source_document.entity_id == entity_id

      errors.add(:source_document, "must belong to the same entity")
    end

    def prevent_destroy_if_confirmed
      persisted_confirmed = persisted? && self.class.where(id: id, status: :confirmed).exists?
      if confirmed? || persisted_confirmed
        errors.add(:base, "Cannot delete a confirmed imported transaction")
        throw(:abort)
      end
    end
end
