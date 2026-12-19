require "rails_helper"

RSpec.describe "OpeningBalances", type: :request do
  let(:user) { create(:user) }
  let(:entity) { user.default_entity }
  let(:cash) { entity.accounts.find_by!(key: "cash") }
  let(:other_user) { create(:user) }
  let(:other_entity) { other_user.default_entity }

  before { sign_in_as(user) }

  it "lists, creates, voids opening balances and isolates entities" do
    get opening_balances_path
    expect(response).to have_http_status(:ok)

    get new_opening_balance_path
    expect(response).to have_http_status(:ok)

    expect {
      post opening_balances_path, params: {
        opening_balance: {
          account_id: cash.id,
          direction: "debit",
          occurred_on: "2026-01-01",
          amount: "2500.00",
          memo: "Day 0 bank balance"
        }
      }
    }.to change(OpeningBalance, :count).by(1)

    expect(response).to redirect_to(opening_balances_path)
    ob = OpeningBalance.order(:id).last
    expect(ob.amount_cents).to eq(250_000)

    # Validation error re-renders form with 422
    post opening_balances_path, params: {
      opening_balance: { account_id: cash.id, direction: "debit", occurred_on: "2026-01-01", amount: "0" }
    }
    expect(response).to have_http_status(:unprocessable_content)

    # Void succeeds for owner and 404s for another entity
    foreign_ob = Accounting::OpeningBalances::CreateService.call(
      entity: other_entity,
      account: other_entity.accounts.find_by!(key: "cash"),
      direction: "debit",
      occurred_on: Date.new(2026, 1, 1),
      amount_cents: 50_000
    ).value!.data[:opening_balance]

    post void_opening_balance_path(foreign_ob)
    expect(response).to have_http_status(:not_found)

    post void_opening_balance_path(ob)
    expect(response).to redirect_to(opening_balances_path)
    expect(ob.reload).to be_voided

    post void_opening_balance_path(ob)
    expect(response).to redirect_to(opening_balances_path)
    follow_redirect!
    expect(response.body).to include("already been voided")

    get opening_balances_path
    expect(response.body).to include("Voided")
  end
end
