require "rails_helper"

RSpec.describe "Pagination", type: :request do
  let(:user) { create(:user) }

  before do
    stub_const("Pagination::PER_PAGE", 2)
    sign_in_as(user)
    %w[Ada Ben Cal].each { |name| create(:party, entity: user.default_entity, display_name: name) }
  end

  def names_on(page)
    get parties_path(page: page)
    expect(response).to have_http_status(:ok)
    %w[Ada Ben Cal].select { |name| response.body.include?(name) }
  end

  it "splits the list into pages" do
    expect(names_on(1)).to eq(%w[Ada Ben])
    expect(names_on(2)).to eq(%w[Cal])
  end

  it "shows the nearest real page for a page out of range" do
    expect(names_on(0)).to eq(%w[Ada Ben])
    expect(names_on("junk")).to eq(%w[Ada Ben])
    expect(names_on(99)).to eq(%w[Cal])
  end
end
