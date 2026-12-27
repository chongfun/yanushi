require "rails_helper"

RSpec.describe "FactoryBot factories" do
  it "produces valid records for every factory and trait" do
    expect { FactoryBot.lint(traits: true) }.not_to raise_error
  end
end
