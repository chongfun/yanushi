require "stringio"
require "hexapdf"

module ImportedTransactions
  class IngestionService
    MAX_PDF_PAGES = 50
    MAX_EXTRACTED_TEXT_BYTES = 5.megabytes
    MAX_PARSED_TRANSACTIONS = 2_000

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
            return ServiceResult.success(source_document: source_document, imported_transactions: existing) #$ data
          end

          Time.use_zone(entity.timezone) do
            _bytes, _filename, page_count, raw_text, format, _, limit_error = extract_source_data(source_document, entity)
            effective_source = default_source_name(source, format)
            process_document(entity: entity, source: effective_source, raw_text: raw_text, page_count: page_count, format: format, source_document: source_document, limit_error: limit_error)
          end
        end
      else
        Time.use_zone(entity.timezone) do
          file_bytes, _filename, page_count, raw_text, format, source_document, limit_error = extract_source_data(pdf_path_or_io, entity)

          if source_document.new_record?
            begin
              entity.source_documents.transaction do
                source_document.save!
                entity.increment_inbox_revision!
              end
            rescue ActiveRecord::RecordNotUnique
              source_document = entity.source_documents.find_by!(attachment_sha256: Digest::SHA256.hexdigest(file_bytes))
            rescue ActiveRecord::RecordInvalid => e
              if e.record.errors[:attachment_sha256].any?
                source_document = entity.source_documents.find_by!(attachment_sha256: Digest::SHA256.hexdigest(file_bytes))
              else
                raise e
              end
            end
          end

          source_document.with_lock do
            source_document.reload

            if source_document.success?
              existing = source_document.imported_transactions.to_a
              return ServiceResult.success(source_document: source_document, imported_transactions: existing) #$ data
            end

            effective_source = default_source_name(source, format)
            process_document(entity: entity, source: effective_source, raw_text: raw_text, page_count: page_count, format: format, source_document: source_document, limit_error: limit_error)
          end
        end
      end
    end

    private

      def default_source_name(source, format)
        return source unless source == "pdf_upload"

        case format
        when :csv then "csv_upload"
        when :ofx then "ofx_upload"
        else source
        end
      end

      def process_document(entity:, source:, raw_text:, page_count:, format:, source_document:, limit_error: nil)
        if limit_error
          message = case limit_error
          when :too_many_pages
            "PDF exceeds the maximum of #{MAX_PDF_PAGES} pages"
          when :document_too_large
            "Extracted PDF text exceeds the maximum allowed size"
          when :unsupported_pages
            "Multi-page statement PDFs are not supported"
          else
            "Document exceeds processing limits"
          end
          source_document.status = "failed"
          source_document.error_message = message
          source_document.save!
          entity.increment_inbox_revision!
          return ServiceResult.failure(error: message, code: limit_error)
        end

        doc_type = case format
        when :csv then "csv_statement"
        when :ofx then "ofx_statement"
        else Parsers::Registry.detect_pdf_type(raw_text)
        end
        source_document.document_type = doc_type

        if doc_type == "unknown"
          source_document.status = "failed"
          source_document.error_message = "Unrecognized document format"
          source_document.save!
          entity.increment_inbox_revision!
          return ServiceResult.failure(error: "Unrecognized document format", code: :unrecognized_format)
        end

        if format == :pdf && doc_type != "chase_statement" && page_count > 1
          source_document.status = "failed"
          source_document.error_message = "Multi-page statement PDFs are not supported"
          source_document.save!
          entity.increment_inbox_revision!
          return ServiceResult.failure(error: "Multi-page statement PDFs are not supported", code: :unsupported_pages)
        end

        parser = Parsers::Registry.parser_for(doc_type)
        empty_results = [] # : Array[IngestionResult::parsed | IngestionResult::unparsed]
        res = parser ? parser.parse(raw_text) : empty_results
        parser_results = res.is_a?(Array) ? res : [ res ]

        if parser_results.size > MAX_PARSED_TRANSACTIONS
          message = "Document exceeds the maximum of #{MAX_PARSED_TRANSACTIONS} transactions per upload"
          source_document.status = "failed"
          source_document.error_message = message
          source_document.save!
          entity.increment_inbox_revision!
          return ServiceResult.failure(error: message, code: :too_many_transactions)
        end

        transactions = build_transactions(
          entity: entity,
          source: source,
          document_type: doc_type,
          parser_results: parser_results,
          raw_text: raw_text,
          source_document: source_document
        )

        if doc_type.in?(%w[csv_statement ofx_statement]) && transactions.empty? && parser_results.any?(&:failure?)
          failed = parser_results.filter_map(&:failure).first
          err = failed ? failed.error_message : "Could not parse statement file"
          source_document.status = "failed"
          source_document.error_message = err
          source_document.save!
          entity.increment_inbox_revision!
          return ServiceResult.failure(error: err, code: :parse_error)
        end

        if doc_type.in?(%w[chase_statement csv_statement ofx_statement]) && transactions.empty?
          source_document.status = "failed"
          source_document.error_message = "No matching tenant transactions found"
          source_document.save!
          entity.increment_inbox_revision!
          return ServiceResult.failure(error: "No matching tenant transactions found", code: :no_transactions_found)
        end

        persisted_transactions = [] # : Array[ImportedTransaction]
        transactions.each do |txn|
          begin
            txn.save!
            persisted_transactions << txn
          rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid => e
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

        ServiceResult.success(source_document: source_document, imported_transactions: persisted_transactions) #$ data
      end

      def extract_source_data(path_or_io, entity)
        if path_or_io.is_a?(SourceDocument)
          source_document = path_or_io
          raise StandardError, "Source document is missing attachment data" unless source_document.file.attached?

          bytes = begin
            source_document.file.open { |tempfile| File.binread(tempfile.path.to_s) }
          rescue ActiveStorage::FileNotFoundError
            raise StandardError, "Source document is missing attachment data"
          end

          filename = source_document.attachment_filename
          format = Parsers::Registry.detect_source_format(source_document: source_document, filename: filename, bytes: bytes)
        else
          bytes = read_file_bytes(path_or_io)

          filename = if path_or_io.respond_to?(:original_filename)
            named_upload = path_or_io # : ActionDispatch::Http::UploadedFile
            named_upload.original_filename
          elsif path_or_io.respond_to?(:path)
            file = path_or_io # : File
            File.basename(file.path)
          else
            File.basename(path_or_io.to_s)
          end
          filename = "receipt.pdf" if filename.blank? || filename.include?("#<")

          raise ArgumentError, "Empty PDF provided" if bytes.blank?

          format = infer_format_from_io(path_or_io, filename, bytes)
          content_type = case format
          when :csv then "text/csv"
          when :ofx then "application/x-ofx"
          else "application/pdf"
          end

          sha256 = Digest::SHA256.hexdigest(bytes)
          source_document = entity.source_documents.find_by(attachment_sha256: sha256)
          unless source_document
            source_document = SourceDocument.new(
              entity: entity,
              attachment_filename: filename,
              attachment_content_type: content_type,
              attachment_sha256: sha256
            )
            source_document.file.attach(
              io: StringIO.new(bytes),
              filename: filename,
              content_type: content_type
            )
          end
        end

        limit_error = nil # : Symbol?
        if format == :pdf
          page_count, raw_text, limit_error = extract_pdf_text(bytes)
        else
          page_count = 1
          raw_text = bytes.dup.force_encoding("UTF-8")
        end

        [ bytes, filename || "receipt.pdf", page_count, raw_text, format, source_document, limit_error ]
      end

      def extract_pdf_text(bytes)
        doc = HexaPDF::Document.new(io: StringIO.new(bytes))
        page_count = doc.pages.count
        return [ page_count, "", :too_many_pages ] if page_count > MAX_PDF_PAGES

        chunks = [] # : Array[String]
        total_bytes = 0
        doc.pages.each_with_index do |page, index|
          text = page.extract_text rescue ""
          total_bytes += text.bytesize
          return [ page_count, "", :document_too_large ] if total_bytes > MAX_EXTRACTED_TEXT_BYTES

          chunks << text
          if index.zero? && page_count > 1
            detected = Parsers::Registry.detect_pdf_type(text)
            return [ page_count, "", :unsupported_pages ] if detected != "unknown" && detected != "chase_statement"
          end
        end

        [ page_count, chunks.join("\n"), nil ]
      end

      def infer_format_from_io(path_or_io, filename, bytes)
        return :pdf if bytes.to_s.b.start_with?("%PDF-".b)

        ext = File.extname(filename.to_s).downcase
        declared = path_or_io.try(:content_type).to_s.downcase
        return :ofx if ext.in?(%w[.ofx .qfx]) || declared.include?("ofx") || bytes.to_s.include?("<OFX>") || bytes.to_s.include?("OFXHEADER:")
        return :csv if ext == ".csv" || declared.include?("text/csv")

        :pdf
      end

      def read_file_bytes(path_or_io)
        case path_or_io
        when String
          File.exist?(path_or_io) ? File.binread(path_or_io) : path_or_io
        when Pathname
          path_or_io.binread
        else
          path_or_io.rewind
          bytes = path_or_io.read.to_s
          path_or_io.rewind
          bytes
        end
      end

      def build_transactions(entity:, source:, document_type:, parser_results:, raw_text:, source_document:)
        transactions = [] # : Array[ImportedTransaction]
        seen_keys = Set.new # : Set[[ String, String?, String? ]]
        # Rows without a bank reference are counted, not collapsed: two
        # genuine payments can share a date, amount and description. A row is
        # skipped only as an overlap with earlier statements for the same
        # account, and only as many times as those statements already hold it.
        statement_row_occurrences = Hash.new(0) # : Hash[statement_row, Integer]
        prior_statement_row_counts = {} # : Hash[statement_row, Integer]

        parser_results.each do |parser_result|
          if parser_result.success?
            result = parser_result.value!
            direction = result.direction || "inflow"

            if result.external_reference.present? && result.payment_method.present?
              ext_key = [ source, result.payment_method, result.external_reference ] # : [ String, String?, String? ]
              next if seen_keys.include?(ext_key)

              seen_keys.add(ext_key)

              existing_scope = entity.imported_transactions.where(
                source: source,
                payment_method: result.payment_method,
                external_reference: result.external_reference
              )
              # Statement references are only unique within one account.
              if source.in?(ImportedTransaction::STATEMENT_SOURCES)
                existing_scope = existing_scope.where(payment_account_id: source_document.payment_account_id)
              end
              next if existing_scope.exists?
            elsif document_type.in?(%w[csv_statement ofx_statement]) && result.occurred_on.present? && result.amount_cents.present? && result.description.present?
              row_key = [ direction, result.occurred_on, result.amount_cents, result.description ] # : statement_row
              statement_row_occurrences[row_key] += 1

              prior_count = prior_statement_row_counts[row_key] ||= entity.imported_transactions
                .joins(:source_document)
                .where.not(source_document_id: source_document.id)
                .where(source_documents: { payment_account_id: source_document.payment_account_id })
                .where(
                  direction: direction,
                  occurred_on: result.occurred_on,
                  amount_cents: result.amount_cents,
                  description: result.description
                ).count
              next if statement_row_occurrences[row_key] <= prior_count
            end

            if direction == "outflow"
              transactions << build_outflow_transaction(entity, source, source_document, result)
            else
              transactions << build_inflow_transaction(entity, source, source_document, result)
            end
          else
            result = parser_result.failure

            unless document_type.in?(%w[chase_statement csv_statement ofx_statement])
              transactions << ImportedTransaction.new(
                entity: entity,
                source: source,
                source_document: source_document,
                direction: "inflow",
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

      def build_inflow_transaction(entity, source, source_document, result)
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

        ImportedTransaction.new(
          entity: entity,
          source: source,
          source_document: source_document,
          payment_account_id: source_document.payment_account_id,
          direction: "inflow",
          transaction_kind: "unknown",
          status: status,
          payer_name: result.payer_name,
          payer_username: result.payer_username,
          description: result.description,
          amount_cents: result.amount_cents,
          occurred_on: result.occurred_on,
          payment_method: result.payment_method,
          external_reference: result.external_reference,
          raw_text: result.raw_text,
          matched_party: party,
          matched_tenancy: tenancy
        )
      end

      def build_outflow_transaction(entity, source, source_document, result)
        search_text = [ result.vendor_name, result.description, result.raw_text ].compact.join(" ")
        vendor_match = VendorRuleResolver.call(entity: entity, text: search_text)

        ImportedTransaction.new(
          entity: entity,
          source: source,
          source_document: source_document,
          payment_account_id: source_document.payment_account_id,
          direction: "outflow",
          transaction_kind: vendor_match.rule ? "expense" : "unknown",
          status: vendor_match.status,
          vendor_name: vendor_match.vendor_name || result.vendor_name,
          description: result.description,
          amount_cents: result.amount_cents,
          occurred_on: result.occurred_on,
          payment_method: result.payment_method,
          external_reference: result.external_reference,
          raw_text: result.raw_text,
          matched_property_id: vendor_match.matched_property_id,
          matched_rentable_unit_id: vendor_match.matched_rentable_unit_id,
          suggested_expense_kind: vendor_match.suggested_expense_kind || result.suggested_expense_kind
        )
      end
  end
end
