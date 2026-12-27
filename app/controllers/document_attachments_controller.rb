class DocumentAttachmentsController < ApplicationController
  before_action :set_attachable, only: :create
  before_action :set_document_attachment, only: %i[download destroy]

  def create
    upload_params = document_attachment_params
    result = DocumentAttachments::UploadService.call(
      entity: current_entity,
      attachable: @attachable,
      file: upload_params[:file],
      category: upload_params[:category],
      description: upload_params[:description],
      tax_year: upload_params[:tax_year]
    )

    if result.success?
      redirect_to redirect_location_for(@attachable, result.value!.data[:document_attachment]),
                  notice: "Document uploaded.",
                  status: :see_other
    else
      redirect_to redirect_location_for(@attachable),
                  alert: result.failure.error,
                  status: :see_other
    end
  end

  def download
    blob = @document_attachment.file.blob if @document_attachment.file.attached?
    if blob && blob.service.exist?(blob.key)
      response.headers["Content-Type"] = @document_attachment.content_type
      response.headers["Content-Disposition"] = ActionDispatch::Http::ContentDisposition.format(disposition: "attachment", filename: @document_attachment.filename)
      response.headers["Cache-Control"] = "private, no-store"
      response.headers["X-Content-Type-Options"] = "nosniff"
      response.headers["Content-Security-Policy"] = "default-src 'none'; sandbox"
      self.response_body = Enumerator.new do |yielder|
        blob.download { |chunk| yielder << chunk }
      end
    else
      redirect_to redirect_location_for(@document_attachment.attachable, @document_attachment),
                  alert: "Document attachment data is missing.",
                  status: :see_other
    end
  rescue ActiveStorage::FileNotFoundError
    redirect_to redirect_location_for(@document_attachment.attachable, @document_attachment),
                alert: "Document attachment data is missing.",
                status: :see_other
  end

  def destroy
    attachable = @document_attachment.attachable
    result = DocumentAttachments::DestroyService.call(
      entity: current_entity,
      document_attachment: @document_attachment
    )

    if result.success?
      redirect_to redirect_location_for(attachable, @document_attachment),
                  notice: "Document deleted.",
                  status: :see_other
    else
      redirect_to redirect_location_for(attachable, @document_attachment),
                  alert: result.failure.error,
                  status: :see_other
    end
  end

  private

    def set_attachable
      @attachable = if params[:expense_id].present?
        current_entity.expenses.find(params.expect(:expense_id))
      elsif params[:tenancy_id].present?
        current_entity.tenancies.find(params.expect(:tenancy_id))
      else
        current_entity.properties.find(params.expect(:property_id))
      end
    end

    def set_document_attachment
      @document_attachment = current_entity.document_attachments.find(params.expect(:id))
    end

    def document_attachment_params
      params.fetch(:document_attachment, {}).permit(:file, :category, :description, :tax_year, :return_to)
    end

    def redirect_location_for(attachable, attachment = nil)
      case attachable
      when Expense
        expense_path(attachable)
      when Tenancy
        tenancy_agreement_path(attachable)
      else
        if document_attachment_params[:return_to] == "overview"
          property_path(attachable)
        else
          year = attachment&.tax_year || document_attachment_params[:tax_year].presence || Date.current.year
          property_tax_path(attachable, year: year)
        end
      end
    end
end
