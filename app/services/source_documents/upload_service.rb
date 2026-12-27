module SourceDocuments
  class UploadService
    MAX_FILE_SIZE = 10.megabytes
    SAMPLE_BYTES = 512

    def self.call(...)
      new(...).call
    end

    def initialize(entity:, pdf_param:, payment_account_id: nil)
      @entity = entity
      @pdf_param = pdf_param
      @payment_account_id = payment_account_id.presence
    end

    def call
      return failure("Please select a PDF, CSV, or OFX/QFX file to upload.", :missing_file) if pdf_param.nil?

      payment_account = resolve_payment_account
      return failure("Selected financial account was not found.", :invalid_payment_account, field: :payment_account_id) if @payment_account_id && !payment_account

      detected_content_type = detect_supported_content_type
      return failure("Only PDF, CSV, and OFX/QFX files are supported.", :invalid_file_type) unless detected_content_type
      return failure("File size exceeds the 10MB limit.", :file_too_large) if pdf_param.size > MAX_FILE_SIZE

      file_bytes = pdf_param.read
      pdf_param.rewind if pdf_param.respond_to?(:rewind)
      sha256 = Digest::SHA256.hexdigest(file_bytes)
      filename = File.basename(pdf_param.original_filename.to_s.strip).gsub(/[\x00-\x1f\x7f]/, "").presence || "statement"

      existing = entity.source_documents.find_by(attachment_sha256: sha256)
      if existing
        return existing_result(existing)
      end

      begin
        source_document = entity.source_documents.transaction do
          doc = entity.source_documents.create!(
            attachment_filename: filename,
            attachment_content_type: detected_content_type,
            attachment_sha256: sha256,
            payment_account: payment_account,
            status: "processing",
            document_type: "unknown",
            file: {
              io: StringIO.new(file_bytes),
              filename: filename,
              content_type: detected_content_type
            }
          )
          entity.increment_inbox_revision!
          doc
        end
      rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid => e
        if e.is_a?(ActiveRecord::RecordNotUnique) || (e.is_a?(ActiveRecord::RecordInvalid) && e.record.errors[:attachment_sha256].any?)
          existing = entity.source_documents.find_by(attachment_sha256: sha256)
          return existing_result(existing) if existing
        end
        if e.is_a?(ActiveRecord::RecordInvalid)
          return failure("Upload failed: #{e.record.errors.full_messages.to_sentence}", :validation_error)
        else
          raise e
        end
      end

      ImportedTransactions::InboxBroadcastService.call(entity: entity, document: source_document)

      begin
        IngestSourceDocumentJob.perform_later(source_document.id)
      rescue => e
        source_document.transaction do
          source_document.update_columns(
            status: "failed",
            error_message: "Failed to queue ingestion job: #{e.message}"
          )
          entity.increment_inbox_revision!
        end
        ImportedTransactions::InboxBroadcastService.call(entity: entity, document: source_document)
        raise e
      end

      success(source_document: source_document, upload_status: :queued)
    rescue => e
      Rails.logger.error("Upload document failed: #{e.message}\n#{e.backtrace.join("\n")}")
      failure("Upload failed: An unexpected error occurred while processing the file.", :unexpected_error)
    end

    private

      attr_reader :entity, :pdf_param

      def resolve_payment_account
        return nil unless @payment_account_id

        entity.accounts.financial.active.find_by(id: @payment_account_id)
      end

      def existing_result(existing)
        success(source_document: existing, upload_status: existing_upload_status(existing))
      end

      def existing_upload_status(existing)
        case existing.status
        when "success" then :already_processed
        when "processing" then :already_processing
        when "failed" then :retry_required
        else :already_processing
        end
      end

      def detect_supported_content_type
        return nil unless pdf_param

        sample = pdf_param.read(SAMPLE_BYTES).to_s.b
        pdf_param.rewind if pdf_param.respond_to?(:rewind)
        return nil if sample.empty?

        return "application/pdf" if sample.start_with?("%PDF-".b)

        ext = File.extname(pdf_param.original_filename.to_s).downcase
        declared_type = pdf_param.respond_to?(:content_type) ? pdf_param.content_type.to_s.downcase : ""

        truncated = pdf_param.respond_to?(:size) ? pdf_param.size > sample.bytesize : sample.bytesize >= SAMPLE_BYTES
        return nil unless valid_utf8_sample?(sample, truncated: truncated)

        utf8_sample = sample.dup.force_encoding("UTF-8")

        if ext.in?(%w[.ofx .qfx]) || utf8_sample.include?("OFXHEADER:") || utf8_sample.include?("<OFX>")
          return "application/x-ofx"
        end

        if ext == ".csv" || declared_type.include?("text/csv")
          return "text/csv"
        end

        nil
      end

      # The sample is a prefix of the file, so it can end partway through a
      # multibyte character. Accept that one incomplete trailing character when
      # the file continues past the sample; anything else must be valid UTF-8.
      def valid_utf8_sample?(sample, truncated:)
        return true if sample.dup.force_encoding("UTF-8").valid_encoding?
        return false unless truncated

        last = sample.bytesize - 1
        start = last
        start -= 1 while start > last - 2 && start.positive? && utf8_continuation_byte?(sample.getbyte(start))

        needed = utf8_sequence_length(sample.getbyte(start))
        return false unless needed && sample.bytesize - start < needed
        return false unless ((start + 1)..last).all? { |i| utf8_continuation_byte?(sample.getbyte(i)) }

        sample.byteslice(0, start).to_s.force_encoding("UTF-8").valid_encoding?
      end

      def utf8_continuation_byte?(byte)
        !byte.nil? && byte.between?(0x80, 0xBF)
      end

      def utf8_sequence_length(byte)
        return nil if byte.nil?
        return 2 if byte.between?(0xC2, 0xDF)
        return 3 if byte.between?(0xE0, 0xEF)
        return 4 if byte.between?(0xF0, 0xF4)

        nil
      end

      def success(source_document:, upload_status:)
        ServiceResult.success(source_document: source_document, upload_status: upload_status) #$ data
      end

      # Every other failure is about the file.
      def failure(error, code, field: :pdf_file)
        ServiceResult.failure(error: error, code: code, field: field)
      end
  end
end
