# Gives the documents the app hands to people outside it one look: a
# letterhead naming the landlord, the same type and colors, and a footer on
# every page.
module PdfLayout
  PAGE_MARGIN = 48
  # A letter page is 612 points wide. Half of what the margins leave is 258.
  HALF_WIDTH = 258
  INK = "1C1917".freeze       # stone-900
  MUTED = "57534E".freeze     # stone-600
  HAIRLINE = "D6D3D1".freeze  # stone-300
  PANEL = "F5F5F4".freeze     # stone-100
  NO_BORDERS = [] # : Array[Symbol]
  ROW_BORDERS = [ :bottom ].freeze

  private

    def new_document(title)
      Prawn::Document.new({ page_size: "LETTER", margin: PAGE_MARGIN, info: { Title: title } })
    end

    # Names the landlord on the left and the document on the right.
    def draw_letterhead(pdf, entity, title:, subtitle:)
      sender = [ "<b>#{markup(entity&.landlord_name || 'Landlord')}</b>" ]
      sender.concat((entity&.landlord_contact_lines || []).map { |line| small(line) })
      heading = [ "<font size='16'><b>#{markup(title)}</b></font>", small(subtitle) ]

      options = {
        width: pdf.bounds.width,
        column_widths: { 0 => HALF_WIDTH, 1 => pdf.bounds.width - HALF_WIDTH },
        cell_style: { size: 11, text_color: INK, borders: NO_BORDERS, padding: [ 0, 0, 0, 0 ], inline_format: true, leading: 2 }
      }
      pdf.table([ [ sender.join("\n"), heading.join("\n") ] ], options) do |table|
        table.column(1).align = :right
      end
      pdf.move_down 14
      draw_rule(pdf)
    end

    # Draws a shaded band for the one figure the reader came for: a small
    # label, the figure in large type, and a line that explains it.
    def draw_panel(pdf, headline:, caption:, label: nil)
      inner = pdf.bounds.width - 32
      lines = [] # : Array[[String, Hash[Symbol, untyped]]]
      lines << [ label, { size: 9, color: MUTED } ] if label
      lines << [ headline, { size: 22, style: :bold, color: INK } ]
      lines << [ caption, { size: 11, color: INK, leading: 2 } ]
      height = lines.sum { |text, options| pdf.height_of(text, { width: inner, size: options[:size], leading: options[:leading] || 0 }) } + 22 + ((lines.size - 1) * 3)

      top = pdf.cursor
      pdf.fill_color PANEL
      pdf.fill_rounded_rectangle [ 0, top ], pdf.bounds.width, height, 6
      pdf.fill_color INK
      pdf.bounding_box([ 16, top - 14 ], width: inner) do
        lines.each do |text, options|
          pdf.text text, options
          pdf.move_down 3
        end
      end
      pdf.move_cursor_to top - height - 18
    end

    def draw_heading(pdf, text)
      pdf.text text, size: 11, style: :bold, color: INK
      pdf.move_down 6
    end

    def draw_rule(pdf)
      pdf.line_width 0.5
      pdf.stroke_color HAIRLINE
      pdf.stroke_horizontal_rule
      pdf.move_down 14
    end

    # Prints who prepared the document and the page number on every page.
    def draw_footer(pdf, entity)
      prepared = "#{printable(entity&.landlord_name || 'Landlord')} · Prepared #{Date.current.strftime('%b %-d, %Y')}"
      pdf.number_pages(prepared, { at: [ 0, -20 ], width: pdf.bounds.width - 90, size: 8, color: MUTED })
      pdf.number_pages("Page <page> of <total>", { at: [ pdf.bounds.width - 90, -20 ], width: 90, align: :right, size: 8, color: MUTED })
    end

    # Makes text safe to draw: letters the built-in fonts have, and no
    # characters the inline formatter would read as tags.
    def markup(value)
      printable(value).gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;")
    end

    def small(value)
      "<font size='9'><color rgb='#{MUTED}'>#{markup(value)}</color></font>"
    end

    def printable(value)
      Tenancies::StatementExport.text(value)
    end
end
