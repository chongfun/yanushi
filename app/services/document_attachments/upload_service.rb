module DocumentAttachments
  class UploadService
    def self.call(entity:, attachable:, file:, category: nil, description: nil, tax_year: nil)
      new(
        entity: entity,
        attachable: attachable,
        file: file,
        category: category,
        description: description,
        tax_year: tax_year
      ).call
    end

    def initialize(entity:, attachable:, file:, category: nil, description: nil, tax_year: nil)
      @entity = entity
      @attachable = attachable
      @file = file
      @category = category.presence || default_category_for(attachable)
      @description = description
      @tax_year = tax_year.presence
    end

    def call
      return ServiceResult.failure(error: "Attachable record was not found.", code: :invalid_attachable) unless valid_attachable_owner?
      return ServiceResult.failure(error: "Please select a file to upload.", code: :missing_file) unless file.respond_to?(:read)

      if file.respond_to?(:size) && file.size.to_i > DocumentAttachment::MAX_FILE_SIZE
        return ServiceResult.failure(
          error: "File size must be #{DocumentAttachment::MAX_FILE_SIZE / 1.megabyte} MB or smaller.",
          code: :file_too_large
        )
      end

      bytes = read_file_bytes
      return ServiceResult.failure(error: "Uploaded file is empty.", code: :invalid_file) if bytes.empty?

      if bytes.bytesize > DocumentAttachment::MAX_FILE_SIZE
        return ServiceResult.failure(
          error: "File size must be #{DocumentAttachment::MAX_FILE_SIZE / 1.megabyte} MB or smaller.",
          code: :file_too_large
        )
      end

      detected_content_type = detect_content_type(bytes)
      unless detected_content_type
        return ServiceResult.failure(
          error: "Unsupported or invalid file format. Upload a valid PDF, JPEG, PNG, or WebP file.",
          code: :unsupported_content_type
        )
      end

      filename = sanitize_filename
      sha256 = Digest::SHA256.hexdigest(bytes)

      attachment = entity.document_attachments.new(
        attachable: attachable,
        category: category,
        description: description,
        tax_year: parsed_tax_year,
        filename: filename,
        content_type: detected_content_type,
        byte_size: bytes.bytesize,
        sha256: sha256
      )
      attachment.file.attach(
        io: StringIO.new(bytes),
        filename: filename,
        content_type: detected_content_type
      )

      if attachment.save
        ServiceResult.success(document_attachment: attachment)
      else
        ServiceResult.failure(
          error: "Upload failed: #{attachment.errors.full_messages.to_sentence}",
          code: :validation_error
        )
      end
    end

    private

      attr_reader :entity, :attachable, :file, :category, :description, :tax_year

      def valid_attachable_owner?
        return false unless entity && attachable
        return false unless DocumentAttachment::ATTACHABLE_TYPES.include?(attachable.class.name)

        owner_entity = attachable.respond_to?(:accounting_entity) ? attachable.accounting_entity : attachable.entity
        owner_entity&.id == entity.id
      end

      def default_category_for(record)
        DocumentAttachment.categories_for(record).first || "other"
      end

      def parsed_tax_year
        return nil unless tax_year
        return tax_year if tax_year.is_a?(Integer)

        text = tax_year.to_s.strip
        return nil if text.empty?

        Integer(text, 10)
      rescue ArgumentError
        nil
      end

      def read_file_bytes
        file.rewind if file.respond_to?(:rewind)
        bytes = file.read.to_s.b
        file.rewind if file.respond_to?(:rewind)
        bytes
      end

      def sanitize_filename
        raw = file.respond_to?(:original_filename) ? file.original_filename : file.path
        name = File.basename(raw.to_s.strip)
        name.presence || "attachment"
      end

      def detect_content_type(bytes)
        if bytes.start_with?("%PDF-".b)
          "application/pdf"
        elsif bytes.bytesize >= 3 && bytes.getbyte(0) == 0xFF && bytes.getbyte(1) == 0xD8 && bytes.getbyte(2) == 0xFF
          "image/jpeg"
        elsif bytes.start_with?("\x89PNG\r\n\x1A\n".b)
          "image/png"
        elsif bytes.bytesize >= 12 && bytes.byteslice(0, 4) == "RIFF".b && bytes.byteslice(8, 4) == "WEBP".b
          "image/webp"
        end
      end
  end
end
