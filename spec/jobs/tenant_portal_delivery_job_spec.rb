require "rails_helper"

RSpec.describe TenantPortalDeliveryJob, type: :job do
  it "inherits from ActionMailer::MailDeliveryJob" do
    expect(described_class.superclass).to eq(ActionMailer::MailDeliveryJob)
  end

  it "disables logging job arguments to avoid leaking invitation tokens" do
    expect(described_class.log_arguments).to be(false)
  end
end
