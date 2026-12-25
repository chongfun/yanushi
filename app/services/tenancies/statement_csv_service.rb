require "csv"

module Tenancies
  # Writes the statement as a spreadsheet for an accountant. It uses the
  # PDF's words and columns, with the tenancy, the period and the totals
  # first, a blank line, then the rows. A Status column holds each row's
  # state as one word, so a voided row can be filtered.
  class StatementCsvService
    ACCOUNT_COLUMNS = [ "Date", "Description", "Detail", "Status", "Charges", "Payments and credits", "Balance" ].freeze
    ACTIVITY_COLUMNS = [ "Date", "Event", "Detail", "Participant", "Status", "Amount" ].freeze

    # A spreadsheet reads a cell beginning with one of these as a formula, so a
    # tenant name, an address, or a memo could execute when the accountant
    # opens the file. Quoting the CSV field does not help: the danger is in how
    # Excel and LibreOffice interpret the value afterwards.
    FORMULA_TRIGGERS = [ "=", "+", "-", "@", "\t", "\r", "\n" ].freeze

    def self.call(...)
      new(...).call
    end

    def initialize(tenancy:, date_range:, statement: nil, activity_rows: nil, names_as_of: nil)
      @tenancy = tenancy
      @date_range = date_range
      @statement = statement
      @activity_rows = activity_rows || []
      @names_as_of = names_as_of || Date.current
    end

    def call
      result = statement
      summary = result && StatementSummary.new(result)

      CSV.generate do |csv|
        write_preamble(csv, summary)
        csv << []

        if summary
          write_account_rows(csv, summary)
        else
          write_activity_rows(csv, activity_rows)
        end
      end
    end

    private

      attr_reader :tenancy, :date_range, :statement, :activity_rows, :names_as_of

      def view_mode
        statement ? "receivable" : "all"
      end

      def write_preamble(csv, summary)
        csv << [ StatementExport.title(view_mode) ]
        StatementExport.identity_lines(tenancy, names_as_of).each { |label, value| csv << [ label, csv_text(value) ] }
        csv << [ "Period", StatementExport.period_label(date_range) ]
        write_totals(csv, summary) if summary
        csv << [ "Prepared", StatementExport.iso_date(Date.current) ]
        csv << [ "Note", StatementExport::AUDIT_NOTE ]
      end

      # Writes the lines that add up to the balance, as the PDF's summary does.
      def write_totals(csv, summary)
        csv << [ "Previous balance", StatementExport.signed_money(summary.opening_cents) ] if date_range.from
        csv << [ "Charges", StatementExport.signed_money(summary.charges_cents) ]
        csv << [ "Payments and credits", StatementExport.signed_money(-summary.payments_cents) ]
        csv << [ StatementExport::UNLISTED_LABEL, StatementExport.signed_money(summary.unlisted_cents) ] if summary.unlisted_cents.nonzero?
        csv << [ "Balance", StatementExport.signed_money(summary.closing_cents) ]
      end

      def write_account_rows(csv, summary)
        csv << ACCOUNT_COLUMNS.dup

        summary.rows.each do |row|
          payment = summary.payment?(row)
          title, detail = StatementExport.account_lines(summary, row)
          csv << [
            StatementExport.iso_date(row.occurred_on),
            csv_text(title),
            csv_text(detail),
            StatementExport.status_word(row),
            payment ? "" : StatementExport.signed_money(row.amount_cents),
            payment ? StatementExport.signed_money(-row.amount_cents) : "",
            StatementExport.signed_money(row.running_balance_cents)
          ]
        end
      end

      # Neutralizes a formula-triggering cell by making it literal text, which
      # Excel and LibreOffice both honor and neither displays. Only cells whose
      # content originates with a person go through here: the money columns are
      # written by this service and legitimately begin with a minus sign, which
      # a spreadsheet reads as a negative number rather than a formula.
      def csv_text(value)
        string = value.to_s
        return string unless string.start_with?(*FORMULA_TRIGGERS)

        "'#{string}"
      end

      def write_activity_rows(csv, rows)
        csv << ACTIVITY_COLUMNS.dup

        rows.each do |row|
          event, detail = StatementExport.activity_lines(row)
          csv << [
            StatementExport.iso_date(row.occurred_on),
            csv_text(event),
            csv_text(detail),
            csv_text(StatementExport.party_name(row)),
            StatementExport.status_word(row),
            StatementExport.signed_money(row.amount_cents)
          ]
        end
      end
  end
end
