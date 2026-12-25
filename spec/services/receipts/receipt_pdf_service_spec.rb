require "rails_helper"

RSpec.describe Receipts::ReceiptPdfService, type: :service do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:entity, name: "Walker Holdings") }
  let(:property) { create(:property, entity: user, address: "123 Main St") }
  let(:unit) { create(:rentable_unit, property: property, name: "Unit 4B") }
  let(:tenancy) { create(:tenancy, rentable_unit: unit) }
  let(:payer_party) { create(:party, entity: user, display_name: "Alice Walker") }
  let(:receipt) do
    create(:receipt,
      entity: user,
      tenancy: tenancy,
      payer_party: payer_party,
      amount_cents: 125_000,
      received_on: Date.new(2026, 1, 5),
      payment_method: "zelle",
      external_reference: "ZEL123",
      memo: "January Rent"
    )
  end

  def runs(subject_receipt = receipt)
    pdf_text_runs(described_class.call(receipt: subject_receipt))
  end

  describe ".call" do
    it "leads with the amount and a sentence saying who paid, when and how" do
      travel_to(Time.zone.local(2026, 2, 1, 12)) do
        expect(runs).to eq([
          "Walker Holdings",
          "Payment receipt", "No. #{receipt.id}",
          "$1,250.00",
          "Received from Alice Walker on January 5, 2026, by Zelle.",
          "For", "123 Main St · #{unit.display_name}",
          "Reference", "ZEL123",
          "Received by", "Walker Holdings",
          "Memo", "January Rent",
          "Walker Holdings · Prepared Feb 1, 2026", "Page 1 of 1"
        ])
      end
    end

    it "puts the landlord's tenant-facing name and contact details in the letterhead" do
      user.update!(tenant_facing_name: "Evergreen Rentals", mailing_address: "84 Maple Avenue", phone_number: "(541) 555-0142", email_address: "office@example.com")

      expect(runs.first(4)).to eq([ "Evergreen Rentals", "84 Maple Avenue", "(541) 555-0142", "office@example.com" ])
      expect(runs).not_to include("Walker Holdings")
    end

    it "leaves the payment method out of the sentence when the receipt has none" do
      allow(receipt).to receive(:payment_method).and_return(nil)

      expect(runs).to include("Received from Alice Walker on January 5, 2026.")
    end

    it "leaves the tenancy's record number out" do
      expect(runs.join(" ")).not_to include("Tenancy")
    end

    it "titles the document, so a reader's tab does not show a file name" do
      document = pdf_document(described_class.call(receipt: receipt))

      expect(document.trailer.info[:Title]).to eq("Payment receipt ##{receipt.id}")
    end

    it "says a voided receipt is voided" do
      receipt.update_columns(voided_at: Time.current)

      expect(runs[3]).to eq("This receipt has been voided and is no longer active.")
    end

    it "names the receipt that replaced a corrected one" do
      replacement = create(:receipt, tenancy: tenancy, payer_party: payer_party)
      receipt.update_columns(voided_at: Time.current, superseded_by_id: replacement.id)

      expect(runs[3]).to eq("This receipt has been corrected and replaced by receipt ##{replacement.id}.")
    end

    it "names the receipt a replacement stands in for" do
      original = create(:receipt, tenancy: tenancy, payer_party: payer_party)
      original.update_columns(voided_at: Time.current, superseded_by_id: receipt.id)

      expect(runs[3]).to eq("This receipt replaces receipt ##{original.id}.")
    end

    it "leaves out the reference and the memo when the receipt has neither" do
      receipt.update_columns(external_reference: nil, memo: nil)

      expect(runs).not_to include("Reference")
      expect(runs).not_to include("Memo")
    end

    it "draws a receipt whose text is outside Western European letters" do
      receipt.update_columns(memo: "家賃 → thanks 🙏", external_reference: "Ref №7")
      payer_party.update_columns(display_name: "Zoë Łukasz")

      text = runs(receipt.reload)

      expect(text).to include("Received from Zoe Lukasz on January 5, 2026, by Zelle.")
      expect(text[text.index("Memo") + 1]).to eq("?? ? thanks ?")
    end

    it "wraps a long memo and a long reference inside the page" do
      receipt.update_columns(memo: "Partial rent. " * 30, external_reference: "Z" * 120)

      document = pdf_document(described_class.call(receipt: receipt))

      expect(document.pages.count).to eq(1)
    end

    it "prints all of a memo that is longer than a page" do
      receipt.update_columns(memo: "Partial rent. " * 600)

      data = described_class.call(receipt: receipt)
      text = pdf_text_runs(data)

      expect(pdf_document(data).pages.count).to eq(2)
      expect(text.join(" ").scan("Partial rent.").size).to eq(600)
      expect(text.index("Received by")).to be < text.index("Memo")
      expect(text.grep(/\APage/)).to eq([ "Page 1 of 2", "Page 2 of 2" ])
    end

    it "names an unknown payer and leaves the place out when the receipt has neither" do
      allow(receipt).to receive_messages(payer_party: nil, tenancy: nil)

      expect(runs).to include("Received from an unknown payer on January 5, 2026, by Zelle.")
      expect(runs).not_to include("For")
    end

    it "names a stand-in landlord when the receipt has lost its entity" do
      allow(receipt).to receive(:entity).and_return(nil)

      expect(runs.first).to eq("Landlord")
    end

    it "prints the address alone when the tenancy has no unit" do
      receipt
      allow(tenancy).to receive(:rentable_unit).and_return(nil)
      allow(receipt).to receive(:tenancy).and_return(tenancy)

      expect(runs).to include("123 Main St")
    end
  end
end
