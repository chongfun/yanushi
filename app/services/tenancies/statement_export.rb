module Tenancies
  # Shared vocabulary for the tenant account statement exports.
  #
  # The PDF and the CSV have to say the same thing as
  # `tenancies/statement.html.erb`: the same money strings, the same audit
  # notes, the same period. Keeping that vocabulary in one place is what stops
  # the two documents from drifting apart, or away from the page.
  #
  # Every string that reaches a document goes through `text` first. Prawn's
  # built-in fonts only cover Windows-1252, and `signed_money_cents` emits a
  # real minus sign (U+2212), which is not in that set: without this, a single
  # payment row would fail the whole download.
  module StatementExport
    extend self

    MINUS = "−".freeze
    DASH = "—".freeze
    ACCOUNT_TITLE = "Tenant account statement".freeze
    ACTIVITY_TITLE = "Tenancy financial activity".freeze

    # Reversed and voided rows stay in the document and are labeled. This is an
    # accounting record: dropping them would hide the correction from whoever
    # is reconciling it.
    AUDIT_NOTE = "Voided and corrected entries stay listed. Each one is labeled, " \
                 "and the entry that reverses it follows.".freeze

    # Names the balance change from dates a statement does not list, so its
    # totals still add up to the balance.
    UNLISTED_LABEL = "Activity on dates not shown here".freeze

    # Returns the summary's lines in reading order, each as a label, an
    # amount in cents and whether the amount is a balance. The lines add up
    # to the last one.
    def summary_lines(summary, date_range)
      lines = [] # : Array[[String, Integer, bool]]
      from = date_range.from
      lines << [ "Previous balance, before #{long_date(from)}", summary.opening_cents, true ] if from
      lines << [ "Charges", summary.charges_cents, false ]
      lines << [ "Payments and credits", -summary.payments_cents, false ]
      lines << [ UNLISTED_LABEL, summary.unlisted_cents, false ] if summary.unlisted_cents.nonzero?
      lines << [ "Balance on #{long_date(date_range.through || Date.current)}", summary.closing_cents, true ]
      lines
    end

    def title(view_mode)
      view_mode.to_s == "all" ? ACTIVITY_TITLE : ACCOUNT_TITLE
    end

    def tenant_names(tenancy, as_of = Date.current)
      parties = tenancy.primary_tenant_parties(as_of)
      parties = tenancy.all_tenant_parties if parties.empty?
      names = parties.filter_map { |party| party.display_name.presence }
      names.empty? ? "No tenant on record" : text(names.to_sentence)
    end

    def landlord_name(tenancy)
      text(tenancy.accounting_entity&.landlord_name || "Landlord")
    end

    def unit_label(tenancy)
      text(tenancy.rentable_unit.display_name)
    end

    def property_label(tenancy)
      property = tenancy.property
      property ? text(property.address) : DASH
    end

    # Label/value pairs naming the tenancy this document belongs to.
    def identity_lines(tenancy, as_of = Date.current)
      [
        [ "Landlord", landlord_name(tenancy) ],
        [ "Tenants", tenant_names(tenancy, as_of) ],
        [ "Unit", unit_label(tenancy) ],
        [ "Property", property_label(tenancy) ]
      ]
    end

    def period_label(date_range)
      through = date_range.through || Date.current

      if date_range.year
        "Calendar year #{date_range.year}"
      elsif date_range.from
        "#{long_date(date_range.from)} through #{long_date(through)}"
      else
        "Through #{long_date(through)}"
      end
    end

    def long_date(date)
      date.strftime("%b %-d, %Y")
    end

    def iso_date(date)
      date.strftime("%Y-%m-%d")
    end

    def money(cents)
      text(FormattingHelper.format_money_cents(cents))
    end

    def signed_money(cents)
      text(FormattingHelper.signed_money_cents(cents))
    end

    def balance(cents)
      text(FormattingHelper.balance_phrase_cents(cents))
    end

    # Returns an account statement row's title and the smaller line under
    # it, in the page's words. The second is empty when there is nothing to add.
    def account_lines(summary, row)
      description = row.description.to_s.strip
      label = ActivityHelper.activity_label(row.label)

      title, detail = if summary.payment_received?(row)
        [ ActivityHelper.activity_description(description).presence || "Payment received", nil ]
      elsif summary.payment_reversal?(row)
        [ "Payment reversed", description ]
      elsif !row.reversal && !summary.payment?(row)
        [ description.presence || label, nil ]
      else
        [ label, description ]
      end

      [ text(title), text(detail) ]
    end

    # Returns an all-activity row's event and what its description adds, so
    # a payment reads "Payment" and "ACH" as it does on the page.
    def activity_lines(row)
      [ text(ActivityHelper.activity_label(row.label)), text(ActivityHelper.activity_detail(row.label, row.description)) ]
    end

    # The audit state of an all-activity row, blank while nothing is wrong.
    def audit_note(row)
      return "Corrected" if row.corrected?
      return "Voided" if row.voided?

      ""
    end

    # One machine-filterable word for a row's lifecycle, for the CSV.
    def status_word(row)
      return "Corrected" if row.corrected?
      return "Voided" if row.voided?

      "Active"
    end

    def party_name(row)
      party = row.party
      party ? text(party.display_name) : DASH
    end

    # Windows-1252 is what Prawn's built-in fonts can draw, and it is the safe
    # common denominator for spreadsheets too. Anything outside it is
    # transliterated rather than allowed to fail the download.
    def text(value)
      string = value.to_s.gsub(MINUS, "-")
      string.encode(Encoding::WINDOWS_1252)
      string
    rescue Encoding::UndefinedConversionError
      ActiveSupport::Inflector.transliterate(string, "?")
    end
  end
end
