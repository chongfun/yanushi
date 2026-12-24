# Maps the lower-case payment method tokens that receipts and imported
# transactions store to display names. Use these instead of `titleize`,
# which turns "ach" into "Ach".
module PaymentMethodsHelper
  extend self

  PAYMENT_METHOD_LABELS = {
    "zelle" => "Zelle",
    "venmo" => "Venmo",
    "ach" => "ACH",
    "check" => "Check",
    "cash" => "Cash",
    "bank_transfer" => "Bank transfer",
    "credit_card" => "Credit card",
    "p2p" => "P2P",
    "other" => "Other"
  }.freeze

  def payment_method_label(value)
    token = value.to_s.strip.downcase
    return nil if token.empty?

    PAYMENT_METHOD_LABELS[token] || token.titleize
  end

  # Lists the payment methods for a select. A method outside the known list
  # (an older free-text entry, or one a parser produced) stays as a choice,
  # so opening and saving a form does not rewrite it.
  def payment_method_options(current = nil)
    options = PAYMENT_METHOD_LABELS.map { |method, label| [ label, method ] }
    token = current.to_s.strip.downcase
    options << [ token.titleize, token ] unless token.empty? || PAYMENT_METHOD_LABELS.key?(token)
    options
  end
end
