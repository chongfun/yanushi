module ImportedTransactions
  module Parsers
    class Registry
      def self.parser_for(document_type)
        case document_type.to_s
        when "csv_statement" then Parsers::Csv.new
        when "ofx_statement" then Parsers::Ofx.new
        when "chase_statement" then Parsers::ChaseStatement.new
        when "zelle" then Parsers::Zelle.new
        when "venmo" then Parsers::Venmo.new
        end
      end

      def self.detect_pdf_type(raw_text)
        text = raw_text.to_s
        if text.match?(/CHASE/i) && text.match?(/TRANSACTION DETAIL/i)
          "chase_statement"
        elsif text.match?(/Transaction ID\s+\d+/i) || text.match?(/venmo/i)
          "venmo"
        elsif text.match?(/zelle/i) || text.match?(/Transaction number/i) || text.match?(/sent you money/i)
          "zelle"
        else
          "unknown"
        end
      end

      def self.detect_source_format(source_document:, filename:, bytes:)
        content_type = source_document.attachment_content_type.to_s.downcase
        ext = File.extname(filename.to_s).downcase

        return :pdf if content_type == "application/pdf" || bytes.to_s.b.start_with?("%PDF-".b)
        return :ofx if content_type == "application/x-ofx" || ext.in?(%w[.ofx .qfx]) || bytes.to_s.include?("<OFX>") || bytes.to_s.include?("OFXHEADER:")
        return :csv if content_type == "text/csv" || ext == ".csv"

        :pdf
      end
    end
  end
end
