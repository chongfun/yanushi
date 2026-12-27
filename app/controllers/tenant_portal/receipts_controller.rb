module TenantPortal
  class ReceiptsController < BaseController
    before_action :set_tenancy
    around_action :set_time_zone
    before_action :set_receipt

    def show
      respond_to do |format|
        format.html
        format.pdf do
          pdf_data = ::Receipts::ReceiptPdfService.call(receipt: @receipt)
          response.headers["Cache-Control"] = "private, no-store"
          send_data pdf_data,
                    filename: "receipt-#{@receipt.id}.pdf",
                    type: "application/pdf",
                    disposition: "inline"
        end
      end
    end

    private

      def current_tenancy
        @tenancy
      end

      def set_tenancy
        set_visible_tenancy(params.expect(:tenancy_id))
      end

      def set_receipt
        @receipt = @tenancy.receipts.includes(:payer_party, :superseded_receipt).find(params.expect(:id))
        raise ActiveRecord::RecordNotFound unless @periods.cover?(@receipt.received_on)
      end
  end
end
