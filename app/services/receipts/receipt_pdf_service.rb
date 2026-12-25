module Receipts
  # Draws the payment receipt a tenant or a landlord can keep on file. It
  # leads with the amount and a sentence saying who paid it, when and how,
  # then lists the details under the landlord's letterhead.
  class ReceiptPdfService
    include PdfLayout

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
      pdf = new_document("Payment receipt ##{receipt.id}")
      draw_letterhead(pdf, entity, title: "Payment receipt", subtitle: "No. #{receipt.id}")
      draw_status(pdf)
      draw_panel(pdf, headline: Tenancies::StatementExport.money(receipt.amount_cents), caption: printable(payment_sentence))
      draw_details(pdf)
      draw_footer(pdf, entity)
      pdf.render
    end

    private

      attr_reader :receipt

      def entity
        receipt.entity
      end

      # Says in words what became of the receipt, the way its page does.
      def draw_status(pdf)
        notice = if receipt.superseded?
          "This receipt has been corrected and replaced by receipt ##{receipt.superseded_by_id}."
        elsif receipt.voided?
          "This receipt has been voided and is no longer active."
        elsif (original = receipt.superseded_receipt)
          "This receipt replaces receipt ##{original.id}."
        end
        return unless notice

        pdf.text notice, size: 11, style: :bold, color: INK
        pdf.move_down 12
      end

      def payment_sentence
        method = PaymentMethodsHelper.payment_method_label(receipt.payment_method)
        sentence = "Received from #{payer_name} on #{receipt.received_on.strftime('%B %-d, %Y')}"
        sentence += ", by #{method}" if method.present?
        "#{sentence}."
      end

      def draw_details(pdf)
        rows = [] # : Array[Array[String]]
        rows << [ "For", place_label.to_s ] if place_label
        rows << [ "Reference", printable(receipt.external_reference) ] if receipt.external_reference.present?
        rows << [ "Received by", printable(entity&.landlord_name || "Landlord") ]
        draw_rows(pdf, rows)
        draw_memo(pdf, printable(receipt.memo)) if receipt.memo.present?
      end

      def draw_rows(pdf, rows)
        options = {
          width: pdf.bounds.width,
          column_widths: { 0 => LABEL_WIDTH, 1 => pdf.bounds.width - LABEL_WIDTH },
          cell_style: {
            size: 10,
            text_color: INK,
            borders: ROW_BORDERS,
            border_width: 0.5,
            border_color: HAIRLINE,
            padding: [ ROW_PADDING, 0, ROW_PADDING, 0 ]
          }
        }

        pdf.table(rows, options) do |table|
          table.column(0).text_color = MUTED
          table.column(1).align = :right
        end
      end

      # Draws the memo as flowing text. A table cell cannot run past the end
      # of a page, and a memo has no length limit.
      def draw_memo(pdf, memo)
        pdf.move_down ROW_PADDING + CELL_TEXT_DROP
        pdf.float { pdf.text "Memo", size: 10, color: MUTED }
        pdf.indent(LABEL_WIDTH) do
          pdf.text memo, size: 10, color: INK, align: :right
        end
        pdf.move_down ROW_PADDING - CELL_TEXT_DROP
        pdf.line_width 0.5
        pdf.stroke_color HAIRLINE
        pdf.stroke_horizontal_rule
      end

      def payer_name
        receipt.payer_party&.display_name.presence || "an unknown payer"
      end

      def place_label
        tenancy = receipt.tenancy
        return unless tenancy

        [ tenancy.property&.address, tenancy.rentable_unit&.display_name ].filter_map { |part| printable(part).presence }.join(" · ").presence
      end
  end
end
