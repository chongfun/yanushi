module ImportedTransactionsHelper
  def imported_transaction_alias_proposal(transaction)
    transaction.proposed_alias_for
  end

  def imported_transaction_kind_options(transaction)
    if transaction.outflow?
      [
        [ "Expense", "expense" ],
        [ "Security deposit refund", "security_deposit_refunded" ],
        [ "Transfer between accounts", "transfer" ],
        [ "Ignore (dismiss)", "ignored" ],
        [ "Needs classification", "unknown" ]
      ]
    else
      [
        [ "Tenant receipt", "tenant_receipt" ],
        [ "Security deposit", "security_deposit" ],
        [ "Transfer between accounts", "transfer" ],
        [ "Ignore (dismiss)", "ignored" ],
        [ "Needs classification", "unknown" ]
      ]
    end
  end

  def imported_transaction_primary_label(transaction)
    if transaction.outflow?
      transaction.vendor_name.presence || transaction.description.presence || transaction.payer_name.presence || "Outflow"
    else
      transaction.matched_party&.display_name || transaction.payer_name.presence || "Unidentified Payer"
    end
  end

  def imported_transaction_source_description(transaction)
    desc = if (username = transaction.payer_username) && !username.empty?
      "“#{username}”"
    elsif (d = transaction.description) && !d.empty?
      "“#{d.slice(0, 45)}”"
    elsif (raw = transaction.raw_text) && !raw.empty?
      "“#{raw.slice(0, 45)}”"
    elsif (ref = transaction.external_reference) && !ref.empty?
      "“#{ref}”"
    elsif (name = transaction.payer_name) && !name.empty?
      "“#{name}”"
    end

    [ PaymentMethodsHelper.payment_method_label(transaction.payment_method), desc ].compact.join(" · ")
  end
end
