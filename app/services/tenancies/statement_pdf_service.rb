module Tenancies
  # Draws the tenant account statement for a tenant to read or an accountant
  # to file. It leads with the balance, shows how the period adds up to it,
  # then lists the activity. Pass `statement:` for that account view, or
  # `activity_rows:` for the log of all activity, which has no balance.
  class StatementPdfService
    include PdfLayout

    ACCOUNT_COLUMNS = [ "Date", "Description", "Charges", "Payments and credits", "Balance" ].freeze
    ACCOUNT_WIDTHS = { 0 => 68, 1 => 172, 2 => 78, 3 => 112, 4 => 86 }.freeze
    ACTIVITY_COLUMNS = [ "Date", "Event", "Participant", "Amount" ].freeze
    ACTIVITY_WIDTHS = { 0 => 68, 1 => 248, 2 => 116, 3 => 84 }.freeze
    CORRECTIONS_NOTE = "Voided and corrected entries stay listed. Each one is labeled, and the entry that reverses it follows.".freeze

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
      title = StatementExport.title(view_mode)
      period = StatementExport.period_label(date_range)
      pdf = new_document("#{title}, #{period}")
      draw_letterhead(pdf, entity, title: title, subtitle: period)
      draw_recipient(pdf)

      result = statement
      if result
        summary = StatementSummary.new(result)
        draw_balance(pdf, summary)
        draw_summary(pdf, summary)
        draw_account_rows(pdf, summary)
      else
        draw_activity_rows(pdf, activity_rows)
      end

      draw_footer(pdf, entity)
      pdf.render
    end

    private

      attr_reader :tenancy, :date_range, :statement, :activity_rows, :names_as_of

      def view_mode
        statement ? "receivable" : "all"
      end

      def entity
        tenancy.accounting_entity
      end

      # Says who the statement is for and which home it covers.
      def draw_recipient(pdf)
        cells = [
          "#{small(statement ? 'Statement for' : 'Tenant')}\n#{markup(StatementExport.tenant_names(tenancy, names_as_of))}",
          "#{small('Property')}\n#{markup(StatementExport.property_label(tenancy))}\n#{markup(StatementExport.unit_label(tenancy))}"
        ]
        options = {
          width: pdf.bounds.width,
          column_widths: { 0 => HALF_WIDTH, 1 => pdf.bounds.width - HALF_WIDTH },
          cell_style: { size: 11, text_color: INK, borders: NO_BORDERS, padding: [ 0, 12, 0, 0 ], inline_format: true, leading: 2 }
        }
        pdf.table([ cells ], options)
        pdf.move_down 18
      end

      def draw_balance(pdf, summary)
        closing = summary.closing_cents
        label = if closing.positive?
          "Balance due"
        elsif closing.negative?
          "Credit balance"
        else
          "Nothing due"
        end
        draw_panel(pdf, label: label, headline: StatementExport.money(closing.abs), caption: "As of #{closing_label}")
      end

      def draw_summary(pdf, summary)
        rows = [] # : Array[Array[String]]
        rows << [ "Previous balance, before #{StatementExport.long_date(date_range.from)}", StatementExport.balance(summary.opening_cents) ] if date_range.from
        rows << [ "Charges", StatementExport.signed_money(summary.charges_cents) ]
        rows << [ "Payments and credits", StatementExport.signed_money(-summary.payments_cents) ]
        rows << [ "Balance on #{closing_label}", StatementExport.balance(summary.closing_cents) ]

        draw_heading(pdf, "Summary")
        options = {
          width: pdf.bounds.width,
          column_widths: { 0 => pdf.bounds.width - 150, 1 => 150 },
          cell_style: { size: 10, text_color: INK, borders: ROW_BORDERS, border_width: 0.5, border_color: HAIRLINE, padding: [ 6, 0, 6, 0 ] }
        }
        pdf.table(rows, options) do |table|
          table.column(1).align = :right
          table.row(rows.size - 1).font_style = :bold
        end
        pdf.move_down 20
      end

      def closing_label
        StatementExport.long_date(date_range.through || Date.current)
      end

      def draw_account_rows(pdf, summary)
        draw_heading(pdf, "Activity")
        if summary.rows.empty?
          pdf.text "No account activity in this period.", size: 10, color: MUTED
          return
        end
        draw_corrections_note(pdf) if summary.corrections?

        data = [ ACCOUNT_COLUMNS.dup ]
        summary.rows.each do |row|
          payment = summary.payment?(row)
          title, detail = account_lines(summary, row)
          data << [
            StatementExport.long_date(row.occurred_on),
            description_cell(title, detail),
            payment ? "" : StatementExport.signed_money(row.amount_cents),
            payment ? StatementExport.signed_money(-row.amount_cents) : "",
            StatementExport.balance(row.running_balance_cents)
          ]
        end
        data << [ "", "<b>Total</b>", StatementExport.signed_money(summary.charges_cents), StatementExport.signed_money(summary.payments_cents), "" ]

        draw_rows(pdf, data, ACCOUNT_WIDTHS, [ 2, 3, 4 ], inactive_indexes(summary.rows), total: true)
      end

      # Returns a row's plain title and the smaller line under it.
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

        [ title, [ detail.presence, status_word(row) ].compact.join(" · ") ]
      end

      def draw_activity_rows(pdf, rows)
        draw_heading(pdf, "Activity")
        if rows.empty?
          pdf.text "No financial activity in this period.", size: 10, color: MUTED
          return
        end
        draw_corrections_note(pdf) if rows.any? { |row| row.reversal || !row.active? }

        data = [ ACTIVITY_COLUMNS.dup ]
        rows.each do |row|
          detail = [ ActivityHelper.activity_detail(row.label, row.description), status_word(row) ].compact.join(" · ")
          data << [
            StatementExport.long_date(row.occurred_on),
            description_cell(ActivityHelper.activity_label(row.label), detail),
            markup(StatementExport.party_name(row)),
            StatementExport.signed_money(row.amount_cents)
          ]
        end

        draw_rows(pdf, data, ACTIVITY_WIDTHS, [ 3 ], inactive_indexes(rows))
      end

      def status_word(row)
        if row.voided?
          "Voided"
        elsif row.corrected?
          "Corrected"
        end
      end

      def description_cell(title, detail)
        detail.present? ? "#{markup(title)}\n#{small(detail)}" : markup(title)
      end

      def draw_corrections_note(pdf)
        pdf.text CORRECTIONS_NOTE, size: 9, color: MUTED
        pdf.move_down 6
      end

      # A voided or corrected row prints in the muted color, and its second
      # line says which it is in words.
      def inactive_indexes(rows)
        rows.each_with_index.filter_map { |row, index| index + 1 unless row.active? }
      end

      def draw_rows(pdf, data, column_widths, right_aligned, muted_rows, total: false)
        options = {
          header: true,
          width: pdf.bounds.width,
          column_widths: column_widths,
          cell_style: {
            size: 9.5,
            text_color: INK,
            borders: ROW_BORDERS,
            border_width: 0.5,
            border_color: HAIRLINE,
            padding: [ 6, 6, 6, 0 ],
            inline_format: true
          }
        }

        pdf.table(data, options) do |table|
          table.row(0).size = 9
          table.row(0).font_style = :bold
          right_aligned.each { |index| table.column(index).align = :right }
          muted_rows.each { |index| table.row(index).text_color = MUTED }
          table.row(data.size - 1).font_style = :bold if total
        end
      end
  end
end
