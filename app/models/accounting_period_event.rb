class AccountingPeriodEvent < ApplicationRecord
  ACTIONS = %w[
    close
    reopen
  ].freeze

  enum :action, ACTIONS.index_by(&:itself), prefix: false, validate: true

  belongs_to :entity
  belongs_to :performed_by, class_name: "User", optional: true

  validates :action, presence: true
  validates :closed_through, presence: true, if: :close?
  validates :reason, presence: true, if: :reopen?

  normalizes :reason, with: ->(value) { value.to_s.strip.presence }
end
