require "rails_helper"

RSpec.describe FormErrorsHelper, type: :helper do
  let(:party) { Party.new }

  it "counts one field in the singular" do
    party.errors.add(:display_name, "can't be blank")

    expect(helper.form_error_summary("Party couldn't be saved", party.errors))
      .to eq("Party couldn't be saved. 1 field needs a fix.")
  end

  it "counts several fields in the plural" do
    party.errors.add(:display_name, "can't be blank")
    party.errors.add(:party_type, "is not included in the list")

    expect(helper.form_error_summary("Party couldn't be saved", party.errors))
      .to eq("Party couldn't be saved. 2 fields need a fix.")
  end

  it "counts errors on an amount and its cents column as one field" do
    receipt = Receipt.new
    receipt.errors.add(:amount, :blank)
    receipt.errors.add(:amount_cents, :not_a_number)

    expect(helper.form_error_summary("Receipt couldn't be recorded", receipt.errors))
      .to eq("Receipt couldn't be recorded. 1 field needs a fix.")
  end

  it "counts errors on a record and its id column as one field" do
    receipt = Receipt.new
    receipt.errors.add(:tenancy, :blank)
    receipt.errors.add(:tenancy_id, "Tenancy is required")

    expect(helper.form_error_summary("Receipt couldn't be recorded", receipt.errors))
      .to eq("Receipt couldn't be recorded. 1 field needs a fix.")
  end

  it "leaves the field count out when the problem is with the whole form" do
    party.errors.add(:base, "The accounting period is closed")

    expect(helper.form_error_summary("Party couldn't be saved", party.errors)).to eq("Party couldn't be saved.")
  end

  describe "#mark_invalid_field" do
    let(:input) { '<input class="yn-input" type="text" name="party[display_name]" id="party_display_name">' }

    def field_in(html)
      Nokogiri::HTML5.fragment(html).at_css("input, select, textarea")
    end

    it "marks the field and prints the message under it" do
      html = helper.mark_invalid_field(input, "can't be blank")

      field = field_in(html)
      expect(field["aria-invalid"]).to eq("true")
      expect(field["class"]).to eq("yn-input yn-field-invalid")
      expect(field["aria-describedby"]).to eq("party_display_name-error")
      expect(Nokogiri::HTML5.fragment(html).at_css("p#party_display_name-error.yn-error-text").text).to eq("can't be blank")
      expect(html).to be_html_safe
    end

    it "keeps a hint the field already points at" do
      html = helper.mark_invalid_field(input.sub(">", ' aria-describedby="name-hint">'), "can't be blank")

      expect(field_in(html)["aria-describedby"]).to eq("name-hint party_display_name-error")
    end

    it "escapes the message" do
      html = helper.mark_invalid_field(input, "<b>bad</b>")

      expect(html).to include("&lt;b&gt;bad&lt;/b&gt;")
    end

    it "leaves a label alone" do
      label = '<label class="yn-label" for="party_display_name">Name</label>'

      expect(helper.mark_invalid_field(label, "can't be blank")).to eq(label)
    end

    it "leaves a field the view has already marked alone" do
      marked = input.sub(">", ' aria-invalid="true">')

      expect(helper.mark_invalid_field(marked, "can't be blank")).to eq(marked)
    end

    it "leaves the field alone when there is no message" do
      expect(helper.mark_invalid_field(input, nil)).to eq(input)
    end

    it "marks a checkbox without printing a message beside it" do
      html = helper.mark_invalid_field('<input type="checkbox" name="x" id="x">', "must be accepted")

      expect(field_in(html)["aria-invalid"]).to eq("true")
      expect(html).not_to include("yn-error-text")
    end

    it "marks a field that has no id without pointing it at a message" do
      html = helper.mark_invalid_field('<select name="x"></select>', "can't be blank")

      expect(field_in(html)["aria-invalid"]).to eq("true")
      expect(html).not_to include("yn-error-text")
    end
  end

  describe "#form_error_messages" do
    it "puts the form label in front of a Rails message" do
      party.errors.add(:display_name, :blank)

      expect(helper.form_error_messages(party.errors)).to eq([ "Legal or display name can't be blank" ])
    end

    it "shows a message that is already a sentence as written" do
      receipt = Receipt.new
      receipt.errors.add(:amount, "Amount must be greater than 0")

      expect(helper.form_error_messages(receipt.errors)).to eq([ "Amount must be greater than 0" ])
    end

    it "lists a repeated sentence once" do
      receipt = Receipt.new
      receipt.errors.add(:tenancy_id, "Tenancy is required")
      receipt.errors.add(:base, "Tenancy is required")

      expect(helper.form_error_messages(receipt.errors)).to eq([ "Tenancy is required" ])
    end
  end
end
