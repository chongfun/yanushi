Rails.application.routes.draw do
  scope defaults: { entity_id: nil } do
    root "entities#home"
    get "dashboards/index", to: redirect("/", status: 301)
  end

  scope "/e/:entity_id", constraints: { entity_id: /\d+/ } do
    get "/", to: "dashboards#index", as: :dashboard

    get "portfolio", to: "portfolio#show", as: :portfolio
    get "money", to: "money#show", as: :money
    get "inbox", to: "imported_transactions#index", as: :inbox
    get "inbox/revision", to: "inbox_revisions#show", as: :inbox_revision
    get "reports", to: "reports#show", as: :reports
    get "reports/schedule_e_pdf", to: "reports#schedule_e_pdf", as: :reports_schedule_e_pdf
    get "search", to: "search#show", as: :search

    resources :properties do
      scope module: :properties do
        resources :tenancies, only: :index
        resource :activity, only: :show
        resource :tax, only: :show
      end
      resources :rentable_units, only: %i[new create edit update destroy]
      resources :expenses, only: %i[new create]
      resources :document_attachments, only: :create
      resources :tax_profiles, controller: "property_tax_profiles", only: %i[new create edit update]
      resources :tax_review_resolutions, controller: "property_tax_review_resolutions", only: %i[create destroy]
      resources :capital_assets, only: %i[new create show] do
        member do
          post :void
          get :correction
          post :correct
        end
        resources :depreciation_entries, only: %i[create]
      end

      member do
        get :schedule_e
        get :schedule_e_pdf
      end
    end

    resources :parties do
      resource :portal_access, only: %i[create destroy], controller: "party_portal_accesses"
    end

    resources :tenancies do
      scope module: :tenancies do
        resource :agreement, only: :show
      end
      resources :receipts, only: %i[new create]
      resources :charges, only: %i[new create]
      resources :document_attachments, only: :create
      resources :tenancy_parties, only: %i[new create edit update destroy]
      resources :rent_terms, only: %i[new create]
      resource :security_deposit, only: %i[new create show edit update] do
        post :receive
        post :refund
        post :apply
      end
      member do
        get :statement
      end
    end

    resources :accounts, only: %i[index show new create edit update]
    resources :opening_balances, only: %i[index new create] do
      member do
        post :void
      end
    end
    resources :depreciation_entries, only: [] do
      member do
        post :void
      end
    end
    resources :transfers, only: %i[index show new create] do
      member do
        get :correction
        post :correct
        post :void
      end
    end
    resources :journal_entries, only: %i[show]

    resources :security_deposit_transactions, only: %i[show] do
      member do
        get :correction
        post :correct
        post :void
      end
    end

    resources :expenses, only: %i[index show new create] do
      resources :reimbursements, only: %i[new create], controller: "expense_reimbursements"
      resources :document_attachments, only: :create
      member do
        get :correction
        post :correct
        post :void
      end
    end
    resources :receipts, only: %i[index show new create] do
      member do
        get :correction
        post :correct
        post :void
      end
    end
    resources :charges, only: %i[show] do
      member do
        post :void
      end
      resources :waivers, only: %i[create], controller: "charge_waivers" do
        member do
          post :void
        end
      end
    end
    resources :source_documents, only: %i[new create destroy] do
      member do
        get :download
        post :retry
      end
    end
    resources :document_attachments, only: :destroy do
      member do
        get :download
      end
    end
    resources :imported_transactions, only: %i[index show update destroy] do
      member do
        post :confirm
      end
    end

    resource :settings, only: %i[show update]
    resource :accounting_period, only: [] do
      post :close
      post :reopen
    end
  end

  scope defaults: { entity_id: nil } do
    resource :session, only: %i[new create destroy]
    resources :entities, only: %i[index new create edit update]
    resources :passwords, only: %i[new create]
    # The reset token travels in the query string on GET (where the log filter
    # covers it) and in the request body on PUT/PATCH, never in a path segment.
    resource :password, only: %i[edit update], controller: "passwords"

    namespace :tenant, module: :tenant_portal do
      root to: "tenancies#index"
      resources :tenancies, only: %i[index show] do
        member do
          get :statement
        end
        resources :receipts, only: %i[show]
      end
      # The token travels in the query string, where the log filter covers it.
      # A path segment would be logged as is.
      resource :invitation, only: %i[show update]
    end

    get "up" => "rails/health#show", as: :rails_health_check
  end
end
