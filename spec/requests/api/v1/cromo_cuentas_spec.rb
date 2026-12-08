require "rails_helper"

# ASC-7 sobre ASC-6: las herramientas de cuentas del cromo (crear_cuenta, registrar_saldo_inicial,
# convertir_en_traslado), auditadas e idempotentes como las demás escrituras del cromo, y la moneda y la cuenta de
# cada movimiento en listar_transacciones.
RSpec.describe "Cromo: cuentas (ASC-7 + ASC-6)" do
  let(:user) { create(:user, :confirmed) }
  let(:account) { user.default_account }
  let(:service_token) { "test-service-token" }
  let!(:service_account) do
    ServiceAccount.create!(name: "Ascent agents", slug: "ascent-agents").tap { |sa| sa.store_raw_token!(service_token) }
  end
  let!(:agent_type) { AgentType.create!(name: "Finance Coach", slug: "finance_coach") }
  let!(:delegation) do
    Delegation.create!(user: user, account: account, service_account: service_account, agent_type: agent_type,
                       scopes: %w[transactions:read transactions:create transactions:update summary:read],
                       granted_at: Time.current)
  end

  def headers(key: nil)
    h = { "Authorization" => "Bearer #{service_token}", "X-Account-Id" => account.id.to_s,
          "X-Agent-Type" => "finance_coach", "X-Cromo-Actor" => "u_owner", "X-Cromo-Client" => "claude-chat" }
    h["Idempotency-Key"] = key if key
    h
  end

  def json = JSON.parse(response.body)

  before { stub_trm(rate: 3476, valid_from: Date.new(2026, 12, 10), valid_to: Date.new(2026, 12, 10)) }

  describe "POST /api/v1/cromo/financial_accounts (crear_cuenta)" do
    it "creates an account with an audit, and the same name again changes nothing" do
      post "/api/v1/cromo/financial_accounts", params: { cromo: { name: "Nu", currency: "COP", kind: "asset" } },
                                               headers: headers, as: :json
      expect(response).to have_http_status(:created)
      id = json["data"]["record_id"]
      expect(FinancialAccount.find(id)).to have_attributes(name: "Nu", currency: "COP")
      expect(AuditEvent.last).to have_attributes(tool: "crear_cuenta", record_type: "FinancialAccount", record_id: id)

      post "/api/v1/cromo/financial_accounts", params: { cromo: { name: "nu", currency: "COP" } }, headers: headers, as: :json
      expect(response).to have_http_status(:ok)
      expect(json["data"]).to include("changed" => false, "record_id" => id)
      expect(AuditEvent.where(tool: "crear_cuenta").count).to eq(1)
    end

    it "rejects an unsupported currency" do
      post "/api/v1/cromo/financial_accounts", params: { cromo: { name: "Euros", currency: "EUR" } }, headers: headers,
                                               as: :json
      expect(response).to have_http_status(:unprocessable_entity)
      expect(AuditEvent.count).to eq(0)
    end
  end

  describe "POST /api/v1/cromo/financial_accounts/:id/initial_balance (registrar_saldo_inicial)" do
    let!(:usd) { FinancialAccount.create!(account: account, name: "ARQ", currency: "USD", kind: "asset") }

    it "records a balance adjustment (never a transaction), once per key" do
      2.times do
        post "/api/v1/cromo/financial_accounts/#{usd.id}/initial_balance",
             params: { cromo: { amount: 850, date: "2026-12-10" } }, headers: headers(key: "s-1"), as: :json
      end
      expect(BalanceAdjustment.where(financial_account_id: usd.id).count).to eq(1)
      expect(Transaction.where(account_id: account.id).count).to eq(0)
      expect(json["data"]).to include("replayed" => true)
      expect(AuditEvent.last).to have_attributes(tool: "registrar_saldo_inicial", record_type: "BalanceAdjustment")
    end

    it "answers 404 for an account of another tenant" do
      other = create(:user, :confirmed)
      foreign = FinancialAccount.create!(account: other.default_account, name: "Ajena", currency: "COP", kind: "asset")
      post "/api/v1/cromo/financial_accounts/#{foreign.id}/initial_balance",
           params: { cromo: { amount: 1 } }, headers: headers(key: "s-2"), as: :json
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "POST /api/v1/cromo/account_transfers (convertir_en_traslado, traslado nuevo)" do
    let!(:usd) { FinancialAccount.create!(account: account, name: "ARQ", currency: "USD", kind: "asset") }

    it "creates a transfer with both real amounts, once per key" do
      2.times do
        post "/api/v1/cromo/account_transfers",
             params: { cromo: { from_currency: "USD", to_currency: "COP", from_amount: 1000, to_amount: 3_476_000,
                                date: "2026-12-10" } },
             headers: headers(key: "t-1"), as: :json
      end
      expect(AccountTransfer.where(account_id: account.id).count).to eq(1)
      expect(AccountTransfer.last.client_key).to eq("cromo:t-1")
      expect(AuditEvent.where(tool: "convertir_en_traslado").count).to eq(1)
    end
  end

  describe "POST /api/v1/cromo/transactions/convert_to_transfer (convertir_en_traslado de movimientos)" do
    let!(:nu) { FinancialAccount.create!(account: account, name: "Nu", currency: "COP", kind: "asset") }
    let(:principal) { FinancialAccount.find_by(account_id: account.id, is_default: true) }
    let!(:out) do
      create(:transaction, user: user, account: account, date: "2026-07-17", year: 2026, month: 7,
                           concept: "Transferencia a Nu", amount: 1_100_000, transaction_type: "expense")
    end
    let!(:back) do
      create(:transaction, user: user, account: account, date: "2026-07-17", year: 2026, month: 7,
                           concept: "Recibido de Davivienda", amount: 1_100_000, transaction_type: "income")
    end

    def convert(ids = [ out.id, back.id ], key: nil)
      post "/api/v1/cromo/transactions/convert_to_transfer",
           params: { cromo: { transaction_ids: ids, to_account_id: nu.id } }, headers: headers(key: key), as: :json
    end

    it "turns the expense and income into one transfer without deleting any row, audited" do
      convert
      expect(response).to have_http_status(:created)
      transfer = AccountTransfer.last
      expect(transfer).to have_attributes(from_financial_account_id: principal.id, to_financial_account_id: nu.id,
                                          date: Date.new(2026, 7, 17))
      expect(transfer.from_amount.to_i).to eq(1_100_000)

      expect(Transaction.where(id: [ out.id, back.id ]).count).to eq(2)          # nada se borra
      [ out, back ].each do |t|
        t.reload
        expect(t.status).to eq("transfer")
        expect(t.metadata).to include("converted_to_transfer_id" => transfer.id, "status_before_transfer" => "confirmed")
        expect(t).to have_attributes(amount: 1_100_000, concept: be_present)
      end
      event = AuditEvent.last
      expect(event).to have_attributes(tool: "convertir_en_traslado", record_type: "AccountTransfer",
                                       record_id: transfer.id.to_s)
      expect(event.before["transactions"].map { |t| t["status"] }).to eq(%w[confirmed confirmed])
      expect(event.after["transactions"].map { |t| t["status"] }).to eq(%w[transfer transfer])
      expect(event.after["transfer"]["id"]).to eq(transfer.id)
    end

    it "takes the converted amounts out of the month's income and expense, and balances stay right" do
      create(:transaction, user: user, account: account, date: "2026-07-05", year: 2026, month: 7, concept: "Mercado",
                           amount: 200_000, transaction_type: "expense")
      create(:transaction, user: user, account: account, date: "2026-07-01", year: 2026, month: 7, concept: "Nómina",
                           amount: 5_000_000, transaction_type: "income")
      balance = lambda do
        get "/api/v1/transactions/balance", params: { month: 7, year: 2026 }, headers: auth_headers_for(user)
        json["data"]
      end
      accounts = lambda do
        get "/api/v1/financial_accounts", headers: auth_headers_for(user)
        json["data"].to_h { |r| [ r["attributes"]["name"], r["attributes"]["balance"].to_d ] }
      end
      before_balance = balance.call
      expect(before_balance).to include("income_confirmed" => 6_100_000, "expense_confirmed" => 1_300_000)
      principal_before = accounts.call["Principal"]

      convert

      after_balance = balance.call
      expect(after_balance).to include("income_confirmed" => 5_000_000, "expense_confirmed" => 200_000)
      expect(after_balance["account_confirmed_balance"]).to eq(before_balance["account_confirmed_balance"])
      after_accounts = accounts.call
      expect(after_accounts["Nu"]).to eq(1_100_000)                              # el traslado, una sola vez
      expect(after_accounts["Principal"]).to eq(principal_before - 1_100_000)

      get "/api/v1/cromo/period_summary", params: { cromo: { from: "2026-07-01", to: "2026-07-31" } }, headers: headers
      expect(json["data"]["expense"]).to include("total" => 200_000, "count" => 1)
      expect(json["data"]["income"]).to include("total" => 5_000_000, "count" => 1)
    end

    it "keeps the month's plan view working with converted movements" do
      category = create(:category, :discretionary, account_id: account.id)
      out.update!(category: category)
      Budget.create!(user: user, account_id: account.id, category: category, month: 7, year: 2026, amount_limit: 500_000)
      create(:monthly_financial_plan, user: user, month: 7, year: 2026)
      convert
      get "/api/v1/monthly_plans/current", params: { month: 7, year: 2026 }, headers: auth_headers_for(user)
      expect(response).to have_http_status(:ok)
    end

    it "does not let confirmar_transaccion bring a converted movement back into the totals" do
      convert
      post "/api/v1/cromo/transactions/#{out.id}/confirm", headers: headers(key: "c-x"), as: :json
      expect(response).to have_http_status(:unprocessable_entity)
      expect(out.reload.status).to eq("transfer")
    end

    it "refuses to convert a movement that is already part of a transfer" do
      convert
      convert([ out.id ])
      expect(response).to have_http_status(:unprocessable_entity)
      expect(AccountTransfer.where(account_id: account.id).count).to eq(1)
    end

    it "is naturally idempotent: converting the same movements again changes nothing" do
      convert
      convert
      expect(response).to have_http_status(:ok)
      expect(json["data"]).to include("changed" => false)
      expect(AccountTransfer.where(account_id: account.id).count).to eq(1)
    end

    it "refuses a movement linked to a debt (unlink it first)" do
      debt = create(:debt, user: user, account: account)
      out.update!(debt_id: debt.id)
      convert
      expect(response).to have_http_status(:unprocessable_entity)
      expect(Transaction.where(id: [ out.id, back.id ]).pluck(:status)).to eq(%w[confirmed confirmed])
      expect(AuditEvent.count).to eq(0)
    end

    it "refuses two movements of the same type" do
      convert([ out.id, create(:transaction, user: user, account: account, date: "2026-07-17", year: 2026, month: 7).id ])
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "answers 404 for another tenant's movement" do
      other = create(:user, :confirmed)
      foreign = create(:transaction, user: other, account: other.default_account)
      convert([ foreign.id ])
      expect(response).to have_http_status(:not_found)
      expect(Transaction.exists?(foreign.id)).to be(true)
    end
  end

  describe "GET /api/v1/cromo/transactions" do
    it "shows each movement's currency, native amount and money account" do
      usd = FinancialAccount.create!(account: account, name: "ARQ", currency: "USD", kind: "asset")
      create(:transaction, user: user, account: account, date: "2026-12-10", year: 2026, month: 12, concept: "Pago",
                           amount: 3_476_000, transaction_type: "income", currency: "USD", original_amount: 1000,
                           financial_account_id: usd.id)
      get "/api/v1/cromo/transactions", params: { cromo: { from: "2026-12-01", to: "2026-12-31" } }, headers: headers
      row = json["data"].first
      expect(row).to include("currency" => "USD", "amount" => 3_476_000)
      expect(row["original_amount"].to_f).to eq(1000.0)
      expect(row["financial_account"]).to include("id" => usd.id, "name" => "ARQ", "currency" => "USD")
    end
  end
end
