require "rails_helper"

RSpec.describe ActivityHelper, type: :helper do
  describe "#activity_label" do
    it "writes a title-case label in sentence case" do
      expect(helper.activity_label("Security Deposit Received")).to eq("Security deposit received")
    end

    it "keeps the capitals of a record name after the dash" do
      expect(helper.activity_label("Opening Balance — Lender Escrow")).to eq("Opening balance · Lender Escrow")
    end

    it "is empty for a missing label" do
      expect(helper.activity_label(nil)).to eq("")
    end
  end

  describe "#activity_description" do
    it "writes the payment method by its display name" do
      expect(helper.activity_description("Payment received - Ach")).to eq("Payment received · ACH")
    end

    it "leaves any other description alone" do
      expect(helper.activity_description("Rent - March 2026")).to eq("Rent - March 2026")
      expect(helper.activity_description(nil)).to eq("")
    end
  end

  describe "#activity_detail" do
    it "reduces a payment description to the method's display name" do
      expect(helper.activity_detail("Payment", "Payment received - Ach")).to eq("ACH")
      expect(helper.activity_detail("Payment", "Payment received - Bank Transfer")).to eq("Bank transfer")
    end

    it "drops the label a description starts with" do
      expect(helper.activity_detail("Rent", "Rent - September 2026")).to eq("September 2026")
    end

    it "keeps a description that says something new" do
      expect(helper.activity_detail("Expense", "Monthly water and trash billing")).to eq("Monthly water and trash billing")
    end

    it "is nil when the description is blank or repeats the label" do
      expect(helper.activity_detail("Transfer", nil)).to be_nil
      expect(helper.activity_detail("Transfer", "transfer")).to be_nil
    end
  end
end
