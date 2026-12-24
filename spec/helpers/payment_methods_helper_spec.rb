require "rails_helper"

RSpec.describe PaymentMethodsHelper, type: :helper do
  describe "#payment_method_label" do
    it "names the known methods the way people write them" do
      expect(helper.payment_method_label("zelle")).to eq("Zelle")
      expect(helper.payment_method_label("ach")).to eq("ACH")
      expect(helper.payment_method_label("bank_transfer")).to eq("Bank transfer")
    end

    it "accepts a value that has not been normalized yet" do
      expect(helper.payment_method_label(" ACH ")).to eq("ACH")
    end

    it "falls back to title case for a method outside the list" do
      expect(helper.payment_method_label("money_order")).to eq("Money Order")
    end

    it "is nil when there is no method" do
      expect(helper.payment_method_label(nil)).to be_nil
      expect(helper.payment_method_label("  ")).to be_nil
    end

    it "can be called without a view" do
      expect(described_class.payment_method_label("venmo")).to eq("Venmo")
    end
  end

  describe "#payment_method_options" do
    it "offers every known method by name" do
      expect(helper.payment_method_options).to include([ "Zelle", "zelle" ], [ "ACH", "ach" ], [ "Other", "other" ])
    end

    it "keeps a record's own method when it is outside the list" do
      expect(helper.payment_method_options("money_order")).to include([ "Money Order", "money_order" ])
    end

    it "does not repeat a known method" do
      options = helper.payment_method_options("Zelle")

      expect(options.count { |_label, value| value == "zelle" }).to eq(1)
    end
  end
end
