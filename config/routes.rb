Rails.application.routes.draw do
  get "up" => "rails/health#show", as: :rails_health_check
  get "health" => "rails/health#show"

  # OAuth — fuera del namespace api/v1 porque OmniAuth maneja sus propias rutas
  get "/auth/google_oauth2/callback", to: "api/v1/oauth#google_callback"
  get "/auth/failure", to: "api/v1/oauth#failure"

  mount Rswag::Api::Engine => "/api-docs"
  mount Rswag::Ui::Engine => "/api-docs"

  namespace :api do
    namespace :v1 do
      get "auth/google", to: redirect("/auth/google_oauth2")
      post "auth/google/mobile", to: "oauth#google_mobile_callback"
      post "demo/session", to: "demo#create_session"   # ASC-4: "Ver demo" (pública, con rate limit)
      post "demo/switch", to: "demo#switch"     # ASC-4: interruptor "Modo demo" (solo superadmin)
      post "auth/tcw", to: "oauth#cyborg_way"   # TCW-1: Continuar con The Cyborg Way (OIDC + PKCE contra el cerebro)
      # TCW-8: el registro está cerrado; POST auth/register ya no existe (404).
      post "auth/login", to: "auth#login"
      post "auth/refresh", to: "auth#refresh"
      delete "auth/logout", to: "auth#logout"
      get "auth/me", to: "auth#me"
      get "forms/:slug", to: "forms#show"

      resources :form_schemas, controller: "forms", param: :slug, only: [ :index, :show, :create, :update, :destroy ]
      resources :roles, only: [ :index, :show, :create, :update, :destroy ] do
        member do
          post :assign_permission
          delete :revoke_permission
        end
      end
      resources :users, only: [ :index, :show, :update, :destroy ] do
        member do
          post :assign_role
          delete :revoke_role
        end
      end

      # Finanzas — Core
      resources :categories, only: [ :index, :create, :destroy ]
      resources :subcategories, only: [ :index, :create, :update, :destroy ]
      resources :transactions, only: [ :index, :show, :create, :update, :destroy ] do
        collection do
          get :pending
          get :needs_review
          get :balance
          get :classification_hints
          post :batch
        end
      end

      # Finanzas — Fase 2
      get   "financial_context", to: "financial_contexts#show"
      patch "financial_context", to: "financial_contexts#update"

      # Onboarding — parsing de gastos dictados (voz) / extractos (foto)
      post  "onboarding/parse_expenses", to: "onboarding#parse_expenses"

      resources :debts,                only: [ :index, :create, :update, :destroy ] do
        collection do
          post :apply_interest
        end
        member do
          post :payments
        end
      end
      resources :budgets,              only: [ :index, :create, :update ]
      resources :monthly_plans,        only: [ :index, :update, :destroy ] do
        collection do
          get :current
          get :propose
          get :wizard_data
          post :generate
        end
        member do
          post :confirm
          post :close
        end
      end
      resources :income_sources,       only: [ :index, :create, :update, :destroy ]
      # ASC-10: ingresos extraordinarios esperados
      resources :expected_incomes,     only: [ :index, :create, :destroy ] do
        post :reconcile, on: :collection
      end
      # ASC-6: cuentas en varias monedas
      resources :financial_accounts,   only: [ :index, :create, :update ] do
        member do
          post :initial_balance
        end
      end
      resources :account_transfers,    only: [ :index, :create ]
      # ASC-8: flujo de caja y reversos de compras con tarjeta
      get  "cash_flow",            to: "cash_flow#show"
      post "transaction_reversals", to: "transaction_reversals#create"
      get "exchange_rates", to: "exchange_rates#show"
      resources :recurring_obligations, only: [ :index, :create, :update, :destroy ]
      resources :planned_expenses,     only: [ :index, :create, :update, :destroy ]
      resources :savings_goals,        only: [ :index, :create, :update, :destroy ] do
        member do
          post :contributions
        end
      end
      resources :sinking_funds, only: [ :index, :create, :update, :destroy ] do
        collection do
          post :run_auto_debits
        end
        member do
          post :withdraw
        end
      end
      resources :milestones,           only: [ :index, :create ]

      resources :pending_actions, only: [ :create, :update ] do
        collection do
          get :active
        end
      end

      get "completeness", to: "completeness#show"
      post "agents/preflight", to: "agents#preflight"
      post "agents/chat",      to: "agents#chat"

      # Agent UI Events — canal agente → front-end
      get  "agent_events/pending", to: "agent_ui_events#pending"
      post "agent_events",         to: "agent_ui_events#create"
      patch "agent_events/:id/consume", to: "agent_ui_events#consume"

      # Análisis nocturno polimórfico
      post  "night_analyses",          to: "night_analyses#create"
      get   "night_analyses",          to: "night_analyses#index"
      get   "night_analyses/metrics",  to: "night_analyses#metrics"
      get   "night_analyses/:date",    to: "night_analyses#show",  constraints: { date: /\d{4}-\d{2}-\d{2}/ }

      # Agent Insights — capa de coaching ligada a un análisis
      get   "agent_insights/latest", to: "agent_insights#latest"
      patch "agent_insights/:id",    to: "agent_insights#update_status"

      resources :chat_messages, only: [ :index, :create ]

      get "summary",        to: "summary#show"
      get "budget_context", to: "budget_context#show"
      get "health_metrics", to: "health_metrics#show"

      # Gmail OAuth — Fase 0.6
      post   "auth/gmail",                         to: "gmail_oauth#start"
      get    "auth/gmail/callback",                to: "gmail_oauth#callback"
      get    "me/email_connection",                to: "gmail_oauth#status"
      delete "me/email_connection",                to: "gmail_oauth#disconnect"
      get    "me/email_connection/token",          to: "gmail_oauth#token"
      patch  "me/email_connection/senders",        to: "gmail_oauth#update_senders"

      # Gamificación — Track A
      get  "me/progress",                to: "progress#show"
      get  "me/features",                to: "progress#features"
      post "me/features/:key/unlock",    to: "progress#unlock"

      # Admin — solo super_admin
      get  "admin/accounts",     to: "admin#accounts"
      post "admin/impersonate",  to: "admin#impersonate"

      # ASC-7: herramientas del cromo (MCP). Solo service account; escrituras auditadas e idempotentes, sin borrados.
      scope "cromo", controller: "cromo", as: "cromo" do
        get  "transactions",                 action: :transactions
        get  "transactions/:id",             action: :show_transaction
        get  "period_summary",               action: :period_summary
        get  "budget",                       action: :budget
        post "transactions/:id/confirm",     action: :confirm_transaction
        post "transactions/:id/reclassify",  action: :reclassify_transaction
        post "expenses",                     action: :create_expense
        post "incomes",                      action: :create_income
        post "debts",                        action: :upsert_debt
        post "recurring_obligations",        action: :upsert_obligation
        post "budgets",                      action: :set_budget
        # ASC-14: pagos a obligaciones y deudas, obligaciones próximas y fuentes de ingreso
        get  "upcoming_obligations",         action: :upcoming_obligations
        post "obligation_payments",          action: :apply_obligation_payment
        post "obligation_payments/unapply",  action: :unapply_obligation_payment
        post "debt_payments",                action: :debt_payment
        post "income_sources",               action: :upsert_income_source
        # Sobre ASC-6 (cuentas y monedas)
        post "financial_accounts",                     action: :create_financial_account
        post "financial_accounts/:id/initial_balance", action: :initial_balance
        post "account_transfers",                      action: :create_transfer
        post "transactions/convert_to_transfer",       action: :convert_to_transfer
      end

      # Agent internals — solo service account, sin X-Account-Id
      get  "agent/accounts/active",     to: "agent#active_accounts"
      get  "agent/accounts/demo",       to: "agent#demo_account"   # ASC-4: cuenta demo para el cromo
      post "agent/demo/reset",          to: "agent#reset_demo"     # ASC-4: reset nocturno de la demo
      post "agent/gmail/renew_watches", to: "agent#renew_watches"

      # Telegram (sin autenticación JWT — Telegram llama directamente)
      post "telegram/webhook", to: "telegram#webhook"
      get  "telegram/updates", to: "telegram#updates"

      # Gmail Pub/Sub push (sin JWT — autenticado por token en query param)
      post "webhooks/gmail", to: "gmail_webhook#create"
    end
  end
end
