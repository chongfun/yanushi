class SourceDocument < ApplicationRecord
  SAFE_DOWNLOAD_CONTENT_TYPES = %w[
    application/pdf
    text/csv
    application/x-ofx
  ].freeze

  belongs_to :entity
  belongs_to :payment_account, class_name: "Account", optional: true
  has_many :imported_transactions, dependent: :destroy

  enum :document_type, {
    unknown: "unknown",
    zelle: "zelle",
    venmo: "venmo",
    chase_statement: "chase_statement",
    csv_statement: "csv_statement",
    ofx_statement: "ofx_statement"
  }, validate: true

  enum :status, {
    processing: "processing",
    success: "success",
    failed: "failed"
  }, validate: true

  MAX_FILE_SIZE = 10.megabytes

  has_one_attached :file

  normalizes :attachment_filename, with: ->(v) { File.basename(v.to_s.strip).gsub(/[\x00-\x1f\x7f]/, "") }

  before_validation :compute_attachment_sha256, on: :create

  validates :attachment_filename, presence: true
  validates :attachment_content_type, presence: true
  validates :attachment_sha256, presence: true
  validate :file_must_be_attached
  validate :file_size_within_limit
  validates :attachment_sha256, uniqueness: { scope: :entity_id, message: "has already been uploaded" }
  validates :status, presence: true
  validates :document_type, presence: true

  validate :prevent_immutable_attributes_mutation, on: :update
  validate :prevent_mutation_if_confirmed_transactions_exist, on: :update
  validate :payment_account_must_belong_to_entity_and_be_financial

  before_destroy :prevent_destroy_if_confirmed_transactions_exist, prepend: true

  def accounting_entity
    entity
  end

  private

    def compute_attachment_sha256
      return if attachment_sha256.present?

      bytes = pending_or_persisted_file_bytes
      self.attachment_sha256 = Digest::SHA256.hexdigest(bytes) if bytes
    end

    def payment_account_must_belong_to_entity_and_be_financial
      account = payment_account
      return unless account

      if entity_id && account.entity_id != entity_id
        errors.add(:payment_account, "must belong to the same entity")
      elsif !account.financial?
        errors.add(:payment_account, "must be a financial account")
      end
    end

    def file_must_be_attached
      return if file.attached? || attachment_changes["file"].present?

      errors.add(:file, "must be attached")
    end

    def file_size_within_limit
      size = attached_file_byte_size
      return if size.nil?

      if size <= 0
        errors.add(:file, "must not be empty")
      elsif size > MAX_FILE_SIZE
        errors.add(:file, "must be #{MAX_FILE_SIZE / 1.megabyte} MB or smaller")
      end
    end

    def attached_file_byte_size
      blob = attachment_changes["file"]&.blob || (file.attached? ? file.blob : nil)
      blob&.byte_size
    end

    def pending_or_persisted_file_bytes
      change = attachment_changes["file"]
      if change
        attachable = change.attachable
        io = attachable.is_a?(Hash) ? attachable[:io] : attachable
        if io.respond_to?(:read)
          bytes = io.read
          io.rewind if io.respond_to?(:rewind)
          return bytes
        end
      end

      file.download if file.attached?
    end

    def prevent_immutable_attributes_mutation
      if will_save_change_to_entity_id?
        errors.add(:entity, "cannot be changed after document creation")
      end

      attachment_attributes = %w[attachment_filename attachment_content_type attachment_sha256]
      changed_attachments = changes_to_save.keys & attachment_attributes
      if changed_attachments.any? || attachment_changes["file"].present?
        errors.add(:base, "Cannot modify attachment after document creation")
      end
    end

    def prevent_mutation_if_confirmed_transactions_exist
      return unless imported_transactions.where(status: "confirmed").exists?

      changed = changes_to_save.keys - %w[updated_at]
      if changed.any? || attachment_changes["file"].present?
        errors.add(:base, "Cannot modify a document with confirmed transactions")
      end
    end

    def prevent_destroy_if_confirmed_transactions_exist
      if imported_transactions.where(status: "confirmed").exists?
        errors.add(:base, "Cannot delete document with confirmed transactions")
        throw(:abort)
      end
    end
end
