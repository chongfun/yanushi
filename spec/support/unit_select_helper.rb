module UnitSelectHelper
  # Looks only at the unit dropdowns. A search of the whole page for value="7"
  # also matches a property, party or category that happens to have the ID 7.
  def expect_unit_not_offered(unit)
    selects = Nokogiri::HTML(response.body).css("select[name$='[rentable_unit_id]']")
    expect(selects).not_to be_empty, "expected the page to have a unit dropdown"
    expect(selects.css("option").pluck("value")).not_to include(unit.id.to_s)
  end
end

RSpec.configure do |config|
  config.include UnitSelectHelper, type: :request
end
