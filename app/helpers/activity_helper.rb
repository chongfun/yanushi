# Tidies ledger activity for display. Labels and descriptions are stored in
# title case and often repeat each other, as in "Payment" beside
# "Payment received - Ach".
module ActivityHelper
  extend self

  # Writes a label in sentence case. Text after a dash is a record's own
  # name, such as an account, and keeps its capitals.
  def activity_label(label)
    head, name = label.to_s.split(" — ", 2)
    [ head.to_s.capitalize, name ].compact.join(" · ")
  end

  # Rewrites the payment method inside a stored ledger description, so
  # "Payment received - Ach" reads "Payment received · ACH".
  def activity_description(description)
    text = description.to_s
    method = text[/\APayment received - (.+)\z/i, 1]
    return text unless method

    "Payment received · #{PaymentMethodsHelper.payment_method_label(method.downcase.tr(' ', '_'))}"
  end

  # Returns what the description adds to the label, so a row reads
  # "Payment · ACH" or "Rent · September 2026". Returns nil when it adds nothing.
  def activity_detail(label, description)
    text = description.to_s.strip
    return nil if text.empty? || text.casecmp?(label.to_s)

    method = text[/\APayment received - (.+)\z/i, 1]
    return PaymentMethodsHelper.payment_method_label(method.downcase.tr(" ", "_")) if method

    text.sub(/\A#{Regexp.escape(label.to_s)}\s+-\s+/i, "")
  end
end
