require "stringio"
require "hexapdf"

module ImportedTransactions
  class IngestionService
    PARSERS = {
      "zelle" => Parsers::Zelle,
      "venmo" => Parsers::Venmo
    }.freeze

    def self.call(entity:, pdf_path_or_io:, source: "pdf_upload")
      new.call(entity: entity, pdf_path_or_io: pdf_path_or_io, source: source)
    end

    def call(entity:, pdf_path_or_io:, source: "pdf_upload")
      if pdf_path_or_io.is_a?(SourceDocument)
        return ServiceResult.failure(error: "Source document was not found.", code: :not_found) if pdf_path_or_io.entity_id != entity.id

        source_document = pdf_path_or_io
        source_document.with_lock do
          source_document.reload

          if source_document.success?
            existing = source_document.imported_transactions.to_a
            return ServiceResult.success(source_document: source_document, imported_transactions: existing)
          end

          Time.use_zone(entity.timezone) do
            _pdf_bytes, _filename, page_count, raw_text, _ = extract_pdf_data(source_document, entity)
            process_document(entity: entity, source: source, raw_text: raw_text, page_count: page_count, source_document: source_document)
          end
        end
      else
        Time.use_zone(entity.timezone) do
          pdf_bytes, _filename, page_count, raw_text, source_document = extract_pdf_data(pdf_path_or_io, entity)

          if source_document.new_record?
            begin
              entity.source_documents.transaction do
                source_document.save!
                entity.increment_inbox_revision!
              end
            rescue ActiveRecord::RecordNotUnique
              source_document = entity.source_documents.find_by!(attachment_sha256: Digest::SHA256.hexdigest(pdf_bytes))
            rescue ActiveRecord::RecordInvalid => e
              if e.record.errors[:attachment_sha256].any?
                source_document = entity.source_documents.find_by!(attachment_sha256: Digest::SHA256.hexdigest(pdf_bytes))
              else
                raise e
              end
            end
          end

          source_document.with_lock do
            source_document.reload

            if source_document.success?
              existing = source_document.imported_transactions.to_a
              return ServiceResult.success(source_document: source_document, imported_transactions: existing)
            end

            process_document(entity: entity, source: source, raw_text: raw_text, page_count: page_count, source_document: source_document)
          end
        end
      end
    end

    private

      def process_document(entity:, source:, raw_text:, page_count:, source_document:)
        doc_type = detect_type(raw_text)
        source_document.document_type = doc_type

        if doc_type == "unknown"
          source_document.status = "failed"
          source_document.error_message = "Unrecognized document format"
          source_document.save!
          entity.increment_inbox_revision!
          return ServiceResult.failure(error: "Unrecognized document format", code: :unrecognized_format)
        end

        if doc_type != "chase_statement" && page_count > 1
          source_document.status = "failed"
          source_document.error_message = "Multi-page statement PDFs are not supported"
          source_document.save!
          entity.increment_inbox_revision!
          return ServiceResult.failure(error: "Multi-page statement PDFs are not supported", code: :unsupported_pages)
        end

        # Parse results
        parser_results = if doc_type == "chase_statement"
          Parsers::ChaseStatement.new.parse(raw_text)
        else
          parser = PARSERS[doc_type].new
          res = parser.parse(raw_text)
          res.is_a?(Array) ? res : [ res ]
        end

        transactions = build_transactions(
          entity: entity,
          source: source,
          document_type: doc_type,
          parser_results: parser_results,
          raw_text: raw_text,
          source_document: source_document
        )

        if doc_type == "chase_statement" && transactions.empty?
          source_document.status = "failed"
          source_document.error_message = "No matching tenant transactions found"
          source_document.save!
          entity.increment_inbox_revision!
          return ServiceResult.failure(error: "No matching tenant transactions found", code: :no_transactions_found)
        end

        # Persist transactions atomically
        persisted_transactions = [] # : Array[ImportedTransaction]
        transactions.each do |txn|
          begin
            txn.save!
            persisted_transactions << txn
          rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid => e
            # Skip duplicate transaction on concurrent insert
            duplicate_error = e.is_a?(ActiveRecord::RecordNotUnique) ||
                              txn.errors.added?(:external_reference, :taken)

            if duplicate_error
              next
            else
              raise e
            end
          end
        end

        source_document.status = "success"
        source_document.save!
        entity.increment_inbox_revision!

        ServiceResult.success(source_document: source_document, imported_transactions: persisted_transactions)
      end

      def extract_pdf_data(pdf_path_or_io, entity)
        if pdf_path_or_io.is_a?(SourceDocument)
          source_document = pdf_path_or_io
          raise StandardError, "Source document is missing attachment data" unless source_document.file.attached?

          pdf_bytes = begin
            source_document.file.open { |tempfile| File.binread(tempfile.path.to_s) }
          rescue ActiveStorage::FileNotFoundError
            raise StandardError, "Source document is missing attachment data"
          end

          filename = source_document.attachment_filename
          io = StringIO.new(pdf_bytes)
          doc = HexaPDF::Document.new(io: io)
        else
          pdf_bytes = read_pdf_bytes(pdf_path_or_io)

          doc = HexaPDF::Document.new(io: StringIO.new(pdf_bytes))

          filename = if pdf_path_or_io.respond_to?(:original_filename)
            pdf_path_or_io.original_filename
          elsif pdf_path_or_io.respond_to?(:path)
            File.basename(pdf_path_or_io.path)
          else
            File.basename(pdf_path_or_io.to_s)
          end
          filename = "receipt.pdf" if filename.blank? || filename.include?("#<")

          sha256 = Digest::SHA256.hexdigest(pdf_bytes)
          source_document = entity.source_documents.find_by(attachment_sha256: sha256)
          unless source_document
            source_document = SourceDocument.new(
              entity: entity,
              attachment_filename: filename,
              attachment_content_type: "application/pdf",
              attachment_sha256: sha256
            )
            source_document.file.attach(
              io: StringIO.new(pdf_bytes),
              filename: filename,
              content_type: "application/pdf"
            )
          end
        end

        page_count = doc.pages.count

        raw_text = doc.pages.map do |page|
          page.extract_text rescue ""
        end.join("\n")

        [ pdf_bytes, filename || "receipt.pdf", page_count, raw_text, source_document ]
      end

      def read_pdf_bytes(pdf_path_or_io)
        if pdf_path_or_io.respond_to?(:read)
          pdf_path_or_io.rewind if pdf_path_or_io.respond_to?(:rewind)
          bytes = pdf_path_or_io.read.to_s
          pdf_path_or_io.rewind if pdf_path_or_io.respond_to?(:rewind)
          bytes
        elsif File.exist?(pdf_path_or_io.to_s)
          File.binread(pdf_path_or_io.to_s)
        else
          pdf_path_or_io.to_s
        end
      end

      def detect_type(text)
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

      def build_transactions(entity:, source:, document_type:, parser_results:, raw_text:, source_document:)
        transactions = [] # : Array[ImportedTransaction]
        seen_keys = Set.new

        parser_results.each do |parser_result|
          if parser_result.success?
            result = parser_result.value!

            # Skip creating candidate if duplicate external identity already exists
            if result.external_reference.present? && result.payment_method.present?
              ext_key = [ source, result.payment_method, result.external_reference ]
              next if seen_keys.include?(ext_key)

              seen_keys.add(ext_key)

              existing = entity.imported_transactions.where(
                source: source,
                payment_method: result.payment_method,
                external_reference: result.external_reference
              ).exists?
              next if existing
            end

            resolve_result = PartyResolver.new.resolve(entity, result.payer_name, result.payer_username)
            party = resolve_result.success? ? resolve_result.value!.party : resolve_result.failure.party
            status = resolve_result.success? ? resolve_result.value!.status : resolve_result.failure.status
            tenancy = nil

            if party && result.occurred_on.present?
              active_tenancies = party.tenancies.select { |t| t.active?(result.occurred_on) }
              if active_tenancies.size == 1
                tenancy = active_tenancies.first
              elsif active_tenancies.size > 1
                status = :ambiguous if status.to_s == "matched"
              end
            end

            transactions << ImportedTransaction.new(
              entity: entity,
              source: source,
              source_document: source_document,
              transaction_kind: "unknown",
              status: status,
              payer_name: result.payer_name,
              payer_username: result.payer_username,
              amount_cents: result.amount_cents,
              occurred_on: result.occurred_on,
              payment_method: result.payment_method,
              external_reference: result.external_reference,
              raw_text: result.raw_text,
              matched_party: party,
              matched_tenancy: tenancy
            )
          else
            result = parser_result.failure

            unless document_type == "chase_statement"
              transactions << ImportedTransaction.new(
                entity: entity,
                source: source,
                source_document: source_document,
                transaction_kind: "unknown",
                status: :failed,
                raw_text: raw_text,
                error_message: result.error_message
              )
            end
          end
        end

        transactions
      end
  end
end
