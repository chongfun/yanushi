require "rails_helper"

RSpec.describe "Field names in config/locales/en.yml" do
  model_names = I18n.t("activerecord.attributes", locale: :en)

  model_names.each do |model_key, names|
    model = model_key.to_s.classify.constantize

    names.each_key do |attribute|
      it "names a real #{model.name} attribute for #{attribute}" do
        known = model.attribute_names + model.reflect_on_all_associations.map { |a| a.name.to_s }

        expect(known).to include(attribute.to_s)
      end
    end
  end

  it "uses the form label in a validation message" do
    expense = Expense.new
    expense.valid?

    expect(expense.errors.full_messages).to include("Category can't be blank", "Amount can't be blank")
  end
end
