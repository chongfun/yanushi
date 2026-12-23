require "csv"

module ImportedTransactions
  module Parsers
    class Csv < Base
      DATE_HEADERS = [ "posting date", "transaction date", "date", "posted date", "post date" ].freeze
      DESCRIPTION_HEADERS = [ "description", "payee", "merchant", "sender", "name", "memo" ].freeze
      MEMO_HEADERS = [ "memo", "note", "notes", "details" ].freeze
      AMOUNT_HEADERS = [ "amount" ].freeze
      DEBIT_HEADERS = [ "debit", "withdrawal" ].freeze
      CREDIT_HEADERS = [ "credit", "deposit" ].freeze
      REFERENCE_HEADERS = [ "reference", "external reference", "transaction id", "fitid", "id" ].freeze
      # Check numbers belong to the account that wrote the check, so two
      # tenants can both pay with check 1001. Keep them as description text,
      # never as a unique transaction reference.
      CHECK_NUMBER_HEADERS = [ "check or slip #", "check number" ].freeze
      TYPE_HEADERS = [ "type", "payment method", "category" ].freeze

      def parse(raw_content)
        text = raw_content.to_s.dup
        text.force_encoding("UTF-8")
        return [ IngestionResult.failure(document_type: "csv_statement", raw_text: nil, error_message: "Invalid CSV encoding") ] unless text.valid_encoding?

        text = text.delete_prefix("\xEF\xBB\xBF")
        rows = ::CSV.parse(text, skip_blanks: true) || []
        return [] if rows.size < 2

        raw_headers = rows.first || []
        headers = raw_headers.map { |h| h.to_s.strip.downcase }
        return [] if headers.all?(&:empty?)

        results = [] # : Array[IngestionResult::parsed | IngestionResult::unparsed]
        rows.drop(1).each do |row|
          row_hash = {} # : Hash[String, String]
          headers.each_with_index do |header, idx|
            next if header.empty?

            row_hash[header] = row[idx].to_s.strip
          end

          direction, cents = extract_direction_and_cents(row_hash)
          next if direction.nil? || cents.nil? || cents.zero?

          occurred_on = extract_date(row_hash)
          raw_desc = first_present(row_hash, DESCRIPTION_HEADERS)
          memo = first_present(row_hash, MEMO_HEADERS)
          name = clean_name(raw_desc)
          check_number = first_present(row_hash, CHECK_NUMBER_HEADERS).presence
          bank_payer, bank_ref = parse_bank_description(raw_desc)
          check_label = "Check #{check_number}" if check_number && check_number != bank_ref
          description = [ name, clean_name(memo), check_label ].compact_blank.uniq.join(" — ").presence
          ref = first_present(row_hash, REFERENCE_HEADERS).presence || bank_ref
          raw_type = first_present(row_hash, TYPE_HEADERS)

          results << IngestionResult.success(
            document_type: "csv_statement",
            direction: direction,
            payment_method: infer_payment_method(raw_type, raw_desc),
            payer_name: direction == "inflow" ? (bank_payer || name) : nil,
            payer_username: nil,
            vendor_name: direction == "outflow" ? (name || description) : nil,
            description: description,
            amount_cents: cents,
            occurred_on: occurred_on,
            external_reference: ref,
            raw_text: row.compact.join(", ")
          )
        end

        results
      rescue ::CSV::MalformedCSVError => e
        [
          IngestionResult.failure(
            document_type: "csv_statement",
            raw_text: nil,
            error_message: "Malformed CSV: #{e.message}"
          )
        ]
      end

      private

        def first_present(row_hash, keys)
          keys.each do |k|
            val = row_hash[k]
            return val if val.present?
          end
          nil
        end

        def extract_direction_and_cents(row_hash)
          amount_str = first_present(row_hash, AMOUNT_HEADERS)
          if amount_str.present?
            signed = parse_signed_cents(amount_str)
            return [ nil, nil ] if signed.nil? || signed.zero?

            return [ signed.negative? ? "outflow" : "inflow", signed.abs ]
          end

          debit_str = first_present(row_hash, DEBIT_HEADERS)
          if debit_str.present?
            debit = parse_signed_cents(debit_str)
            return [ "outflow", debit.abs ] if debit && !debit.zero?
          end

          credit_str = first_present(row_hash, CREDIT_HEADERS)
          if credit_str.present?
            credit = parse_signed_cents(credit_str)
            return [ "inflow", credit.abs ] if credit && !credit.zero?
          end

          [ nil, nil ]
        end

        def extract_date(row_hash)
          date_str = first_present(row_hash, DATE_HEADERS)
          return nil if date_str.blank?

          if date_str.match?(/\A\d{1,2}\/\d{1,2}\/\d{4}\z/)
            Date.strptime(date_str, "%m/%d/%Y")
          elsif date_str.match?(/\A\d{4}-\d{2}-\d{2}\z/)
            Date.iso8601(date_str)
          else
            parse_date(date_str)
          end
        rescue Date::Error
          nil
        end

        def parse_signed_cents(text)
          cleaned = text.to_s.strip
          negative = false
          if cleaned.start_with?("(") && cleaned.end_with?(")")
            negative = true
            cleaned = cleaned[1..-2].to_s
          end
          cleaned = cleaned.gsub(/[\$,\s]/, "")
          return nil unless cleaned.match?(/\A[+-]?\d+(\.\d+)?\z/)

          val = (BigDecimal(cleaned) * 100).round.to_i
          negative ? -val.abs : val
        rescue ArgumentError
          nil
        end

        # Bank exports such as Chase CSV put the sender inside a longer
        # description ("Zelle Payment From Arthur Dent Pnc999"). Pull out the
        # sender's name, as the Chase PDF parser does, so it can match a party,
        # and the Zelle confirmation number that ends the text. The full text
        # stays in the description.
        def parse_bank_description(raw_desc)
          text = raw_desc.to_s.squish
          if (zelle = text.match(/\AZelle Payment From\s+(.+)\z/i))
            tokens = zelle[1].to_s.split
            confirmation = tokens.pop if tokens.size > 1 && tokens.last.to_s.match?(/\d/)
            [ clean_name(tokens.join(" ")).presence, confirmation ]
          elsif (p2p = text.match(/\bP2P\s+(.+?)\s+Web ID:/i))
            [ clean_name(p2p[1].to_s).presence, nil ]
          else
            [ nil, nil ]
          end
        end

        def infer_payment_method(raw_type, raw_desc)
          combined = "#{raw_type} #{raw_desc}".downcase
          if combined.include?("zelle")
            "zelle"
          elsif combined.include?("venmo")
            "venmo"
          elsif combined.include?("check")
            "check"
          elsif combined.include?("p2p")
            "p2p"
          elsif combined.include?("cash") || combined.include?("atm")
            "cash"
          elsif combined.include?("card") || combined.include?("sale")
            "credit_card"
          else
            "bank_transfer"
          end
        end
    end
  end
end
