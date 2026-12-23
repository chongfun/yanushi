module ImportedTransactions
  module Parsers
    class Ofx < Base
      def parse(raw_content)
        text = raw_content.to_s
        blocks = text.scan(/<STMTTRN>(.*?)<\/STMTTRN>/im).flatten

        if blocks.empty?
          blocks = text.split(/<STMTTRN>/i).drop(1).map { |chunk| chunk.split(/<\/?BANKTRANLIST|<\/?LEDGERBAL|<\/?AVAILBAL/i).first.to_s }
        end

        results = [] # : Array[IngestionResult::parsed | IngestionResult::unparsed]
        blocks.each do |block|
          amount_str = extract_tag(block, "TRNAMT")
          next if amount_str.blank?

          cents = parse_signed_cents(amount_str)
          next if cents.nil? || cents.zero?

          direction = cents.negative? ? "outflow" : "inflow"
          occurred_on = parse_ofx_date(extract_tag(block, "DTPOSTED"))
          name = clean_name(extract_tag(block, "NAME"))
          memo = clean_name(extract_tag(block, "MEMO"))
          description = [ name, memo ].compact_blank.uniq.join(" — ").presence
          fitid = extract_tag(block, "FITID").presence
          trn_type = extract_tag(block, "TRNTYPE").to_s.upcase

          results << IngestionResult.success(
            document_type: "ofx_statement",
            direction: direction,
            payment_method: map_payment_method(trn_type),
            payer_name: direction == "inflow" ? name : nil,
            payer_username: nil,
            vendor_name: direction == "outflow" ? (name || description) : nil,
            description: description,
            amount_cents: cents.abs,
            occurred_on: occurred_on,
            external_reference: fitid,
            raw_text: "<STMTTRN>#{block.strip}</STMTTRN>"
          )
        end

        results
      rescue => e
        Rails.logger.error("OFX parser error: #{e.message}")
        [
          IngestionResult.failure(
            document_type: "ofx_statement",
            raw_text: nil,
            error_message: e.message
          )
        ]
      end

      private

        def extract_tag(block, tag)
          block.match(/<#{tag}>\s*([^\r\n<]+)/i)&.captures&.first&.strip
        end

        def parse_signed_cents(text)
          cleaned = text.to_s.gsub(/[\$,\s]/, "")
          return nil unless cleaned.match?(/\A[+-]?\d+(\.\d+)?\z/)

          (BigDecimal(cleaned) * 100).round.to_i
        rescue ArgumentError
          nil
        end

        def parse_ofx_date(raw)
          digits = raw.to_s[/\A(\d{8})/, 1]
          return nil unless digits

          Date.strptime(digits, "%Y%m%d")
        rescue Date::Error
          nil
        end

        def map_payment_method(trn_type)
          case trn_type
          when "CHECK" then "check"
          when "POS" then "credit_card"
          when "CASH", "ATM" then "cash"
          else "bank_transfer"
          end
        end
    end
  end
end
