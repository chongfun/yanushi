module TaxReporting
  class ScheduleEPdfFieldMap
    PAGE_PREFIX = "topmostSubform[0].Page1[0].".freeze
    ROWS = %w[RowA RowB RowC].freeze
    LOWER_COLS = %w[a b c].freeze

    EXPENSE_LINE_BASES_2019_PLUS = {
      advertising:                       [ 5, 22 ],
      auto_and_travel:                   [ 6, 25 ],
      cleaning_and_maintenance:          [ 7, 28 ],
      commissions:                       [ 8, 31 ],
      insurance:                         [ 9, 34 ],
      legal_and_other_professional_fees: [ 10, 37 ],
      management_fees:                   [ 11, 40 ],
      mortgage_interest:                 [ 12, 43 ],
      other_interest:                    [ 13, 46 ],
      repairs:                           [ 14, 49 ],
      supplies:                          [ 15, 52 ],
      taxes:                             [ 16, 55 ],
      utilities:                         [ 17, 58 ],
      depreciation_expense:              [ 18, 61 ]
    }
    EXPENSE_LINE_BASES_2019_PLUS.freeze

    EXPENSE_LINE_BASES_2016_2018 = {
      advertising:                       [ 5, 28 ],
      auto_and_travel:                   [ 6, 34 ],
      cleaning_and_maintenance:          [ 7, 40 ],
      commissions:                       [ 8, 46 ],
      insurance:                         [ 9, 52 ],
      legal_and_other_professional_fees: [ 10, 58 ],
      management_fees:                   [ 11, 64 ],
      mortgage_interest:                 [ 12, 70 ],
      other_interest:                    [ 13, 76 ],
      repairs:                           [ 14, 82 ],
      supplies:                          [ 15, 88 ],
      taxes:                             [ 16, 94 ],
      utilities:                         [ 17, 100 ],
      depreciation_expense:              [ 18, 106 ]
    }
    EXPENSE_LINE_BASES_2016_2018.freeze

    EXPENSE_COLS_2011_2015 = {
      advertising:                       [ 5,  %w[p1-t516 p1-t518 p1-t600] ],
      auto_and_travel:                   [ 6,  %w[p1-t33 p1-t35 p1-t601] ],
      cleaning_and_maintenance:          [ 7,  %w[p1-t39 p1-t41 p1-t602] ],
      commissions:                       [ 8,  %w[p1-t45 p1-t47 p1-t603] ],
      insurance:                         [ 9,  %w[p1-t51 p1-t53 p1-t604] ],
      legal_and_other_professional_fees: [ 10, %w[p1-t57 p1-t59 p1-t605] ],
      management_fees:                   [ 11, %w[p1-t63 p1-t65 p1-t606] ],
      mortgage_interest:                 [ 12, %w[p1-t69 p1-t71 p1-t607] ],
      other_interest:                    [ 13, %w[p1-t77 p1-t79 p1-t608] ],
      repairs:                           [ 14, %w[p1-t83 p1-t85 p1-t609] ],
      supplies:                          [ 15, %w[p1-t89 p1-t91 p1-t610] ],
      taxes:                             [ 16, %w[p1-t95 p1-t97 p1-t611] ],
      utilities:                         [ 17, %w[p1-t101 p1-t103 p1-t612] ],
      depreciation_expense:              [ 18, %w[p1-t150 p1-t152 p1-t613] ]
    }
    EXPENSE_COLS_2011_2015.freeze

    def self.for(year, column: 0)
      new(year.to_i).fields_for_column(column)
    end

    def self.summary_for(year)
      new(year.to_i).summary_fields
    end

    def self.column_label(index)
      raise ArgumentError, "Column index must be >= 0" if index.negative?

      ("A".ord + index).chr
    end

    def initialize(year)
      @year = year.to_i
    end

    def fields_for_column(column)
      raise ArgumentError, "Column index must be 0, 1, or 2" unless (0..2).cover?(column)

      summary_fields.merge(property_fields(column))
    end

    def summary_fields
      case @year
      when 2022
        modern_summary_fields(zero_pad: true)
      when 2019..Float::INFINITY
        modern_summary_fields(zero_pad: false)
      when 2016..2018
        summary_2016_2018
      when 2012..2015
        summary_2012_2015
      when 2011
        summary_2011
      else
        modern_summary_fields(zero_pad: false)
      end
    end

    private

      def property_fields(col)
        case @year
        when 2022
          modern_property_fields(col, zero_pad: true, legacy_tables: false)
        when 2019..2021
          modern_property_fields(col, zero_pad: false, legacy_tables: true)
        when 2016..2018
          property_fields_2016_2018(col)
        when 2011..2015
          property_fields_2011_2015(col)
        else
          modern_property_fields(col, zero_pad: false, legacy_tables: false)
        end
      end

      def modern_summary_fields(zero_pad:)
        {
          name:                   f_field(zero_pad ? 1 : "1", zero_pad: zero_pad),
          ssn:                    f_field(zero_pad ? 2 : "2", zero_pad: zero_pad),
          other_type_description: f_name("f1_15[0]"),
          line_19_description:    f_name("Table_Expenses[0].Line19[0].f1_64[0]"),
          line_23a:               f_name("f1_77[0]"),
          line_23b:               f_name("f1_78[0]"),
          line_23c:               f_name("f1_79[0]"),
          line_23d:               f_name("f1_80[0]"),
          line_23e:               f_name("f1_81[0]"),
          line_24:                f_name("f1_82[0]"),
          line_25:                f_name("f1_83[0]"),
          line_26:                f_name("f1_84[0]")
        }
      end

      def summary_2016_2018
        {
          name:                   f_name("f1_1[0]"),
          ssn:                    f_name("f1_2[0]"),
          other_type_description: f_name("f1_15[0]"),
          line_19_description:    f_name("Table_Expenses[0].Line19[0].f1_112[0]"),
          line_23a:               f_name("f1_137[0]"),
          line_23b:               f_name("f1_139[0]"),
          line_23c:               f_name("f1_141[0]"),
          line_23d:               f_name("f1_143[0]"),
          line_23e:               f_name("f1_145[0]"),
          line_24:                f_name("f1_147[0]"),
          line_25:                f_name("f1_149[0]"),
          line_26:                f_name("f1_151[0]")
        }
      end

      def summary_2012_2015
        {
          name:                   f_name("p1-t1[0]"),
          ssn:                    f_name("p1-t2[0]"),
          other_type_description: f_name("p1-t515[0]"),
          line_19_description:    f_name("Pg1Table3[0].Line19[0].p1-t107[0]"),
          line_23a:               f_name("p1-t505[0]"),
          line_23b:               f_name("p1-t176[0]"),
          line_23c:               f_name("p1-t508[0]"),
          line_23d:               f_name("p1-t510[0]"),
          line_23e:               f_name("p1-t512[0]"),
          line_24:                f_name("p1-t507[0]"),
          line_25:                f_name("p1-t178[0]"),
          line_26:                f_name("p1-t180[0]")
        }
      end

      def summary_2011
        {
          name:                   f_name("p1-t1[0]"),
          ssn:                    f_name("p1-t2[0]"),
          other_type_description: f_name("p1-t515[0]"),
          line_19_description:    f_name("Pg1Table3[0].Line19[0].p1-t107[0]"),
          line_23a:               f_name("p1-t501[0]"),
          line_23b:               f_name("p1-t503[0]"),
          line_23c:               f_name("p1-t508[0]"),
          line_23d:               f_name("p1-t510[0]"),
          line_23e:               f_name("p1-t512[0]"),
          line_24:                f_name("p1-t507[0]"),
          line_25:                f_name("p1-t178[0]"),
          line_26:                f_name("p1-t180[0]")
        }
      end

      def modern_property_fields(col, zero_pad:, legacy_tables:)
        row = ROWS.fetch(col)
        t1a_prefix = legacy_tables ? "Line1[0].Table1a[0]" : "Table_Line1a[0]"
        t1b_prefix = legacy_tables ? "Line1[0].Table1b[0]" : "Table_Line1b[0]"
        l3_prefix  = legacy_tables ? "Table_Income[0].Income[0].Line3[0]" : "Table_Income[0].Line3[0]"

        map = {
          property_address:  f_name("#{t1a_prefix}.#{row}[0].#{f_token(3 + col, zero_pad)}"),
          property_type:     f_name("#{t1b_prefix}.#{row}[0].#{f_token(6 + col, zero_pad)}"),
          fair_rental_days:  f_name("Table_Line2[0].#{row}[0].#{f_token(9 + (col * 2), zero_pad)}"),
          personal_use_days: f_name("Table_Line2[0].#{row}[0].#{f_token(10 + (col * 2), zero_pad)}"),
          qjv:               f_name("Table_Line2[0].#{row}[0].c1_#{3 + col}[0]"),
          rents_received:    f_name("#{l3_prefix}.f1_#{16 + col}[0]"),
          other:             f_name("Table_Expenses[0].Line19[0].f1_#{65 + col}[0]"),
          total_expenses:    f_name("Table_Expenses[0].Line20[0].f1_#{68 + col}[0]"),
          net_income:        f_name("Table_Expenses[0].Line21[0].f1_#{71 + col}[0]"),
          net_loss:          f_name("Table_Expenses[0].Line22[0].f1_#{74 + col}[0]")
        }

        EXPENSE_LINE_BASES_2019_PLUS.each do |key, (line_num, base_num)|
          map[key] = f_name("Table_Expenses[0].Line#{line_num}[0].f1_#{base_num + col}[0]")
        end

        map
      end

      def property_fields_2016_2018(col)
        row = ROWS.fetch(col)
        step = col * 2

        map = {
          property_address:  f_name("Line1[0].Table1a[0].#{row}[0].f1_#{3 + col}[0]"),
          property_type:     f_name("Line1[0].Table1b[0].#{row}[0].f1_#{6 + col}[0]"),
          fair_rental_days:  f_name("Table_Line2[0].#{row}[0].f1_#{9 + step}[0]"),
          personal_use_days: f_name("Table_Line2[0].#{row}[0].f1_#{10 + step}[0]"),
          qjv:               f_name("Table_Line2[0].#{row}[0].c1_#{3 + col}[0]"),
          rents_received:    f_name("Table_Income[0].Income[0].Line3[0].f1_#{16 + step}[0]"),
          other:             f_name("Table_Expenses[0].Line19[0].f1_#{113 + step}[0]"),
          total_expenses:    f_name("Table_Expenses[0].Line20[0].f1_#{119 + step}[0]"),
          net_income:        f_name("Table_Expenses[0].Line21[0].f1_#{125 + step}[0]"),
          net_loss:          f_name("Table_Expenses[0].Line22[0].f1_#{131 + step}[0]")
        }

        EXPENSE_LINE_BASES_2016_2018.each do |key, (line_num, base_num)|
          map[key] = f_name("Table_Expenses[0].Line#{line_num}[0].f1_#{base_num + step}[0]")
        end

        map
      end

      def property_fields_2011_2015(col)
        lower = LOWER_COLS.fetch(col)
        addr_tok = %w[p1-t5 p1-t7 p1-t9].fetch(col)
        l2_days_a = %w[p1-cb5 p1-cb8 p1-cb11].fetch(col)
        l2_days_b = %w[p1-cb6 p1-cb9 p1-cb12].fetch(col)
        l3_tok = %w[p1-t11 p1-t13 p1-t15].fetch(col)

        qjv_field = if @year <= 2012
          f_name("Table_Line2[0].#{lower}[0].#{%w[p1-cb7 p1-cb10 p1-cb13].fetch(col)}[0]")
        else
          f_name("Table_Line2[0].#{lower}[0].c1_02_0_[0]")
        end

        if @year == 2011
          type_tok = %w[p1-t6 p1-t8 p1-t10].fetch(col)
          addr_field = f_name("Pg1Table1[0].#{lower}[0].#{addr_tok}[0]")
          type_field = f_name("Pg1Table1[0].#{lower}[0].#{type_tok}[0]")
          rents_field = f_name("Pg1Table2[0].Line3a[0].#{l3_tok}[0]")
          other_tok = %w[p1-t108 p1-t110 p1-t614].fetch(col)
        else
          type_tok = %w[p1-t52 p1-t72 p1-t92].fetch(col)
          addr_field = f_name("Line1[0].Pg1Table1a[0].#{lower}[0].#{addr_tok}[0]")
          type_field = f_name("Line1[0].Pg1Table1b[0].#{lower}[0].#{type_tok}[0]")
          rents_path = case @year
          when 2012 then "Pg1Table2[0].Line3[0]"
          when 2013 then "Pg1Table2[0].#subform[1].Line3[1]"
          else           "Pg1Table2[0].#subform[1].Line3[0]"
          end
          rents_field = f_name("#{rents_path}.#{l3_tok}[0]")
          other_tok = %w[p1-t510 p1-t110 p1-t614].fetch(col)
        end

        map = {
          property_address:  addr_field,
          property_type:     type_field,
          fair_rental_days:  f_name("Table_Line2[0].#{lower}[0].#{l2_days_a}[0]"),
          personal_use_days: f_name("Table_Line2[0].#{lower}[0].#{l2_days_b}[0]"),
          qjv:               qjv_field,
          rents_received:    rents_field,
          other:             f_name("Pg1Table3[0].Line19[0].#{other_tok}[0]"),
          total_expenses:    f_name("Pg1Table3[0].Line20[0].#{%w[p1-t158 p1-t160 p1-t615].fetch(col)}[0]"),
          net_income:        f_name("Pg1Table3[0].Line21[0].#{%w[p1-t164 p1-t166 p1-t616].fetch(col)}[0]"),
          net_loss:          f_name("Pg1Table3[0].Line22[0].#{%w[p1-t170 p1-t172 p1-t617].fetch(col)}[0]")
        }

        EXPENSE_COLS_2011_2015.each do |key, (line_num, cols)|
          map[key] = f_name("Pg1Table3[0].Line#{line_num}[0].#{cols.fetch(col)}[0]")
        end

        map
      end

      def f_field(num, zero_pad:)
        num_int = num.to_i
        token = zero_pad && num_int < 10 ? format("f1_0%d[0]", num_int) : "f1_#{num_int}[0]"
        f_name(token)
      end

      def f_token(num, zero_pad)
        zero_pad && num < 10 ? format("f1_0%d[0]", num) : "f1_#{num}[0]"
      end

      def f_name(suffix)
        "#{PAGE_PREFIX}#{suffix}"
      end
  end
end
