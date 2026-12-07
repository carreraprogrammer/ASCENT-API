require "rails_helper"

# ASC-7: los endpoints que usan las herramientas del cromo (MCP del agente).
# Lecturas con rango de fechas, filtros y paginación; escrituras auditadas (quién, cuándo, antes y después) e
# idempotentes (Idempotency-Key o idempotencia natural). Solo el service account del agente puede llamarlos.
RSpec.describe "Cromo (ASC-7)" do
  let(:user) { create(:user, :confirmed) }
  let(:account) { user.default_account }
  let(:service_token) { "test-service-token" }
  let!(:service_account) do
    ServiceAccount.create!(name: "Ascent agents", slug: "ascent-agents").tap { |sa| sa.store_raw_token!(service_token) }
  end
  let!(:agent_type) { AgentType.create!(name: "Finance Coach", slug: "finance_coach") }
  let(:scopes) do
    %w[transactions:read transactions:update transactions:create debts:read debts:update
       recurring_obligations:read recurring_obligations:update budgets:read budgets:create income_sources:read]
  end
  let!(:delegation) do
    Delegation.create!(user: user, account: account, service_account: service_account, agent_type: agent_type,
                       scopes: scopes, granted_at: Time.current)
  end

  let(:flexible) { create(:category, :discretionary, account_id: account.id) }
  let(:committed) { create(:category, :committed, account_id: account.id) }
  let(:food) { create(:subcategory, category: flexible, code: "comida", name: "Comida") }
  let(:transport) { create(:subcategory, category: flexible, code: "transporte", name: "Transporte") }
  let(:creditos) { create(:subcategory, category: committed, code: "creditos", name: "Créditos") }

  def headers(actor: "u_owner", client: "claude-chat", key: nil, account_id: account.id)
    h = { "Authorization" => "Bearer #{service_token}", "X-Account-Id" => account_id.to_s,
          "X-Agent-Type" => "finance_coach", "X-Cromo-Actor" => actor, "X-Cromo-Client" => client }
    h["Idempotency-Key"] = key if key
    h
  end

  def json = JSON.parse(response.body)

  def txn(**attrs)
    create(:transaction, { user: user, account: account, date: "2026-07-17", year: 2026, month: 7,
                           concept: "Movimiento", amount: 10_000 }.merge(attrs))
  end

  describe "who can call it" do
    it "refuses a person's JWT: the cromo endpoints are for the agent's service account only" do
      get "/api/v1/cromo/transactions", params: { cromo: { from: "2026-07-01", to: "2026-07-31" } },
                                        headers: auth_headers_for(user)
      expect(response).to have_http_status(:forbidden)
    end

    it "refuses a delegation without the scope" do
      delegation.update!(scopes: %w[transactions:read])
      post "/api/v1/cromo/transactions/#{txn(status: 'pending').id}/confirm", headers: headers(key: "k1")
      expect(response).to have_http_status(:forbidden)
      expect(AuditEvent.count).to eq(0)
    end

    it "refuses a write without an actor" do
      post "/api/v1/cromo/transactions/#{txn(status: 'pending').id}/confirm", headers: headers(actor: "")
      expect(response).to have_http_status(:unprocessable_entity)
      expect(AuditEvent.count).to eq(0)
    end
  end

  describe "GET /api/v1/cromo/transactions" do
    let!(:transfer) do
      txn(concept: "Transferencia a Nu", amount: 1_100_000, category: flexible, subcategory: transport,
          payment_source: "debit", metadata: { "time" => "08:15" })
    end
    let!(:lunch) { txn(concept: "Almuerzo", date: "2026-07-03", category: flexible, subcategory: food, status: "pending") }
    let!(:salary) { txn(concept: "Nómina", date: "2026-07-30", transaction_type: "income", amount: 5_000_000) }
    let!(:june) { txn(concept: "Junio", date: "2026-06-30", year: 2026, month: 6) }
    let!(:legacy) { txn(concept: "Fecha corta", date: "20/07", year: 2026, month: 7) }

    it "lists a date range across months with the classification and links, in COP" do
      get "/api/v1/cromo/transactions", params: { cromo: { from: "2026-06-15", to: "2026-07-31" } }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(json["meta"]).to include("total" => 5, "currency" => "COP", "page" => 1)
      row = json["data"].find { |r| r["id"] == transfer.id.to_s }
      expect(row).to include("date" => "2026-07-17", "time" => "08:15", "amount" => 1_100_000,
                             "concept" => "Transferencia a Nu", "transaction_type" => "expense",
                             "status" => "confirmed", "payment_source" => "debit")
      expect(row["category"]).to include("id" => flexible.id, "name" => "Flexible", "category_type" => "discretionary")
      expect(row["subcategory"]).to include("id" => transport.id, "code" => "transporte")
      expect(row).to include("debt" => nil, "recurring_obligation" => nil)
      expect(json["data"].map { |r| r["date"] }).to eq(json["data"].map { |r| r["date"] }.sort.reverse)
      expect(json["data"].find { |r| r["id"] == legacy.id.to_s }["date"]).to eq("2026-07-20")
    end

    it "filters by day inside a month, type, status, category, subcategory, payment source and text" do
      get "/api/v1/cromo/transactions", params: { cromo: { from: "2026-07-10", to: "2026-07-25" } }, headers: headers
      expect(json["data"].map { |r| r["id"] }).to contain_exactly(transfer.id.to_s, legacy.id.to_s)

      {
        { transaction_type: "income" } => [ salary ],
        { status: "pending" } => [ lunch ],
        { category_id: flexible.id } => [ transfer, lunch ],
        { subcategory_code: "comida" } => [ lunch ],
        { payment_source: "debit" } => [ transfer ],
        { q: "nu" } => [ transfer ]
      }.each do |filter, expected|
        get "/api/v1/cromo/transactions", params: { cromo: { from: "2026-07-01", to: "2026-07-31" }.merge(filter) },
                                          headers: headers
        expect(json["data"].map { |r| r["id"] }).to match_array(expected.map { |t| t.id.to_s }), filter.inspect
      end
    end

    it "paginates" do
      get "/api/v1/cromo/transactions", params: { cromo: { from: "2026-06-01", to: "2026-07-31", per_page: 2, page: 2 } },
                                        headers: headers
      expect(json["data"].size).to eq(2)
      expect(json["meta"]).to include("total" => 5, "page" => 2, "per_page" => 2, "total_pages" => 3, "has_next_page" => true)
    end

    it "shows the linked debt and obligation" do
      debt = create(:debt, user: user, account: account, name: "iPhone")
      obligation = create(:recurring_obligation, user: user, account: account, category: committed, subcategory: creditos,
                                                 name: "Cuota iPhone", source_type: "Debt", source_id: debt.id)
      linked = txn(concept: "Cuota", debt_id: debt.id, recurring_obligation_id: obligation.id)

      get "/api/v1/cromo/transactions", params: { cromo: { from: "2026-07-01", to: "2026-07-31" } }, headers: headers
      row = json["data"].find { |r| r["id"] == linked.id.to_s }
      expect(row["debt"]).to eq("id" => debt.id, "name" => "iPhone")
      expect(row["recurring_obligation"]).to eq("id" => obligation.id, "name" => "Cuota iPhone")
    end

    it "never reads another account" do
      other = create(:user, :confirmed)
      create(:transaction, user: other, account: other.default_account, date: "2026-07-05", year: 2026, month: 7,
                           concept: "Ajeno")
      get "/api/v1/cromo/transactions", params: { cromo: { from: "2026-07-01", to: "2026-07-31" } }, headers: headers
      expect(response.body).not_to include("Ajeno")
    end

    it "rejects a bad range" do
      get "/api/v1/cromo/transactions", params: { cromo: { from: "2026-08-01", to: "2026-07-01" } }, headers: headers
      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  describe "GET /api/v1/cromo/period_summary" do
    before do
      txn(concept: "a", amount: 100_000, category: flexible, subcategory: food, date: "2026-05-10", year: 2026, month: 5)
      txn(concept: "b", amount: 50_000, category: flexible, subcategory: food, status: "pending")
      txn(concept: "c", amount: 30_000, category: flexible, subcategory: transport)
      txn(concept: "d", amount: 2_000_000, transaction_type: "income")
      txn(concept: "fuera", amount: 999_000, category: flexible, subcategory: food, date: "2026-09-01", year: 2026, month: 9)
    end

    it "totals by gaveta and subcategory for any range" do
      get "/api/v1/cromo/period_summary", params: { cromo: { from: "2026-05-01", to: "2026-08-31" } }, headers: headers

      expect(response).to have_http_status(:ok)
      data = json["data"]
      expect(data).to include("from" => "2026-05-01", "to" => "2026-08-31", "currency" => "COP")
      expect(data["income"]).to include("confirmed" => 2_000_000, "pending" => 0)
      expect(data["expense"]).to include("confirmed" => 130_000, "pending" => 50_000)
      gaveta = data["by_category"].find { |c| c["id"] == flexible.id }
      expect(gaveta).to include("name" => "Flexible", "total" => 180_000, "confirmed" => 130_000, "pending" => 50_000)
      comida = gaveta["subcategories"].find { |s| s["code"] == "comida" }
      expect(comida).to include("total" => 150_000, "count" => 2)
    end
  end

  describe "GET /api/v1/cromo/budget" do
    it "compares the month's budget per category with what was spent" do
      Budget.create!(user: user, account_id: account.id, category: flexible, month: 7, year: 2026, amount_limit: 500_000)
      txn(amount: 120_000, category: flexible, subcategory: food)
      txn(amount: 80_000, category: flexible, subcategory: food, status: "pending")
      txn(amount: 40_000, category: committed)

      get "/api/v1/cromo/budget", params: { cromo: { month: 7, year: 2026 } }, headers: headers

      rows = json["data"]["categories"]
      expect(rows.find { |r| r["category_id"] == flexible.id }).to include("limit" => 500_000, "spent" => 200_000,
                                                                          "remaining" => 300_000)
      expect(rows.find { |r| r["category_id"] == committed.id }).to include("limit" => nil, "spent" => 40_000)
    end
  end

  describe "POST /api/v1/cromo/transactions/:id/confirm" do
    let(:pending) { txn(status: "pending", category: flexible, subcategory: food) }

    it "confirms and audits who, when, before and after" do
      post "/api/v1/cromo/transactions/#{pending.id}/confirm", headers: headers(key: "c-1")

      expect(response).to have_http_status(:ok)
      expect(json["data"]).to include("changed" => true, "replayed" => false)
      expect(pending.reload.status).to eq("confirmed")
      event = AuditEvent.last
      expect(event).to have_attributes(account_id: account.id, actor: "u_owner", client_id: "claude-chat",
                                       tool: "confirmar_transaccion", record_type: "Transaction",
                                       record_id: pending.id.to_s, idempotency_key: "c-1",
                                       service_account_id: service_account.id)
      expect(event.before["status"]).to eq("pending")
      expect(event.after["status"]).to eq("confirmed")
      expect(json["data"]["audit_event_id"]).to eq(event.id)
    end

    it "is idempotent: the same key replays without a second change or audit" do
      2.times { post "/api/v1/cromo/transactions/#{pending.id}/confirm", headers: headers(key: "c-1") }
      expect(json["data"]).to include("replayed" => true)
      expect(AuditEvent.count).to eq(1)
    end

    it "is naturally idempotent without a key: confirming twice changes once" do
      post "/api/v1/cromo/transactions/#{pending.id}/confirm", headers: headers
      post "/api/v1/cromo/transactions/#{pending.id}/confirm", headers: headers
      expect(json["data"]).to include("changed" => false)
      expect(AuditEvent.count).to eq(1)
    end

    it "refuses to reuse a key for a different request" do
      other = txn(status: "pending")
      post "/api/v1/cromo/transactions/#{pending.id}/confirm", headers: headers(key: "c-1")
      post "/api/v1/cromo/transactions/#{other.id}/confirm", headers: headers(key: "c-1")
      expect(response).to have_http_status(:conflict)
      expect(other.reload.status).to eq("pending")
    end

    it "answers 404 for another account's transaction" do
      other = create(:user, :confirmed)
      foreign = create(:transaction, user: other, account: other.default_account, status: "pending")
      post "/api/v1/cromo/transactions/#{foreign.id}/confirm", headers: headers(key: "c-9")
      expect(response).to have_http_status(:not_found)
      expect(foreign.reload.status).to eq("pending")
    end
  end

  describe "POST /api/v1/cromo/transactions/:id/reclassify" do
    let(:moved) { txn(concept: "Traslado a Nu", category: flexible, subcategory: food) }

    it "changes type, category and subcategory, with an audit" do
      transport
      post "/api/v1/cromo/transactions/#{moved.id}/reclassify",
           params: { cromo: { transaction_type: "expense", category_id: flexible.id, subcategory_code: "transporte" } },
           headers: headers(key: "r-1"), as: :json

      expect(response).to have_http_status(:ok)
      expect(moved.reload.subcategory_id).to eq(transport.id)
      event = AuditEvent.last
      expect(event.before["subcategory_id"]).to eq(food.id)
      expect(event.after["subcategory_id"]).to eq(transport.id)
    end

    it "links and unlinks a debt and an obligation" do
      debt = create(:debt, user: user, account: account, name: "iPhone")
      post "/api/v1/cromo/transactions/#{moved.id}/reclassify", params: { cromo: { debt_id: debt.id } },
                                                                 headers: headers(key: "r-2"), as: :json
      expect(moved.reload.debt_id).to eq(debt.id)

      post "/api/v1/cromo/transactions/#{moved.id}/reclassify", params: { cromo: { debt_id: nil } },
                                                                 headers: headers(key: "r-3"), as: :json
      expect(moved.reload.debt_id).to be_nil
    end

    it "changes the type from income to expense" do
      wrong = txn(concept: "Traslado desde Nu", transaction_type: "income")
      post "/api/v1/cromo/transactions/#{wrong.id}/reclassify", params: { cromo: { transaction_type: "expense" } },
                                                                 headers: headers(key: "r-4"), as: :json
      expect(wrong.reload.transaction_type).to eq("expense")
    end

    it "rejects a debt from another account" do
      other = create(:user, :confirmed)
      foreign_debt = create(:debt, user: other, account: other.default_account)
      post "/api/v1/cromo/transactions/#{moved.id}/reclassify", params: { cromo: { debt_id: foreign_debt.id } },
                                                                 headers: headers(key: "r-5"), as: :json
      expect(response).to have_http_status(:unprocessable_entity)
      expect(moved.reload.debt_id).to be_nil
      expect(AuditEvent.count).to eq(0)
    end
  end

  describe "POST /api/v1/cromo/expenses and /incomes" do
    it "registers an income once per idempotency key" do
      params = { cromo: { date: "2026-07-30", amount: 5_000_000, concept: "Nómina" } }
      2.times { post "/api/v1/cromo/incomes", params: params, headers: headers(key: "i-1"), as: :json }

      expect(Transaction.where(account_id: account.id, transaction_type: "income").count).to eq(1)
      expect(json["data"]).to include("replayed" => true)
      income = Transaction.last
      expect(income).to have_attributes(amount: 5_000_000, status: "confirmed", date: "2026-07-30")
      expect(AuditEvent.last).to have_attributes(tool: "registrar_ingreso", record_id: income.id.to_s)
      expect(AuditEvent.last.before).to be_nil
    end

    it "registers an expense with an audit" do
      food
      post "/api/v1/cromo/expenses", params: { cromo: { date: "2026-07-03", amount: 12_000, concept: "Café",
                                                         subcategory_code: "comida" } },
                                     headers: headers(key: "g-1"), as: :json
      expect(response).to have_http_status(:created)
      expect(Transaction.last).to have_attributes(transaction_type: "expense", amount: 12_000)
      expect(AuditEvent.last.tool).to eq("registrar_gasto")
    end
  end

  describe "POST /api/v1/cromo/debts" do
    it "creates, then edits by id, auditing both" do
      post "/api/v1/cromo/debts", params: { cromo: { name: "Moto", debt_type: "personal_loan", current_balance: 3_000_000,
                                                      original_amount: 4_000_000, monthly_payment: 300_000,
                                                      interest_rate: 1.8 } },
                                  headers: headers(key: "d-1"), as: :json
      expect(response).to have_http_status(:created)
      id = json["data"]["record"]["id"]

      post "/api/v1/cromo/debts", params: { cromo: { id: id, monthly_payment: 350_000 } }, headers: headers(key: "d-2"),
                                  as: :json
      expect(response).to have_http_status(:ok)
      expect(Debt.find(id).monthly_payment).to eq(350_000)
      expect(AuditEvent.where(tool: "crear_o_editar_deuda").pluck(:record_id)).to eq([ id.to_s, id.to_s ])
      expect(AuditEvent.last.before["monthly_payment"]).to eq(300_000)
    end

    it "without an id edits the debt with the same name instead of duplicating it" do
      create(:debt, user: user, account: account, name: "Moto", monthly_payment: 300_000)
      post "/api/v1/cromo/debts", params: { cromo: { name: "moto", monthly_payment: 320_000 } }, headers: headers, as: :json
      expect(Debt.where(account_id: account.id).count).to eq(1)
      expect(Debt.last.monthly_payment).to eq(320_000)
    end
  end

  describe "POST /api/v1/cromo/recurring_obligations" do
    it "creates and edits an obligation" do
      post "/api/v1/cromo/recurring_obligations",
           params: { cromo: { name: "Internet", amount: 90_000, due_day: 12, category_id: committed.id } },
           headers: headers(key: "o-1"), as: :json
      expect(response).to have_http_status(:created)
      id = json["data"]["record"]["id"]

      post "/api/v1/cromo/recurring_obligations", params: { cromo: { id: id, amount: 95_000 } },
                                                  headers: headers(key: "o-2"), as: :json
      expect(RecurringObligation.find(id).amount).to eq(95_000)
      expect(AuditEvent.where(tool: "crear_o_editar_obligacion").count).to eq(2)
    end
  end

  describe "POST /api/v1/cromo/budgets" do
    it "sets a month's budget for a category, naturally idempotent" do
      2.times do
        post "/api/v1/cromo/budgets", params: { cromo: { month: 8, year: 2026, category_id: flexible.id,
                                                          amount_limit: 700_000 } },
                                      headers: headers, as: :json
      end
      expect(Budget.where(account_id: account.id, month: 8, year: 2026).pluck(:amount_limit)).to eq([ 700_000 ])
      expect(AuditEvent.where(tool: "fijar_presupuesto").count).to eq(1)
      expect(json["data"]).to include("changed" => false)
    end
  end

  describe "demo" do
    it "refuses writes on the demo account even through the cromo endpoints" do
      demo = Demo::Interactors::ResetDemoAccount.new.call
      Delegation.create!(user_id: Account.find(demo[:account_id]).owner_user_id, account_id: demo[:account_id],
                         service_account: service_account, agent_type: agent_type, scopes: scopes,
                         granted_at: Time.current) unless Delegation.exists?(account_id: demo[:account_id],
                                                                              service_account: service_account)
      before = Transaction.where(account_id: demo[:account_id]).count
      post "/api/v1/cromo/incomes", params: { cromo: { date: "2026-07-30", amount: 1, concept: "x" } },
                                    headers: headers(key: "demo-1", account_id: demo[:account_id]), as: :json
      expect(response).to have_http_status(:forbidden)
      expect(Transaction.where(account_id: demo[:account_id]).count).to eq(before)
      expect(AuditEvent.count).to eq(0)
    end
  end

  describe "logs" do
    it "never writes amounts or concepts of a cromo request to the log" do
      io = StringIO.new
      logger = ActiveSupport::Logger.new(io)
      allow(Rails).to receive(:logger).and_return(logger)
      ActionController::Base.logger = logger
      ActionController::API.logger = logger
      post "/api/v1/cromo/incomes", params: { cromo: { date: "2026-07-30", amount: 7_654_321, concept: "SECRETO-NOMINA" } },
                                    headers: headers(key: "log-1"), as: :json
      get "/api/v1/cromo/transactions", params: { cromo: { from: "2026-07-01", to: "2026-07-31", q: "SECRETO-NOMINA" } },
                                        headers: headers
      expect(io.string).not_to include("7654321")
      expect(io.string).not_to include("SECRETO-NOMINA")
    ensure
      ActionController::Base.logger = Rails.application.config.logger || ActiveSupport::Logger.new(nil)
      ActionController::API.logger = ActionController::Base.logger
    end
  end
end
