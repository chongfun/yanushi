class SourceDocumentsController < ApplicationController
  before_action :set_source_document, only: %i[download retry destroy]

  def new
    @source_document = authenticated_user.source_documents.build
  end

  def create
    result = SourceDocuments::UploadService.call(
      user: authenticated_user,
      pdf_param: params.dig(:source_document, :pdf_file)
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
        redirect_to inbox_path(view: "processing"), notice: "Document uploaded successfully and is being processed in the background.", status: :see_other
      end
    else
      redirect_to new_source_document_path, alert: result.failure.error, status: :see_other
    end
  end

  def retry
    result = SourceDocuments::RetryService.call(user: authenticated_user, document: @source_document)
    if result.success?
      redirect_to inbox_path(view: "processing"), notice: "Document processing has been re-queued in the background.", status: :see_other
    else
      redirect_to inbox_path(view: "processing"), alert: result.failure.error, status: :see_other
    end
  end

  def download
    if @source_document.attachment_file.present?
      response.headers["X-Content-Type-Options"] = "nosniff"
      send_data @source_document.attachment_file,
                type: "application/pdf",
                disposition: "attachment",
                filename: @source_document.attachment_filename
    else
      redirect_to inbox_path(view: "processing"), alert: "Document attachment data is missing.", status: :see_other
    end
  end

  def destroy
    result = SourceDocuments::DestroyService.call(user: authenticated_user, document: @source_document)
    if result.success?
      redirect_to inbox_path(view: "processing"), notice: "Upload record was removed.", status: :see_other
    else
      redirect_to inbox_path(view: "processing"), alert: result.failure.error, status: :see_other
    end
  end

  private

    def set_source_document
      @source_document = authenticated_user.source_documents.find(params[:id])
    end
end
