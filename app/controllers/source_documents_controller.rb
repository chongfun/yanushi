class SourceDocumentsController < ApplicationController
  before_action :set_source_document, only: %i[download retry destroy]

  def new
    @source_document = current_entity.source_documents.build
    @financial_accounts = current_entity.accounts.financial.active.order(:name)
  end

  def create
    result = SourceDocuments::UploadService.call(
      entity: current_entity,
      pdf_param: params.dig(:source_document, :pdf_file),
      payment_account_id: params.dig(:source_document, :payment_account_id)
    )
    if result.success?
      case result.value!.data[:upload_status]
      when :already_processed
        redirect_to inbox_path, notice: "This document has already been processed successfully.", status: :see_other
      when :already_processing
        redirect_to inbox_path(view: "processing"), notice: "This document is already being processed in the background.", status: :see_other
      when :retry_required
        redirect_to inbox_path(view: "processing"), alert: "This document previously failed processing. Use Retry on the Processing tab to run it again.", status: :see_other
      else
        redirect_to inbox_path(view: "processing"), notice: "Document uploaded. It is being processed in the background.", status: :see_other
      end
    else
      failure = result.failure
      @source_document = current_entity.source_documents.build
      @financial_accounts = current_entity.accounts.financial.active.order(:name)
      @source_document.errors.add(failure.field || :base, failure.error)
      render :new, status: :unprocessable_content
    end
  end

  def retry
    result = SourceDocuments::RetryService.call(entity: current_entity, document: @source_document)
    if result.success?
      redirect_to inbox_path(view: "processing"), notice: "Document processing has been re-queued in the background.", status: :see_other
    else
      redirect_to inbox_path(view: "processing"), alert: result.failure.error, status: :see_other
    end
  end

  def download
    blob = @source_document.file.blob if @source_document.file.attached?
    if blob && blob.service.exist?(blob.key)
      content_type = @source_document.attachment_content_type.in?(SourceDocument::SAFE_DOWNLOAD_CONTENT_TYPES) ? @source_document.attachment_content_type : "application/pdf"
      response.headers["Content-Type"] = content_type
      response.headers["Content-Disposition"] = ActionDispatch::Http::ContentDisposition.format(disposition: "attachment", filename: @source_document.attachment_filename)
      response.headers["Cache-Control"] = "private, no-store"
      response.headers["X-Content-Type-Options"] = "nosniff"
      response.headers["Content-Security-Policy"] = "default-src 'none'; sandbox"
      self.response_body = Enumerator.new do |yielder|
        blob.download { |chunk| yielder << chunk }
      end
    else
      redirect_to inbox_path(view: "processing"), alert: "Document attachment data is missing.", status: :see_other
    end
  rescue ActiveStorage::FileNotFoundError
    redirect_to inbox_path(view: "processing"), alert: "Document attachment data is missing.", status: :see_other
  end

  def destroy
    result = SourceDocuments::DestroyService.call(entity: current_entity, document: @source_document)
    if result.success?
      redirect_to inbox_path(view: "processing"), notice: "Upload record was removed.", status: :see_other
    else
      redirect_to inbox_path(view: "processing"), alert: result.failure.error, status: :see_other
    end
  end

  private

    def set_source_document
      @source_document = current_entity.source_documents.find(params[:id])
    end
end
