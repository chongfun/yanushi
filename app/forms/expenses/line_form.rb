module Expenses
  # One line of a split, as someone typed it. The expense's form holds a list of
  # these and saves them together, so a line has no `save` of its own.
  class LineForm < ApplicationForm
    attribute :property_id, :integer
    attribute :rentable_unit_id, :integer
    attribute :line_kind, :string
    # The services parse the amount, so it stays as typed.
    attribute :amount
    attribute :memo, :string
    # The page hides a removed line and still sends it, with this set.
    attribute :_destroy, :boolean

    def self.from(line)
      new(
        property_id: line.property_id,
        rentable_unit_id: line.rentable_unit_id,
        line_kind: line.line_kind,
        amount: line.formatted_amount,
        memo: line.memo
      )
    end

    def removed?
      _destroy == true
    end

    # What the expense services take for one line.
    def to_input
      {
        property_id: property_id,
        rentable_unit_id: rentable_unit_id,
        line_kind: line_kind,
        amount: amount,
        memo: memo
      }
    end
  end
end
