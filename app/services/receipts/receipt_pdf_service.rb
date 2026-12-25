module Receipts
  # Draws the payment receipt a tenant or a landlord can keep on file. It
  # follows the tenant account statement's look, and says what the receipt
  # page says in the same words.
  class ReceiptPdfService
    Statement = Tenancies::StatementPdfService
    Export = Tenancies::StatementExport

    LABEL_WIDTH = 130
    ROW_PADDING = 7
    # A table cell sets its text this much lower than loose text sits.
    CELL_TEXT_DROP = 2.5

    def self.call(...)
      new(...).call
    end

    def initialize(receipt:)
      @receipt = receipt
    end

    def call
      pdf = Prawn::Document.new({ page_size: "LETTER", margin: Statement::PAGE_MARGIN, info: { Title: title } })
      draw_masthead(pdf)
      draw_details(pdf)
      draw_footnote(pdf)
      pdf.render
    end

    private

      attr_reader :receipt

      def title
        "Payment receipt ##{receipt.id}"
      end

      def draw_masthead(pdf)
        pdf.text title, size: 17, style: :bold, color: Statement::INK
        if (notice = status_notice)
          pdf.move_down 8
          pdf.text notice, size: 10, style: :bold, color: Statement::INK
        end
        pdf.move_down 10
        draw_rule(pdf)
      end

      # Says in words what became of the receipt, the way its page does.
      def status_notice
        if receipt.superseded?
          "This receipt has been corrected and replaced by receipt ##{receipt.superseded_by_id}."
        elsif receipt.voided?
          "This receipt has been voided and is no longer active."
        elsif (original = receipt.superseded_receipt)
          "This receipt replaces receipt ##{original.id}."
        end
      end

      def draw_details(pdf)
        draw_rows(pdf, payment_rows, bold_first: true)
        draw_memo(pdf, Export.text(receipt.memo)) if receipt.memo.present?
        if (place = place_label)
          draw_rows(pdf, [ [ "Property and unit", place ] ])
        end
      end

      def draw_rows(pdf, rows, bold_first: false)
        options = {
          width: pdf.bounds.width,
          column_widths: { 0 => LABEL_WIDTH, 1 => pdf.bounds.width - LABEL_WIDTH },
          cell_style: {
            size: 10,
            text_color: Statement::INK,
            borders: Statement::ROW_BORDERS,
            border_width: 0.5,
            border_color: Statement::HAIRLINE,
            padding: [ ROW_PADDING, 0, ROW_PADDING, 0 ]
          }
        }

        pdf.table(rows, options) do |table|
          table.row(0).font_style = :bold if bold_first
          table.column(0).font_style = :normal
          table.column(0).text_color = Statement::MUTED
          table.column(1).align = :right
        end
      end

      def payment_rows
        rows = [
          [ "Amount", Export.money(receipt.amount_cents) ],
          [ "Payment date", receipt.received_on.strftime("%B %-d, %Y") ],
          [ "Payer", Export.text(payer_name) ],
          [ "Method", Export.text(PaymentMethodsHelper.payment_method_label(receipt.payment_method)) ]
        ]
        rows << [ "Reference", Export.text(receipt.external_reference) ] if receipt.external_reference.present?
        rows
      end

      # Draws the memo as flowing text. A table cell cannot run past the end
      # of a page, and a memo has no length limit.
      def draw_memo(pdf, memo)
        pdf.move_down ROW_PADDING + CELL_TEXT_DROP
        pdf.float { pdf.text "Memo", size: 10, color: Statement::MUTED }
        pdf.indent(LABEL_WIDTH) do
          pdf.text memo, size: 10, color: Statement::INK, align: :right
        end
        pdf.move_down ROW_PADDING - CELL_TEXT_DROP
        pdf.line_width 0.5
        pdf.stroke_color Statement::HAIRLINE
        pdf.stroke_horizontal_rule
      end

      def payer_name
        receipt.payer_party&.display_name.presence || "Unknown payer"
      end

      def place_label
        tenancy = receipt.tenancy
        return unless tenancy

        [ tenancy.property&.address, tenancy.rentable_unit&.display_name ].filter_map { |part| Export.text(part).presence }.join(" · ").presence
      end

      def draw_footnote(pdf)
        pdf.move_down 16
        pdf.text "Generated #{Export.long_date(Date.current)} by Yanushi.", size: 8, color: Statement::MUTED
      end

      def draw_rule(pdf)
        pdf.stroke_color Statement::HAIRLINE
        pdf.stroke_horizontal_rule
        pdf.move_down 4
      end
  end
end
