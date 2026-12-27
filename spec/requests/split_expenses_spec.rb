require "rails_helper"

RSpec.describe "Split Expenses Workflows", type: :request do
  let(:user) { create(:user) }
  let(:entity) { user.default_entity }
  let!(:prop_a) { create(:property, entity: entity, address: "100 Main St") }
  let!(:prop_b) { create(:property, entity: entity, address: "200 Oak Ave") }
  let(:operating) { entity.default_operating_account }
  let(:escrow_asset) { entity.accounts.find_by!(key: "escrow_asset") }

  before { sign_in_as(user) }

  it "creates, renders, filters, corrects, and voids PITI and multi-property split expenses" do
    get new_expense_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Split this expense")

    form = Nokogiri::HTML(response.body)
    single_labels = form.css("#expense-kind option[value!='']").map(&:text)
    split_labels = Nokogiri::HTML.fragment(form.at_css("template[data-expense-split-target=template]").inner_html)
                           .css("[data-split-role=lineKind] option[value!='']").map(&:text)
    expect(single_labels).to include("Cleaning and maintenance", "Auto and travel", "Legal and professional")
    expect(split_labels).to eq(single_labels + [ "Mortgage principal", "Lender escrow funding" ])

    # 1. Create PITI mortgage split via HTTP
    post expenses_path, params: {
      expense: {
        split_mode: "1",
        payment_account_id: operating.id,
        amount: "2500.00",
        paid_on: "2026-02-01",
        vendor_name: "First National Mortgage",
        description: "Feb 2026 PITI",
        expense_lines_attributes: {
          "0" => { _destroy: "0", property_id: prop_a.id, line_kind: "mortgage_principal", amount: "800.00", memo: "Principal" },
          "1" => { _destroy: "0", property_id: prop_a.id, line_kind: "mortgage_interest", amount: "1200.00", memo: "Interest" },
          "2" => { _destroy: "0", property_id: prop_a.id, line_kind: "escrow_funding", amount: "500.00", memo: "Escrow" }
        }
      }
    }
    piti = entity.expenses.order(:id).last!
    expect(response).to redirect_to(expense_path(piti))

    get expense_path(piti)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("How it was split")
    expect(response.body).to include("Mortgage principal")
    expect(response.body).to include("Mortgage interest")
    expect(response.body).to include("Lender escrow funding")

    # 2. Create multi-property split expense via HTTP
    post expenses_path, params: {
      expense: {
        split_mode: "1",
        payment_account_id: operating.id,
        amount: "900.00",
        paid_on: "2026-03-05",
        vendor_name: "Umbrella Insurance Co",
        expense_lines_attributes: {
          "0" => { _destroy: "0", property_id: prop_a.id, line_kind: "insurance", amount: "500.00" },
          "1" => { _destroy: "0", property_id: prop_b.id, line_kind: "insurance", amount: "400.00" }
        }
      }
    }
    shared = entity.expenses.order(:id).last!
    expect(response).to redirect_to(expense_path(shared))

    get expense_path(shared)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("100 Main St")
    expect(response.body).to include("200 Oak Ave")

    # Eligible tenancies & reimbursement form on split expense
    unit_a1 = create(:rentable_unit, property: prop_a, name: "Unit A1")
    tenancy_a1 = create(:tenancy, rentable_unit: unit_a1)
    create(:tenancy_party, tenancy: tenancy_a1, party: create(:party, entity: entity))
    get new_expense_reimbursement_path(shared)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Multiple properties (2)")

    # Turbo Stream failure on nested property split submission
    post property_expenses_path(prop_a, format: :turbo_stream), params: {
      expense: {
        split_mode: "1",
        payment_account_id: operating.id,
        amount: "500.00",
        paid_on: "2026-03-10",
        expense_lines_attributes: {
          "0" => { _destroy: "0", property_id: prop_a.id, line_kind: "repairs", amount: "200.00" }
        }
      }
    }
    expect(response).to have_http_status(:unprocessable_content)

    # 3. Index filters across multi-property split lines
    get expenses_path(property_id: prop_b.id)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Umbrella Insurance Co")
    expect(response.body).not_to include("First National Mortgage")

    get expenses_path(expense_kind: "mortgage_principal")
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("First National Mortgage")

    # 4. Failed split POST returns 422 preserving split mode
    post expenses_path, params: {
      expense: {
        split_mode: "1",
        payment_account_id: operating.id,
        amount: "500.00",
        paid_on: "2026-03-10",
        expense_lines_attributes: {
          "0" => { _destroy: "0", property_id: prop_a.id, line_kind: "repairs", amount: "200.00" }
        }
      }
    }
    expect(response).to have_http_status(:unprocessable_content)

    # 5. Correction of split expense via HTTP
    get correction_expense_path(shared)
    expect(response).to have_http_status(:ok)

    post correct_expense_path(shared), params: {
      expense: {
        split_mode: "1",
        payment_account_id: operating.id,
        amount: "950.00",
        paid_on: "2026-03-06",
        vendor_name: "Umbrella Insurance Updated",
        expense_lines_attributes: {
          "0" => { _destroy: "0", property_id: prop_a.id, line_kind: "insurance", amount: "550.00" },
          "1" => { _destroy: "0", property_id: prop_b.id, line_kind: "insurance", amount: "400.00" }
        }
      }
    }
    rep = entity.expenses.order(:id).last!
    expect(response).to redirect_to(expense_path(rep))
    expect(rep.amount_cents).to eq(95_000)

    # 6. Header-only split correction & invalid split correction rendering 422
    post correct_expense_path(rep), params: {
      expense: {
        vendor_name: "Umbrella Insurance Header Update",
        external_reference: "INV-99",
        description: "Updated memo"
      }
    }
    rep2 = entity.expenses.order(:id).last!
    expect(response).to redirect_to(expense_path(rep2))
    expect(rep2.expense_lines.count).to eq(2)

    post correct_expense_path(rep2), params: {
      expense: {
        split_mode: "1",
        amount: "100.00",
        expense_lines_attributes: {
          "0" => { _destroy: "0", property_id: prop_a.id, line_kind: "insurance", amount: "500.00" }
        }
      }
    }
    expect(response).to have_http_status(:unprocessable_content)

    # 7. Nested property split submission & mismatch guard
    post property_expenses_path(prop_a), params: {
      expense: {
        split_mode: "1",
        payment_account_id: operating.id,
        amount: "300.00",
        paid_on: "2026-04-01",
        expense_lines_attributes: {
          "0" => { _destroy: "0", line_kind: "mortgage_principal", amount: "100.00" },
          "1" => { _destroy: "0", line_kind: "mortgage_interest", amount: "200.00" }
        }
      }
    }
    expect(response).to redirect_to(property_activity_path(prop_a))

    post property_expenses_path(prop_a), params: {
      expense: {
        split_mode: "1",
        payment_account_id: operating.id,
        amount: "100.00",
        paid_on: "2026-04-01",
        expense_lines_attributes: {
          "0" => { _destroy: "0", property_id: prop_b.id, line_kind: "repairs", amount: "100.00" }
        }
      }
    }
    expect(response).to have_http_status(:unprocessable_content)

    # 8. Single-line correction omitting property_id, expense_kind, amount, and paid_on preserves defaults
    single = Expenses::CreateService.call(
      property: prop_a, expense_kind: "repairs", amount: "120.00", paid_on: "2026-04-05"
    ).value!.data[:expense]
    post correct_expense_path(single), params: {
      expense: { description: "Description only update" }
    }
    single_rep = entity.expenses.order(:id).last!
    expect(response).to redirect_to(expense_path(single_rep))
    expect(single_rep.amount_cents).to eq(12_000)

    # 9. Voiding split expense reverses the multi-line entry
    post void_expense_path(rep2)
    expect(response).to redirect_to(expense_path(rep2))
    expect(rep2.reload).to be_voided
  end


  it "accepts split lines sent as a list" do
    post expenses_path, params: {
      expense: {
        split_mode: "1",
        payment_account_id: operating.id,
        amount: "900.00",
        paid_on: "2026-03-05",
        expense_lines_attributes: [
          { property_id: prop_a.id, line_kind: "insurance", amount: "500.00" },
          { property_id: prop_b.id, line_kind: "insurance", amount: "400.00" }
        ]
      }
    }

    expense = entity.expenses.sole
    expect(response).to redirect_to(expense_path(expense))
    expect(expense.expense_lines.map { |line| [ line.property, line.amount_cents ] }).to contain_exactly([ prop_a, 50_000 ], [ prop_b, 40_000 ])
  end

  it "keeps the lines as typed when a correction is refused, and marks what needs a fix" do
    expense = Expenses::CreateService.call(
      property: prop_a, expense_kind: "repairs", amount: "120.00", paid_on: "2026-04-05"
    ).value!.data[:expense]

    post correct_expense_path(expense), params: {
      expense: {
        split_mode: "1", payment_account_id: operating.id, amount: "0", paid_on: "2026-04-05",
        expense_lines_attributes: {
          "0" => { _destroy: "1", property_id: prop_a.id, line_kind: "repairs", amount: "5.00" },
          "1" => { _destroy: "0", property_id: prop_b.id, line_kind: "repairs", amount: "120.00", memo: "Gutter" }
        }
      }
    }

    expect(response).to have_http_status(:unprocessable_content)
    page = Nokogiri::HTML(response.body)
    expect(page.css("[role=alert] li").map(&:text)).to eq([ "Expense amount must be greater than zero" ])
    expect(page.at_css("#expense_amount")["aria-invalid"]).to eq("true")
    expect(page.at_css(%([name="expense[split_mode]"]))["value"]).to eq("1")
    expect(page.at_css(%([name="expense[expense_lines_attributes][0][property_id]"] option[selected]))["value"]).to eq(prop_b.id.to_s)
    expect(page.at_css(%([name="expense[expense_lines_attributes][0][amount]"]))["value"]).to eq("120.00")
    expect(page.at_css(%([name="expense[expense_lines_attributes][0][memo]"]))["value"]).to eq("Gutter")
    expect(page.at_css(%([name="expense[expense_lines_attributes][1][amount]"]))).to be_nil
    expect(expense.reload).to be_active
  end

  it "says why a split in closed books wasn't recorded and keeps its lines" do
    entity.update!(books_closed_through: Date.new(2025, 12, 31))
    interest = { property_id: prop_a.id, line_kind: "mortgage_interest", amount: "1200.00", memo: "Interest" }
    principal = { property_id: prop_a.id, line_kind: "mortgage_principal", amount: "800.00", memo: "Principal" }

    [ [ interest, principal ], [ interest ] ].each do |lines|
      expect {
        post expenses_path(format: :html), params: {
          expense: {
            split_mode: "1", payment_account_id: operating.id, paid_on: "2025-12-01",
            amount: lines.sum { |line| line[:amount].to_d }.to_s,
            expense_lines_attributes: lines.each_with_index.to_h { |line, index| [ index.to_s, line ] }
          }
        }
      }.not_to change { [ Expense.count, ExpenseLine.count, JournalEntry.count ] }

      expect(response).to have_http_status(:unprocessable_content)
      page = Nokogiri::HTML(response.body)
      expect(page.css("[role=alert] li").map(&:text)).to eq([
        "Accounting period is closed through 2025-12-31. Reopen the period to post entries on or before that date."
      ])
      lines.each_with_index do |line, index|
        field = "expense[expense_lines_attributes][#{index}]"
        expect(page.at_css(%([name="#{field}[amount]"]))["value"]).to eq(line[:amount])
        expect(page.at_css(%([name="#{field}[memo]"]))["value"]).to eq(line[:memo])
      end
    end
  end
end
