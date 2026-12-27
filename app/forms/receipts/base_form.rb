module Receipts
  # What the forms that record and correct a receipt have in common.
  class BaseForm < ApplicationForm
    attribute :tenancy_id, :integer
    attribute :payer_party_id, :integer
    attribute :payment_account_id, :integer
    # The services parse the amount and the date, so these two stay as typed.
    attribute :amount
    attribute :received_on
    attribute :payment_method, :string
    attribute :external_reference, :string
    attribute :memo, :string

    # Shares the receipt's param names, such as receipt[amount], and its labels.
    def self.model_name
      Receipt.model_name
    end

    def self.human_attribute_name(attribute, options = {})
      Receipt.human_attribute_name(attribute, options)
    end

    def initialize(entity:)
      super()
      @entity = entity
    end

    private

      attr_reader :entity

      # Both look only inside the entity, so another entity's id finds nothing.
      def tenancy
        @tenancy ||= entity.tenancies.find_by(id: tenancy_id) if tenancy_id
      end

      def payer_party
        @payer_party ||= entity.parties.find_by(id: payer_party_id) if payer_party_id
      end

      def payment_account
        @payment_account ||= entity.accounts.find_by(id: payment_account_id) if payment_account_id
      end
  end
end
