module Receipts
  class CreateForm < BaseForm
    validate :tenancy_is_known
    validate :payer_is_known

    # A new form. On a tenancy's own page it starts from the likeliest values.
    def self.prefilled(entity:, tenancy: nil, balance_cents: nil)
      form = new(entity: entity, tenancy: tenancy)
      form.received_on = Date.current

      if tenancy
        form.amount = MoneyParser.format_dollars(balance_cents) if balance_cents.to_i.positive?
        tenants = tenancy.primary_tenant_parties
        form.payer_party_id = tenants.first&.id if tenants.size == 1
        # Tenants tend to pay the same way every month, so default to the method on the latest receipt.
        form.payment_method = tenancy.receipts.order(received_on: :desc, id: :desc).first&.payment_method
      end

      form
    end

    # Pass a tenancy when the page belongs to one. Without it, the form's own
    # tenancy_id says which.
    def initialize(entity:, tenancy: nil, params: nil)
      super(entity: entity)
      @page_tenancy = tenancy
      assign_attributes(params) if params
    end

    # Returns the new receipt, or nil with the reasons in `errors`.
    def save
      return unless valid?

      result = CreateService.call(
        tenancy: tenancy,
        payer_party: payer_party,
        payment_account_id: payment_account_id,
        amount: amount,
        received_on: received_on,
        payment_method: payment_method,
        external_reference: external_reference,
        memo: memo
      )

      if result.success?
        result.value!.data[:receipt]
      else
        failure = result.failure
        add_failure(failure, record: failure.data && failure.data[:receipt])
      end
    end

    private

      attr_reader :page_tenancy

      def tenancy
        page_tenancy || super
      end

      # The service says so when there is no tenancy or payer at all.
      def tenancy_is_known
        return if tenancy_id.nil?

        found = tenancy
        if found.nil?
          errors.add(:tenancy_id, "Tenancy was not found")
        elsif found.id != tenancy_id
          errors.add(:tenancy_id, "Submitted tenancy does not match route tenancy")
        end
      end

      def payer_is_known
        return if tenancy.nil? || errors.any?

        errors.add(:payer_party_id, "Payer was not found") if payer_party_id && payer_party.nil?
      end
  end
end
