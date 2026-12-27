require "rails_helper"

RSpec.describe "Expenses", type: :request do
  let(:user) { create(:user) }
  let(:other_user) { create(:user) }
  let(:property) { create(:property, entity: user.default_entity) }
  let(:other_property) { create(:property, entity: other_user.default_entity) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:other_unit) { create(:rentable_unit, property: other_property) }
  let(:tenancy) { create(:tenancy, rentable_unit: unit) }
  let!(:expense) do
    res = Expenses::CreateService.call(
      property: property,
      expense_kind: "repairs",
      amount_cents: 10_000,
      paid_on: Date.today
    )
    res.value!.data[:expense]
  end

  before do
    sign_in_as(user)
  end

  describe "GET /index" do
    it "renders a successful response" do
      get expenses_url
      expect(response).to be_successful
    end

    it "renders an unfiltered empty state when nothing is recorded" do
      sign_in_as(other_user)

      get expenses_url
      expect(response).to be_successful
      expect(response.body).to include("No expenses recorded yet")
      expect(response.body).not_to include("Clear filters")
    end

    context "with filters" do
      let(:beta_property) { create(:property, entity: user.default_entity, address: "200 Beta Blvd") }

      let!(:insurance_expense) do
        Expenses::CreateService.call(
          property: property,
          expense_kind: "insurance",
          amount_cents: 60_000,
          paid_on: Date.new(2025, 3, 1),
          vendor_name: "Acme Insurance",
          description: "Annual policy",
          external_reference: "POL-77"
        ).value!.data[:expense]
      end

      let!(:utilities_expense) do
        Expenses::CreateService.call(
          property: beta_property,
          expense_kind: "utilities",
          amount_cents: 25_000,
          paid_on: Date.new(2026, 4, 1),
          vendor_name: "City Water"
        ).value!.data[:expense]
      end

      it "offers the filter fields with labels" do
        get expenses_url
        expect(response.body).to include('for="ex-property"')
        expect(response.body).to include('id="ex-property"')
        expect(response.body).to include('for="ex-year"')
        expect(response.body).to include('id="ex-year"')
        expect(response.body).to include('for="ex-category"')
        expect(response.body).to include('id="ex-category"')
        expect(response.body).to include('for="ex-search"')
        expect(response.body).to include('id="ex-search"')
        expect(response.body).to include("All properties")
        expect(response.body).to include("All years")
        expect(response.body).to include("All categories")
        expect(response.body).to include(">2025<")
      end

      it "filters by property" do
        get expenses_url, params: { property_id: beta_property.id }
        expect(response).to be_successful
        expect(response.body).to include("City Water")
        expect(response.body).not_to include("Acme Insurance")
        expect(response.body).to include("Clear filters")
      end

      it "filters by year" do
        get expenses_url, params: { year: "2025" }
        expect(response).to be_successful
        expect(response.body).to include("Acme Insurance")
        expect(response.body).not_to include("City Water")
      end

      it "filters by category" do
        get expenses_url, params: { expense_kind: "utilities" }
        expect(response).to be_successful
        expect(response.body).to include("City Water")
        expect(response.body).not_to include("Acme Insurance")
      end

      it "searches vendor, description, and reference" do
        get expenses_url, params: { search: "acme" }
        expect(response.body).to include("Acme Insurance")
        expect(response.body).not_to include("City Water")

        get expenses_url, params: { search: "annual pol" }
        expect(response.body).to include("Acme Insurance")
        expect(response.body).not_to include("City Water")

        get expenses_url, params: { search: "POL-77" }
        expect(response.body).to include("Acme Insurance")
        expect(response.body).not_to include("City Water")
      end

      it "sums only matching split lines for Total paid and Voided under property or category filters" do
        shared = Expenses::CreateService.call(
          entity: user.default_entity,
          payment_account: user.default_entity.default_operating_account,
          paid_on: Date.new(2026, 5, 1),
          amount: "1000.00",
          vendor_name: "Shared Umbrella",
          lines: [
            { property: property, line_kind: "insurance", amount: "600.00" },
            { property: beta_property, line_kind: "insurance", amount: "400.00" }
          ]
        ).value!.data[:expense]
        voided_shared = Expenses::CreateService.call(
          entity: user.default_entity,
          payment_account: user.default_entity.default_operating_account,
          paid_on: Date.new(2026, 5, 2),
          amount: "500.00",
          vendor_name: "Voided Shared",
          lines: [
            { property: property, line_kind: "insurance", amount: "300.00" },
            { property: beta_property, line_kind: "insurance", amount: "200.00" }
          ]
        ).value!.data[:expense]
        Expenses::VoidService.call(expense: voided_shared, entity: user.default_entity)

        Expenses::CreateService.call(
          entity: user.default_entity,
          payment_account: user.default_entity.default_operating_account,
          paid_on: Date.new(2026, 5, 3),
          amount: "2500.00",
          vendor_name: "PITI Bill",
          lines: [
            { property: property, line_kind: "mortgage_principal", amount: "800.00" },
            { property: property, line_kind: "mortgage_interest", amount: "1200.00" },
            { property: property, line_kind: "escrow_funding", amount: "500.00" }
          ]
        )

        # beta_property has City Water ($250) + Shared Umbrella line ($400) = $650 active, $200 voided
        get expenses_url, params: { property_id: beta_property.id }
        expect(response).to be_successful
        expect(response.body).to match(/Total paid<\/dt>\s*<dd[^>]*>\$650\.00<\/dd>/)
        expect(response.body).to match(/Voided \(excluded\)<\/dt>\s*<dd[^>]*>\$200\.00<\/dd>/)

        # mortgage_interest sums only the $1,200 line, not the $2,500 PITI total
        get expenses_url, params: { expense_kind: "mortgage_interest" }
        expect(response).to be_successful
        expect(response.body).to match(/Total paid<\/dt>\s*<dd[^>]*>\$1,200\.00<\/dd>/)

        # Combined property + category filter excludes expenses where property and category are on different lines
        get expenses_url, params: { property_id: beta_property.id, expense_kind: "mortgage_interest" }
        expect(response).to be_successful
        expect(response.body).not_to include("PITI Bill")
        expect(shared).to be_persisted
      end

      it "treats wildcard characters in the search as literals" do
        get expenses_url, params: { search: "%" }
        expect(response).to be_successful
        expect(response.body).to include("No expenses match these filters")
      end

      it "composes property, year, category, and search filters" do
        get expenses_url, params: { property_id: property.id, year: "2025", expense_kind: "insurance", search: "acme" }
        expect(response).to be_successful
        expect(response.body).to include("Acme Insurance")
        expect(response.body).not_to include("City Water")

        get expenses_url, params: { property_id: property.id, expense_kind: "utilities" }
        expect(response).to be_successful
        expect(response.body).to include("No expenses match these filters")
        expect(response.body).to include("Clear filters")
      end

      it "ignores an unknown category, an unparseable year, and a property that is not the user's" do
        get expenses_url, params: { expense_kind: "not-a-category", year: "nope", property_id: other_property.id }
        expect(response).to be_successful
        expect(response.body).to include("Acme Insurance")
        expect(response.body).to include("City Water")
      end

      it "totals the filtered list rather than the visible page" do
        get expenses_url, params: { year: "2025" }
        expect(response).to be_successful
        expect(response.body).to include("Total paid")
        expect(response.body).to include("$600.00")
        expect(response.body).not_to include("$250.00")

        get expenses_url, params: { property_id: beta_property.id }
        expect(response.body).to include("$250.00")
        expect(response.body).not_to include("$600.00")
      end

      it "excludes voided expenses from the total and reports them separately" do
        Expenses::VoidService.call(expense: insurance_expense, entity: user.default_entity)

        get expenses_url, params: { year: "2025" }
        expect(response).to be_successful
        expect(response.body).to include("Voided (excluded)")
        expect(response.body).to include("$600.00")
        expect(response.body).to include("$0.00")
      end

      it "carries the filters through pagination" do
        create_list(:expense, 26, property: property, expense_kind: "supplies", paid_on: Date.new(2024, 5, 1), vendor_name: "Bulk Supplies")

        get expenses_url, params: { year: "2024", expense_kind: "supplies" }
        expect(response).to be_successful
        expect(response.body).to include(CGI.escapeHTML(expenses_path(year: "2024", expense_kind: "supplies", page: 2)))

        get expenses_url, params: { year: "2024", expense_kind: "supplies", page: 2 }
        expect(response).to be_successful
        expect(response.body).to include("Bulk Supplies")
        expect(response.body).to include(CGI.escapeHTML(expenses_path(year: "2024", expense_kind: "supplies", page: 1)))
      end
    end
  end

  describe "GET /new" do
    it "renders a successful response and filters out other user data" do
      get new_expense_url
      expect(response).to be_successful
      expect(response.body).not_to include(other_property.address)
    end

    it "sets property when property_id is passed in nested route" do
      get new_property_expense_url(property)
      expect(response).to be_successful
      expect(response.body).to include(property.address)
      expect(response.body).to match(/action="[^"]*properties\/#{property.id}\/expenses(\.html|\?format=html)"/)
    end
  end

  describe "POST /create" do
    it "creates an expense with valid parameters" do
      expect {
        post expenses_url, params: {
          expense: {
            amount: "100.00",
            expense_kind: "repairs",
            description: "Faucet repair",
            paid_on: Date.today,
            property_id: property.id
          }
        }
      }.to change(Expense, :count).by(1)
       .and change(JournalEntry, :count).by(1)

      expect(response).to redirect_to(expense_url(Expense.last))
    end

    it "ignores submitted amount_cents parameter and creates with amount" do
      expect {
        post expenses_url, params: {
          expense: {
            amount: "100.00",
            amount_cents: 1,
            expense_kind: "repairs",
            description: "Faucet repair",
            paid_on: Date.today,
            property_id: property.id
          }
        }
      }.to change(Expense, :count).by(1)

      expense = Expense.last
      expect(expense.amount_cents).to eq(10_000)
      expect(expense.amount).to eq(100.00)
    end

    it "fails to create an expense when property_id is blank and renders full HTML with ARIA error associations" do
      expect {
        post expenses_url(format: :html), params: {
          expense: {
            amount: "100.00",
            expense_kind: "repairs",
            description: "Faucet",
            paid_on: Date.today,
            property_id: ""
          }
        }
      }.not_to change(Expense, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.media_type).to eq("text/html")
      expect(response.body).to include('aria-describedby="expense-property-error"')
      expect(response.body).to include('id="expense-property-error"')
    end

    it "lists each blank field once and shows no toast" do
      post expenses_url(format: :html), params: { expense: { property_id: property.id, expense_kind: "", amount: "", paid_on: "" } }

      expect(response).to have_http_status(:unprocessable_content)
      page = Nokogiri::HTML(response.body)
      expect(page.css("[role=alert] li").map(&:text))
        .to eq([ "Amount can't be blank", "Paid on can't be blank", "Category can't be blank" ])
      expect(page.css("#flash-messages [role=alert]")).to be_empty
    end

    it "renders field-level ARIA error attributes for amount and category on validation failure" do
      post expenses_url(format: :html), params: {
        expense: {
          amount: "-50.00",
          expense_kind: "repairs",
          description: "Faucet",
          paid_on: Date.today,
          property_id: property.id
        }
      }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.media_type).to eq("text/html")
      expect(response.body).to include('aria-describedby="expense-amount-error"')
      expect(response.body).to include('id="expense-amount-error"')

      post expenses_url(format: :html), params: {
        expense: {
          amount: "50.00",
          expense_kind: "",
          description: "Faucet",
          paid_on: Date.today,
          property_id: property.id
        }
      }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.media_type).to eq("text/html")
      expect(response.body).to include('aria-describedby="expense-kind-error"')
      expect(response.body).to include('id="expense-kind-error"')
    end

    it "preserves blank amount and blank date on validation failure without defaulting" do
      post expenses_url(format: :html), params: {
        expense: {
          amount: "",
          expense_kind: "repairs",
          description: "Faucet",
          paid_on: "",
          property_id: property.id
        }
      }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include('id="expense-amount-error"')
      expect(response.body).to include('id="expense-date-error"')
      # Value attributes should not contain 0.00 or today's date
      expect(response.body).not_to include('id="expense-amount" placeholder="0.00" required="required" value="0.00"')
      expect(response.body).not_to include("value=\"#{Date.current}\"")
    end

    it "creates nested expense and redirects to property activity path" do
      expect {
        post property_expenses_url(property), params: {
          expense: {
            amount: "100.00",
            expense_kind: "repairs",
            description: "Faucet",
            paid_on: Date.today
          }
        }
      }.to change(Expense, :count).by(1)

      expect(response).to redirect_to(property_activity_path(property))
    end

    it "creates nested expense via Turbo Stream and updates property summary/activity" do
      expect {
        post property_expenses_url(property, format: :turbo_stream), params: {
          expense: {
            amount: "100.00",
            expense_kind: "repairs",
            description: "Faucet",
            paid_on: Date.today
          }
        }
      }.to change(Expense, :count).by(1)

      expect(response).to be_successful
      expect(response.media_type).to eq("text/vnd.turbo-stream.html")
      expect(response.body).to include('action="close_modal"')
      expect(response.body).to include('target="property_summary"')
      expect(response.body).to include('target="property_recent_activity"')
    end

    it "handles nested expense validation failure in dialog variant with turbo_stream" do
      expect {
        post property_expenses_url(property), params: {
          expense: {
            amount: "-50.0",
            expense_kind: "repairs",
            description: "Faucet",
            paid_on: Date.today
          }
        }, headers: { "Accept" => "text/vnd.turbo-stream.html" }
      }.not_to change(Expense, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.media_type).to eq("text/vnd.turbo-stream.html")
      expect(response.body).to include('action="update" target="modal-frame"')
      expect(response.body).to include('id="expense-amount-error"')
    end

    it "handles nested expense validation failure in standalone variant with text/html" do
      expect {
        post property_expenses_url(property, format: :html), params: {
          expense: {
            amount: "-50.0",
            expense_kind: "repairs",
            description: "Faucet",
            paid_on: Date.today
          }
        }
      }.not_to change(Expense, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.media_type).to eq("text/html")
      expect(response.body).to include('aria-describedby="expense-amount-error"')
      expect(response.body).to include('id="expense-amount-error"')
    end

    it "should not create expense with other user's property" do
      expect {
        post expenses_url, params: {
          expense: {
            amount: "100.00",
            expense_kind: "repairs",
            paid_on: Date.today,
            property_id: other_property.id
          }
        }
      }.not_to change(Expense, :count)

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "does not disclose foreign property rentable units on 422 create response (P1 isolation)" do
      foreign_unit = create(:rentable_unit, property: other_property, name: "Secret Penthouse 9999")
      expect {
        post expenses_url, params: {
          expense: {
            amount: "100.00",
            expense_kind: "repairs",
            paid_on: Date.today,
            property_id: other_property.id
          }
        }
      }.not_to change(Expense, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).not_to include("Secret Penthouse 9999")
      expect_unit_not_offered(foreign_unit)
    end

    it "preserves malformed and scientific-notation amount input on 422 create without raising ArgumentError" do
      post expenses_url, params: {
        expense: {
          property_id: property.id,
          expense_kind: "repairs",
          amount: "garbage",
          paid_on: Date.today
        }
      }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include('value="garbage"')
      expect(response.body).to include('id="expense-amount-error"')

      post expenses_url, params: {
        expense: {
          property_id: property.id,
          expense_kind: "repairs",
          amount: "1e3",
          paid_on: Date.today
        }
      }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include('value="1e3"')
      expect(response.body).not_to include('value="1000.00"')
    end

    it "rejects nested route with mismatched property_id" do
      post property_expenses_url(property), params: {
        expense: {
          amount: "100.00",
          expense_kind: "repairs",
          paid_on: Date.today,
          property_id: other_property.id
        }
      }
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "rejects rentable_unit from wrong property" do
      post expenses_url, params: {
        expense: {
          amount: "100.00",
          expense_kind: "repairs",
          paid_on: Date.today,
          property_id: property.id,
          rentable_unit_id: other_unit.id
        }
      }
      expect(response).to have_http_status(:unprocessable_content)
    end

    context "when the books are closed for the date paid" do
      let(:reason) { "Accounting period is closed through 2025-12-31. Reopen the period to post entries on or before that date." }
      let(:params) do
        { expense: { amount: "84.50", expense_kind: "utilities", paid_on: "2025-12-31", property_id: property.id, vendor_name: "City Water" } }
      end

      before { user.default_entity.update!(books_closed_through: Date.new(2025, 12, 31)) }

      def expect_reason_with_entries_kept
        expect(response).to have_http_status(:unprocessable_content)
        page = Nokogiri::HTML(response.body)
        expect(page.css("[role=alert] li").map(&:text)).to eq([ reason ])
        expect(page.at_css("#expense-date-error").text).to eq(reason)
        expect(page.at_css("#expense-amount")["value"]).to eq("84.50")
        expect(page.at_css("#expense-date")["value"]).to eq("2025-12-31")
        expect(page.at_css("#expense-vendor")["value"]).to eq("City Water")
        expect(page.at_css("#expense-kind option[selected]")["value"]).to eq("utilities")
      end

      it "records nothing and says why on the page, in the dialog, and in JSON" do
        expect {
          post expenses_url(format: :html), params: params
          expect_reason_with_entries_kept

          post property_expenses_url(property, format: :turbo_stream), params: params
          expect(response.media_type).to eq("text/vnd.turbo-stream.html")
          expect_reason_with_entries_kept

          post expenses_url, params: params, as: :json
          expect(response).to have_http_status(:unprocessable_content)
          expect(response.parsed_body).to eq("paid_on" => [ reason ])
        }.not_to change { [ Expense.count, JournalEntry.count ] }
      end
    end

    it "marks a payment account that isn't in the entity or is inactive" do
      foreign = create(:account, :operating_cash, entity: other_user.default_entity)
      inactive = create(:account, :operating_cash, entity: user.default_entity, active: false)

      {
        foreign => [ "Payment account was not found", "Payment account was not found" ],
        inactive => [ "Payment account must be active", "must be active" ]
      }.each do |account, (summary_message, field_message)|
        post expenses_url(format: :html), params: {
          expense: { amount: "100.00", expense_kind: "repairs", paid_on: Date.today, property_id: property.id, payment_account_id: account.id }
        }

        expect(response).to have_http_status(:unprocessable_content)
        page = Nokogiri::HTML(response.body)
        expect(page.css("[role=alert] li").map(&:text)).to eq([ summary_message ])
        expect(page.at_css("#expense-payment-account")["aria-invalid"]).to eq("true")
        expect(page.at_css("#expense-payment-account-error").text).to eq(field_message)
      end
    end

    it "marks the field that a service failure names" do
      allow(Expenses::CreateService).to receive(:call).and_return(
        ServiceResult.failure(error: "Paid date cannot be in future", code: :invalid_input, field: :paid_on)
      )
      post expenses_url(format: :html), params: {
        expense: { amount: "100.00", expense_kind: "repairs", paid_on: Date.today, property_id: property.id }
      }
      expect(response.body).to include('id="expense-date-error"')

      allow(Expenses::CreateService).to receive(:call).and_return(
        ServiceResult.failure(error: "Vendor name is invalid", code: :invalid_input, field: :vendor_name)
      )
      post expenses_url(format: :html), params: {
        expense: { amount: "100.00", expense_kind: "repairs", paid_on: Date.today, property_id: property.id }
      }
      expect(response.body).to include('id="expense-vendor-error"')

      allow(Expenses::CreateService).to receive(:call).and_return(
        ServiceResult.failure(error: "External reference is duplicate", code: :invalid_input, field: :external_reference)
      )
      post expenses_url(format: :html), params: {
        expense: { amount: "100.00", expense_kind: "repairs", paid_on: Date.today, property_id: property.id }
      }
      expect(response.body).to include('id="expense-ref-error"')

      allow(Expenses::CreateService).to receive(:call).and_return(
        ServiceResult.failure(error: "Generic ledger error", code: :invalid_input)
      )
      post expenses_url(format: :html), params: {
        expense: { amount: "100.00", expense_kind: "repairs", paid_on: Date.today, property_id: property.id }
      }
      expect(response).to have_http_status(:unprocessable_content)

      # JSON format
      post expenses_url, params: {
        expense: { amount: "100.00", expense_kind: "repairs", paid_on: Date.today, property_id: property.id }
      }, as: :json
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "creates expense and returns JSON" do
      post expenses_url, params: {
        expense: {
          amount: "100.00",
          expense_kind: "repairs",
          paid_on: Date.today,
          property_id: property.id
        }
      }, as: :json
      expect(response).to have_http_status(:created)
    end

    it "returns JSON errors on validation failure" do
      post expenses_url, params: {
        expense: {
          amount: "-50.0",
          expense_kind: "repairs",
          paid_on: Date.today,
          property_id: property.id
        }
      }, as: :json
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "redirects to nested property activity on non-turbo success" do
      post property_expenses_url(property), params: {
        expense: {
          amount: "100.00",
          expense_kind: "repairs",
          paid_on: Date.today
        }
      }
      expect(response).to redirect_to(property_activity_path(property))
    end
  end

  describe "GET /show" do
    it "renders a successful response" do
      get expense_url(expense)
      expect(response).to be_successful
    end
  end

  describe "GET /expenses/:id/correction" do
    it "renders the correction form for active expense" do
      get correction_expense_url(expense)
      expect(response).to be_successful
    end

    it "renders correction form and notice when expense has active reimbursement charges" do
      Charges::CreateReimbursementService.call(
        expense: expense,
        tenancy: tenancy,
        amount_cents: 5_000
      )

      get correction_expense_url(expense)
      expect(response).to be_successful
      expect(response.body).to include("will be restated to link to the replacement expense")
    end

    it "redirects if expense is voided" do
      Expenses::VoidService.call(expense: expense)

      get correction_expense_url(expense)
      expect(response).to redirect_to(expense_url(expense))
      expect(flash[:alert]).to include("already been corrected or voided")
    end
  end

  describe "POST /expenses/:id/correct" do
    it "says the books are closed when the new date falls in them" do
      user.default_entity.update!(books_closed_through: Date.new(2025, 12, 31))

      expect {
        post correct_expense_url(expense), params: { expense: { paid_on: "2025-12-31" } }
      }.not_to change { [ Expense.count, JournalEntry.count ] }

      expect(response).to have_http_status(:unprocessable_content)
      expect(Nokogiri::HTML(response.body).css("[role=alert] li").map(&:text)).to eq([
        "Accounting period is closed through 2025-12-31. Reopen the period to post entries on or before that date."
      ])
      expect(expense.reload).to be_active
    end

    it "corrects the expense, reversing original and creating replacement" do
      expect {
        post correct_expense_url(expense), params: {
          expense: {
            property_id: property.id,
            expense_kind: "utilities",
            amount: "150.00",
            paid_on: Date.today,
            vendor_name: "Power Co"
          }
        }
      }.to change(Expense, :count).by(1)
       .and change(JournalEntry, :count).by(2)

      replacement = Expense.last
      expect(response).to redirect_to(expense_url(replacement))
      expect(expense.reload).to be_voided
      expect(expense.superseded_by).to eq(replacement)
    end

    it "successfully corrects expense and restates active reimbursements" do
      reimb_res = Charges::CreateReimbursementService.call(
        expense: expense,
        tenancy: tenancy,
        amount_cents: 5_000
      )
      orig_charge = reimb_res.value!.data[:charge]

      post correct_expense_url(expense), params: {
        expense: {
          property_id: property.id,
          expense_kind: "utilities",
          amount: "150.00",
          paid_on: Date.today
        }
      }
      replacement = Expense.last
      expect(response).to redirect_to(expense_url(replacement))
      expect(orig_charge.reload).to be_superseded
      expect(orig_charge.superseded_by.source_expense_id).to eq(replacement.id)
    end

    it "rejects correction if expense is already voided" do
      Expenses::VoidService.call(expense: expense)

      post correct_expense_url(expense), params: {
        expense: {
          property_id: property.id,
          expense_kind: "utilities",
          amount: "150.00",
          paid_on: Date.today
        }
      }
      expect(response).to redirect_to(expense_url(expense))
      expect(flash[:alert]).to include("already been corrected or voided")
    end

    it "rejects correction if expense is already superseded" do
      Expenses::CorrectService.call(expense: expense, amount_cents: 15_000)

      post correct_expense_url(expense), params: {
        expense: {
          property_id: property.id,
          expense_kind: "utilities",
          amount: "200.00",
          paid_on: Date.today
        }
      }
      expect(response).to redirect_to(expense_url(expense))
      expect(flash[:alert]).to include("already been corrected or voided")
    end

    it "rejects correction with unit from wrong property" do
      post correct_expense_url(expense), params: {
        expense: {
          property_id: property.id,
          rentable_unit_id: other_unit.id,
          expense_kind: "utilities",
          amount: "150.00",
          paid_on: Date.today
        }
      }
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "rejects correction with property belonging to another user" do
      post correct_expense_url(expense), params: {
        expense: {
          property_id: other_property.id,
          expense_kind: "utilities",
          amount: "150.00",
          paid_on: Date.today
        }
      }
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "does not disclose foreign property rentable units on 422 correction response (P1 isolation)" do
      foreign_unit = create(:rentable_unit, property: other_property, name: "Secret Penthouse 9999")
      post correct_expense_url(expense), params: {
        expense: {
          property_id: other_property.id,
          expense_kind: "utilities",
          amount: "150.00",
          paid_on: Date.today
        }
      }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).not_to include("Secret Penthouse 9999")
      expect_unit_not_offered(foreign_unit)
    end

    it "preserves malformed and scientific-notation amount input on 422 correction without raising ArgumentError" do
      post correct_expense_url(expense), params: {
        expense: {
          property_id: property.id,
          expense_kind: "repairs",
          amount: "garbage",
          paid_on: Date.today
        }
      }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include('value="garbage"')
      expect(response.body).to include('id="expense-correct-amount-error"')

      post correct_expense_url(expense), params: {
        expense: {
          property_id: property.id,
          expense_kind: "repairs",
          amount: "1e3",
          paid_on: Date.today
        }
      }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include('value="1e3"')
      expect(response.body).not_to include('value="1000.00"')
    end

    it "rejects correction with blank required fields instead of silently using originals" do
      expect {
        post correct_expense_url(expense), params: {
          expense: {
            property_id: property.id,
            expense_kind: "",
            amount: "",
            paid_on: ""
          }
        }
      }.not_to change(Expense, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include('id="expense-correct-kind-error"')
      expect(response.body).to include('id="expense-correct-amount-error"')
      expect(response.body).to include('id="expense-correct-date-error"')
    end

    it "renders correction with unprocessable_content and ARIA attributes when service fails, preserving submitted input" do
      post correct_expense_url(expense), params: {
        expense: {
          property_id: property.id,
          expense_kind: "utilities",
          amount: "-100.00",
          paid_on: Date.today,
          vendor_name: "Custom Utility Co",
          external_reference: "REF-CORRECT-1",
          description: "Updated notes"
        }
      }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include('aria-describedby="expense-correct-amount-error"')
      expect(response.body).to include('id="expense-correct-amount-error"')
      expect(response.body).to include('value="Custom Utility Co"')
      expect(response.body).to include('value="REF-CORRECT-1"')
      expect(response.body).to include('Updated notes')
    end

    it "marks the correction field that a service failure names" do
      allow(Expenses::CorrectService).to receive(:call).and_return(
        ServiceResult.failure(error: "Category is required", code: :invalid_input, field: :expense_kind)
      )
      post correct_expense_url(expense), params: {
        expense: { property_id: property.id, expense_kind: "repairs", paid_on: Date.today, amount: "50.00" }
      }
      expect(response.body).to include('id="expense-correct-kind-error"')

      allow(Expenses::CorrectService).to receive(:call).and_return(
        ServiceResult.failure(error: "Paid date cannot be in future", code: :invalid_input, field: :paid_on)
      )
      post correct_expense_url(expense), params: {
        expense: { property_id: property.id, expense_kind: "repairs", paid_on: Date.today, amount: "50.00" }
      }
      expect(response.body).to include('id="expense-correct-date-error"')

      allow(Expenses::CorrectService).to receive(:call).and_return(
        ServiceResult.failure(error: "Vendor name is invalid", code: :invalid_input, field: :vendor_name)
      )
      post correct_expense_url(expense), params: {
        expense: { property_id: property.id, expense_kind: "repairs", paid_on: Date.today, amount: "50.00" }
      }
      expect(response.body).to include('id="expense-correct-vendor-error"')

      allow(Expenses::CorrectService).to receive(:call).and_return(
        ServiceResult.failure(error: "Reference is duplicate", code: :invalid_input, field: :external_reference)
      )
      post correct_expense_url(expense), params: {
        expense: { property_id: property.id, expense_kind: "repairs", paid_on: Date.today, amount: "50.00" }
      }
      expect(response.body).to include('id="expense-correct-ref-error"')

      allow(Expenses::CorrectService).to receive(:call).and_return(
        ServiceResult.failure(error: "Property is invalid", code: :invalid_input, field: :property_id)
      )
      post correct_expense_url(expense), params: {
        expense: { property_id: property.id, expense_kind: "repairs", paid_on: Date.today, amount: "50.00" }
      }
      expect(response.body).to include('id="expense-correct-property-error"')

      allow(Expenses::CorrectService).to receive(:call).and_return(
        ServiceResult.failure(error: "Unit is invalid", code: :invalid_input, field: :rentable_unit_id)
      )
      post correct_expense_url(expense), params: {
        expense: { property_id: property.id, expense_kind: "repairs", paid_on: Date.today, amount: "50.00" }
      }
      expect(response.body).to include('id="expense-correct-unit-error"')

      allow(Expenses::CorrectService).to receive(:call).and_return(
        ServiceResult.failure(error: "Generic unmapped error", code: :invalid_input)
      )
      post correct_expense_url(expense), params: {
        expense: { property_id: property.id, expense_kind: "repairs", paid_on: Date.today, amount: "50.00" }
      }
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "executes the complete Expense-correction workflow with active reimbursements without historical doubling" do
      # 1. Jan 1: Post expense $300
      post expenses_url, params: {
        expense: {
          property_id: property.id,
          rentable_unit_id: unit.id,
          expense_kind: "utilities",
          amount: "300.00",
          paid_on: "2026-01-01",
          description: "Water bill Jan"
        }
      }
      expect(response).to redirect_to(expense_path(Expense.last))
      original_expense = Expense.last

      # 2. Jan 1: Create reimbursement $150 via UI endpoint
      post expense_reimbursements_url(original_expense), params: {
        charge: {
          tenancy_id: tenancy.id,
          amount: "150.00",
          charge_date: "2026-01-01",
          due_on: "2026-01-01",
          description: "Water reimbursement"
        }
      }
      expect(response).to redirect_to(expense_path(original_expense))

      # Verify point-in-time tenancy balance before correction
      expect(Tenancies::BalanceQuery.call(tenancy: tenancy, as_of: Date.new(2026, 7, 1))).to eq(150.0)
      expect(Tenancies::BalanceQuery.call(tenancy: tenancy, as_of: Date.new(2026, 8, 16))).to eq(150.0)

      # 3. Aug 16: Correct source Expense through UI workflow to $350
      post correct_expense_url(original_expense), params: {
        expense: {
          property_id: property.id,
          rentable_unit_id: unit.id,
          expense_kind: "utilities",
          amount: "350.00",
          paid_on: "2026-01-01",
          description: "Water bill Jan (adjusted)"
        }
      }
      expect(response).to redirect_to(expense_path(Expense.last))
      replacement_expense = Expense.last
      expect(replacement_expense.id).not_to eq(original_expense.id)

      # 4. Verify historical and current tenancy balances remain exactly $150 (no doubling on Jul 1!)
      expect(Tenancies::BalanceQuery.call(tenancy: tenancy, as_of: Date.new(2026, 7, 1))).to eq(150.0)
      expect(Tenancies::BalanceQuery.call(tenancy: tenancy, as_of: Date.new(2026, 8, 16))).to eq(150.0)

      # 5. Add additional reimbursement on replacement expense for the extra $50
      post expense_reimbursements_url(replacement_expense), params: {
        charge: {
          tenancy_id: tenancy.id,
          amount: "50.00",
          charge_date: "2026-01-01",
          due_on: "2026-01-01",
          description: "Additional water share"
        }
      }
      expect(response).to redirect_to(expense_path(replacement_expense))

      # Tenancy balance is now $200
      expect(Tenancies::BalanceQuery.call(tenancy: tenancy, as_of: Date.new(2026, 7, 1))).to eq(200.0)
      expect(Tenancies::BalanceQuery.call(tenancy: tenancy, as_of: Date.new(2026, 8, 16))).to eq(200.0)
    end

    it "renders and preserves unit assignments when correcting a split expense" do
      unit_a = create(:rentable_unit, property: property, name: "Unit A")
      second_property = create(:property, entity: user.default_entity)
      split_exp = Expenses::CreateService.call(
        entity: user.default_entity,
        payment_account: user.default_entity.default_operating_account,
        paid_on: Date.new(2026, 4, 1),
        amount: "300.00",
        vendor_name: "Original Vendor",
        lines: [
          { property: property, rentable_unit: unit_a, line_kind: "repairs", amount: "100.00", memo: "Unit repair" },
          { property: second_property, line_kind: "repairs", amount: "200.00", memo: "Shared repair" }
        ]
      ).value!.data[:expense]

      get correction_expense_url(split_exp)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("expense[expense_lines_attributes][0][rentable_unit_id]")
      expect(response.body).to match(/<option selected="selected" value="#{unit_a.id}">/)

      post correct_expense_url(split_exp), params: {
        expense: {
          split_mode: "1",
          amount: "300.00",
          paid_on: "2026-04-01",
          vendor_name: "Updated Vendor",
          expense_lines_attributes: {
            "0" => { property_id: property.id, rentable_unit_id: unit_a.id, line_kind: "repairs", amount: "100.00", memo: "Unit repair" },
            "1" => { property_id: second_property.id, rentable_unit_id: "", line_kind: "repairs", amount: "200.00", memo: "Shared repair" }
          }
        }
      }
      replacement = Expense.last
      expect(response).to redirect_to(expense_url(replacement))
      expect(replacement.vendor_name).to eq("Updated Vendor")
      expect(replacement.expense_lines.map(&:rentable_unit_id)).to eq([ unit_a.id, nil ])
    end
  end

  describe "POST /expenses/:id/void" do
    it "voids the expense and reverses journal entry" do
      expect {
        post void_expense_url(expense)
      }.to change(JournalEntry, :count).by(1)

      expect(response).to redirect_to(expense_url(expense))
      expect(expense.reload).to be_voided
    end

    it "handles void failure from service" do
      allow(Expenses::VoidService).to receive(:call).and_return(
        ServiceResult.failure(error: "Void failed", code: :void_error)
      )
      post void_expense_url(expense)
      expect(response).to redirect_to(expense_url(expense))
      expect(flash[:alert]).to eq("Void failed")
    end

    it "rejects voiding if active reimbursements exist" do
      Charges::CreateReimbursementService.call(
        expense: expense,
        tenancy: tenancy,
        amount_cents: 5_000
      )

      post void_expense_url(expense)
      expect(response).to redirect_to(expense_url(expense))
      expect(flash[:alert]).to include("active reimbursement charges")
      expect(expense.reload).not_to be_voided
    end
  end
end
