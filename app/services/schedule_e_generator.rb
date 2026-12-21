# Generates a filled IRS Schedule E (Form 1040) PDF for a single property
# or an entire multi-property portfolio for a given tax year.
#
# Usage:
#   pdf_bytes = ScheduleEGenerator.new(property, 2025).call
#   pdf_bytes = ScheduleEGenerator.for_portfolio(entity, 2025).call
class ScheduleEGenerator
  MAP_2023_PRESENT = TaxReporting::ScheduleEPdfFieldMap.for(2023, column: 0).freeze

  # Maps Expense model categories to Schedule E line item keys.
  CATEGORY_TO_FIELD = {
    "advertising"              => :advertising,
    "auto_and_travel"          => :auto_and_travel,
    "cleaning_and_maintenance" => :cleaning_and_maintenance,
    "commissions"              => :commissions,
    "insurance"                => :insurance,
    "legal_and_professional"   => :legal_and_other_professional_fees,
    "management"               => :management_fees,
    "mortgage_interest"        => :mortgage_interest,
    "other_interest"           => :other_interest,
    "repairs"                  => :repairs,
    "supplies"                 => :supplies,
    "taxes"                    => :taxes,
    "utilities"                => :utilities,
    "depreciation_expense"     => :depreciation_expense,
    "other"                    => :other
  }.freeze

  class TemplateMissingError < StandardError; end
  class TaxProfileRequiredError < StandardError; end
  class TaxReviewRequiredError < StandardError; end

  def self.template_available?(year)
    path = Rails.root.join("app/assets/pdfs/f1040se--#{year.to_i}.pdf")
    File.exist?(path)
  end

  def self.for_portfolio(entity, year = Date.current.year)
    properties = entity.properties.order(:address, :id).to_a
    new(properties, year)
  end

  def initialize(properties_or_property, year = Date.current.year)
    case properties_or_property
    when Property
      @portfolio_mode = false
      @properties = [ properties_or_property ]
    else
      @portfolio_mode = true
      @properties = properties_or_property.to_a
    end
    @property = @properties.first
    @tax_year_obj = TaxReporting::TaxYear.parse(year, default: Date.current.year) || TaxReporting::TaxYear.new(Date.current.year)
    @year = @tax_year_obj.to_i
    @results_by_property_id = {} # : Hash[Integer, TaxReporting::ScheduleEResult]
    @expenses_by_property_id = {} # : Hash[Integer, Hash[String, BigDecimal]]
  end

  def call
    raise ArgumentError, "At least one property is required to generate Schedule E PDF" if @properties.empty?

    validate_readiness!

    require "hexapdf"

    chunks = @properties.each_slice(3).to_a
    doc = HexaPDF::Document.open(template_path)
    doc.acro_form.delete(:XFA)

    statement_entries = [] # : Array[Hash[Symbol, untyped]]

    chunks.each_with_index do |chunk, chunk_idx|
      target_doc = if chunk_idx.zero?
        doc
      else
        cont_doc = HexaPDF::Document.open(template_path)
        cont_doc.acro_form.delete(:XFA)
        cont_doc
      end

      fill_page_chunk(target_doc.acro_form, chunk, chunk_idx, include_portfolio_totals: @portfolio_mode && chunk_idx.zero?, statement_entries: statement_entries)

      next if chunk_idx.zero?

      target_doc.acro_form.root_fields.each { |rf| rf[:T] = "continuation_#{chunk_idx}" }
      doc.pages.insert(chunk_idx, doc.import(target_doc.pages[0]))
      target_doc.acro_form.root_fields.each do |rf|
        doc.acro_form[:Fields] << doc.import(rf)
      end
    end

    append_other_expenses_statement(doc, statement_entries) if statement_entries.any?

    io = StringIO.new("".b)
    doc.write(io)
    io.string
  end

  private

    def validate_readiness!
      @properties.each do |prop|
        result = result_for(prop)
        unless result.tax_profile_configured?
          raise TaxProfileRequiredError, "Tax classification must be configured for #{@year} before generating Schedule E PDF"
        end
        if result.unresolved_review_items.any?
          raise TaxReviewRequiredError, "Schedule E PDF cannot be generated while #{result.unresolved_review_items.size} unresolved review item(s) exist for #{prop.address} in #{@year}"
        end
      end
    end

    def fill_page_chunk(form, chunk, chunk_idx, include_portfolio_totals:, statement_entries:)
      summary_map = TaxReporting::ScheduleEPdfFieldMap.summary_for(@year)
      other_type_descriptions = [] # : Array[String]
      page_line19_items = [] # : Array[Hash[Symbol, untyped]]

      chunk.each_with_index do |prop, col_idx|
        global_idx = (chunk_idx * 3) + col_idx
        label = TaxReporting::ScheduleEPdfFieldMap.column_label(global_idx)
        col_map = TaxReporting::ScheduleEPdfFieldMap.for(@year, column: col_idx)
        result = result_for(prop)
        profile = result.tax_profile

        fill_property_column_info(form, col_map, prop, profile, label, other_type_descriptions)
        rounded_rents = fill_property_column_income(form, col_map, result)
        rounded_expenses_total = fill_property_column_expenses(form, col_map, prop, result)
        fill_property_column_net(form, col_map, rounded_rents, rounded_expenses_total)

        exp_cats = expenses_by_category_for(prop)
        if exp_cats["other"]&.nonzero? || result.other_expense_details.any?
          page_line19_items << { label: label, property: prop, result: result }
        end
      end

      if other_type_descriptions.any?
        set_field_by_name(form, summary_map[:other_type_description], other_type_descriptions.uniq.join("; "))
      end

      handle_page_line_19(form, summary_map, page_line19_items, statement_entries)
      fill_portfolio_summary_totals(form, summary_map) if include_portfolio_totals
    end

    def fill_property_column_info(form, col_map, prop, profile, label, other_type_descriptions)
      set_field_on(form, col_map, :property_address, prop.address)
      return unless profile

      set_field_on(form, col_map, :property_type, profile.schedule_e_code.to_s)
      other_desc = profile.other_description
      if profile.schedule_e_code == 8 && other_desc.present?
        if @portfolio_mode && @properties.many?
          other_type_descriptions << "#{label}: #{other_desc}"
        else
          other_type_descriptions << other_desc
        end
      end

      set_field_on(form, col_map, :fair_rental_days, profile.fair_rental_days.to_s) if profile.fair_rental_days.present?
      set_field_on(form, col_map, :personal_use_days, profile.personal_use_days.to_s) if profile.personal_use_days.present?
      set_checkbox_on(form, col_map, :qjv) if profile.qjv?
    end

    def fill_property_column_income(form, col_map, result)
      rounded_rents = round_dollars(result.rents_received)
      set_field_on(form, col_map, :rents_received, rounded_rents.to_s)
      rounded_rents
    end

    def fill_property_column_expenses(form, col_map, prop, _result)
      total = 0
      expenses_by_category_for(prop).each do |category, amount|
        field_key = CATEGORY_TO_FIELD[category]
        next unless field_key
        next if category == "depreciation_expense" && amount.zero?

        rounded = round_dollars(amount)
        total += rounded
        set_field_on(form, col_map, field_key, rounded.to_s)
      end
      set_field_on(form, col_map, :total_expenses, total.to_s)
      total
    end

    # Line 21 is the accounting result. Line 22 is the loss allowed after the
    # Form 8582 passive-loss limits, which Yanushi doesn't calculate, so it is
    # left blank for the filer to complete.
    def fill_property_column_net(form, col_map, rounded_rents, rounded_expenses_total)
      net = rounded_rents - rounded_expenses_total
      set_field_on(form, col_map, :net_income, net.to_s)
    end

    def handle_page_line_19(form, summary_map, page_line19_items, statement_entries)
      return if page_line19_items.empty?

      if page_line19_items.one?
        item = page_line19_items.first
        descriptions = item[:result].other_expense_details.map(&:description).map(&:presence).compact.uniq
        return if descriptions.empty?

        joined = descriptions.join(", ")
        if joined.length <= 36
          set_field_by_name(form, summary_map[:line_19_description], joined)
          return
        end
      end

      set_field_by_name(form, summary_map[:line_19_description], "See attached statement")
      page_line19_items.each do |item|
        item[:result].other_expense_details.each do |detail|
          statement_entries << {
            property_label: item[:label],
            property_address: item[:property].address,
            detail: detail
          }
        end
      end
    end

    def fill_portfolio_summary_totals(form, summary_map)
      total_rents = 0
      total_mortgage = 0
      total_depreciation = 0
      total_expenses = 0
      total_gains = 0
      total_losses = 0

      @properties.each do |prop|
        result = result_for(prop)
        cats = expenses_by_category_for(prop)

        rents = round_dollars(result.rents_received)
        prop_expenses = cats.sum do |category, amount|
          next 0 unless CATEGORY_TO_FIELD.key?(category)
          next 0 if category == "depreciation_expense" && amount.zero?

          round_dollars(amount)
        end

        net = rents - prop_expenses
        total_rents += rents
        total_mortgage += round_dollars(cats["mortgage_interest"] || 0)
        total_depreciation += round_dollars(cats["depreciation_expense"] || 0)
        total_expenses += prop_expenses
        if net.positive?
          total_gains += net
        elsif net.negative?
          total_losses += net
        end
      end

      set_field_by_name(form, summary_map[:line_23a], total_rents.to_s)
      set_field_by_name(form, summary_map[:line_23c], total_mortgage.to_s)
      set_field_by_name(form, summary_map[:line_23d], total_depreciation.to_s) if total_depreciation.nonzero?
      set_field_by_name(form, summary_map[:line_23e], total_expenses.to_s)
      set_field_by_name(form, summary_map[:line_24], total_gains.to_s)
      # Lines 25 and 26 depend on each property's Line 22, the loss allowed
      # after Form 8582. With any loss they are left for the filer.
      return if total_losses.negative?

      set_field_by_name(form, summary_map[:line_25], total_losses.to_s)
      set_field_by_name(form, summary_map[:line_26], (total_gains + total_losses).to_s)
    end

    def append_other_expenses_statement(doc, statement_entries)
      grand_total_cents = statement_entries.sum { |e| e[:detail].amount_cents.to_i }
      items_per_page = 25
      chunks = statement_entries.each_slice(items_per_page).to_a
      total_pages = chunks.size

      chunks.each_with_index do |chunk, page_index|
        page = doc.pages.add([ 0, 0, 612, 792 ])
        canvas = page.canvas

        canvas.font("Helvetica", size: 14)
        canvas.text("Schedule E (Form 1040) — Supplemental Statement", at: [ 54, 720 ])

        canvas.font("Helvetica", size: 9)
        canvas.text("Page #{page_index + 1} of #{total_pages}", at: [ 490, 720 ])

        canvas.font("Helvetica", size: 10)
        canvas.text("Tax Year: #{@year}", at: [ 54, 700 ])
        if @properties.one?
          canvas.text("Property: #{@properties.first.address}", at: [ 54, 685 ])
        else
          canvas.text("Properties: #{@properties.size} rental properties (Columns A–#{TaxReporting::ScheduleEPdfFieldMap.column_label(@properties.size - 1)})", at: [ 54, 685 ])
        end
        canvas.text("Line 19 — Other Expenses Detail", at: [ 54, 665 ])

        canvas.stroke_color(180, 180, 180)
        canvas.line(54, 655, 558, 655).stroke

        canvas.font("Helvetica", variant: :bold, size: 9)
        canvas.text("Prop", at: [ 54, 642 ])
        canvas.text("Date", at: [ 92, 642 ])
        canvas.text("Description", at: [ 175, 642 ])
        canvas.text("Amount", at: [ 490, 642 ])
        canvas.line(54, 634, 558, 634).stroke

        y = 618
        chunk.each do |entry|
          detail = entry[:detail]
          amount_cents = detail.amount_cents.to_i
          prop_text = entry[:property_label].to_s
          date_str = detail.occurred_on.strftime("%b %-d, %Y")
          desc_prefix = @properties.many? ? "#{entry[:property_address].truncate(20)}: " : ""
          desc_str = "#{desc_prefix}#{detail.description}".truncate(54)
          amt_str = "$%.2f" % (amount_cents / 100.0)

          canvas.font("Helvetica", size: 9)
          canvas.text(prop_text, at: [ 54, y ])
          canvas.text(date_str, at: [ 92, y ])
          canvas.text(desc_str, at: [ 175, y ])
          canvas.text(amt_str, at: [ 490, y ])
          y -= 18
        end

        canvas.line(54, y + 4, 558, y + 4).stroke
        y -= 14

        if page_index == total_pages - 1
          total_str = "$%.2f" % (grand_total_cents / 100.0)
          canvas.font("Helvetica", variant: :bold, size: 9)
          canvas.text("Total Line 19 Other Expenses (rounded to Line 19 on form):", at: [ 175, y ])
          canvas.text(total_str, at: [ 490, y ])
        else
          canvas.font("Helvetica", variant: :italic, size: 9)
          canvas.text("(Continued on next page...)", at: [ 175, y ])
        end
      end
    end

    def set_field_on(form, map, key, value)
      set_field_by_name(form, map[key], value)
    end

    def set_field(form, key, value)
      set_field_on(form, field_map, key, value)
    end

    def set_field_by_name(form, field_name, value)
      return unless field_name

      field = form.field_by_name(field_name)
      return unless field

      field.field_value = value.to_s
    rescue HexaPDF::Error => e
      Rails.logger.warn("ScheduleEGenerator: Could not set #{field_name}: #{e.message}")
    end

    def set_checkbox_on(form, map, key)
      field_name = map[key]
      return unless field_name

      field = form.field_by_name(field_name)
      return unless field

      if field.field_type == :Btn
        on_val = field.allowed_values.first || :"1"
        field.field_value = on_val
      else
        field.field_value = "X"
      end
    rescue HexaPDF::Error => e
      Rails.logger.warn("ScheduleEGenerator: Could not check #{field_name}: #{e.message}")
    end

    def field_map
      @field_map ||= TaxReporting::ScheduleEPdfFieldMap.for(@year, column: 0)
    end

    def template_path
      path = Rails.root.join("app/assets/pdfs/f1040se--#{@year}.pdf")
      return path if File.exist?(path)

      raise TemplateMissingError, "No Schedule E PDF template found for year #{@year}"
    end

    def round_dollars(amount)
      BigDecimal(amount.to_s).round(0, BigDecimal::ROUND_HALF_UP).to_i
    end

    def result_for(prop)
      return schedule_e_result if prop.id == @property&.id && instance_variable_defined?(:@schedule_e_result)

      @results_by_property_id[prop.id] ||= TaxReporting::ScheduleEQuery.call(property: prop, tax_year: @year)
    end

    def schedule_e_result
      @schedule_e_result ||= TaxReporting::ScheduleEQuery.call(property: @property, tax_year: @year)
    end

    def expenses_by_category_for(prop)
      return expenses_by_category if prop.id == @property&.id && !@portfolio_mode

      @expenses_by_property_id[prop.id] ||= result_for(prop).expenses_by_category_cents.transform_keys(&:to_s).transform_values do |cents|
        BigDecimal(cents.to_s) / 100
      end
    end

    def expenses_by_category
      @expenses_by_category ||= schedule_e_result.expenses_by_category_cents.transform_keys(&:to_s).transform_values do |cents|
        BigDecimal(cents.to_s) / 100
      end
    end
end
