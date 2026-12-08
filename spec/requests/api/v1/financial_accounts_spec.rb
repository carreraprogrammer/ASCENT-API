require "rails_helper"

# ASC-6: cuentas en varias monedas. La moneda principal es COP.
RSpec.describe "Financial accounts API (ASC-6)" do
  let(:user) { create(:user, :confirmed) }
  let(:headers) { auth_headers_for(user) }
  let(:account) { user.default_account }

  before { stub_trm(rate: 3476, valid_from: Date.current - 1, valid_to: Date.current + 1) }

  def json = JSON.parse(response.body)

  describe "cuentas existentes intactas tras la migración" do
    before do
      create(:transaction, user: user, month: 4, year: 2026, transaction_type: "income", amount: 5_000_000)
      create(:transaction, user: user, month: 4, year: 2026, amount: 1_200_000)
      BalanceAdjustment.create!(account: account, date: Date.new(2026, 4, 30), amount: -300_000, description: "Ajuste")
    end

    it "deja todo en COP, sin cuenta asignada y con el mismo saldo de antes" do
      expect(Transaction.where(account_id: account.id).pluck(:currency).uniq).to eq([ "COP" ])
      expect(Transaction.where(account_id: account.id).pluck(:financial_account_id).uniq).to eq([ nil ])
      expect(BalanceAdjustment.where(account_id: account.id).pluck(:currency).uniq).to eq([ "COP" ])
      expect(IncomeSource.new.currency).to eq("COP")

      # Misma definición de saldo que antes del ticket: 5.000.000 - 1.200.000 - 300.000.
      expect(Finanzas::Repositories::TransactionRepository.new.confirmed_balance(account_id: account.id)).to eq(3_500_000)

      get "/api/v1/summary", params: { month: 4, year: 2026 }, headers: headers
      expect(json.dig("balance", "net_balance")).to eq(3_500_000)
      expect(json.dig("balance", "foreign_currency", "includes_foreign")).to be(false)
    end

    it "lista la cuenta Principal en COP con ese mismo saldo" do
      get "/api/v1/financial_accounts", headers: headers

      expect(response).to have_http_status(:ok)
      expect(json["data"].size).to eq(1)
      attrs = json["data"].first["attributes"]
      expect(attrs).to include("name" => "Principal", "currency" => "COP", "kind" => "asset",
                               "is_default" => true, "balance" => 3_500_000.0, "balance_cop" => 3_500_000)
      expect(json.dig("meta", "total_cop")).to eq(3_500_000)
      expect(json.dig("meta", "main_currency")).to eq("COP")
    end
  end

  describe "POST /api/v1/financial_accounts" do
    it "crea la cuenta en USD y registra el saldo inicial como ajuste, nunca como transacción" do
      expect {
        post "/api/v1/financial_accounts",
             params: { name: "ARQ", currency: "USD", institution: "ARQ", initial_balance: 850, initial_balance_date: "2026-12-03" },
             headers: headers
      }.not_to change(Transaction, :count)

      expect(response).to have_http_status(:created)
      attrs = json.dig("data", "attributes")
      expect(attrs).to include("name" => "ARQ", "currency" => "USD", "kind" => "asset", "balance" => 850.0,
                               "balance_cop" => 2_954_600)
      expect(attrs.dig("exchange_rate", "rate")).to eq(3476.0)

      adj = BalanceAdjustment.last
      expect(adj.currency).to eq("USD")
      expect(adj.original_amount).to eq(850)
      expect(adj.financial_account_id).to eq(json.dig("data", "id").to_i)
    end

    it "rechaza monedas no soportadas" do
      post "/api/v1/financial_accounts", params: { name: "Euros", currency: "EUR" }, headers: headers
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "deja listo el tipo pasivo para la tarjeta" do
      post "/api/v1/financial_accounts", params: { name: "TC LifeMiles", kind: "liability" }, headers: headers
      expect(response).to have_http_status(:created)
      expect(json.dig("data", "attributes", "kind")).to eq("liability")
    end
  end

  describe "PATCH /api/v1/financial_accounts/:id" do
    it "permite cambiar la moneda solo si la cuenta no tiene movimientos" do
      post "/api/v1/financial_accounts", params: { name: "ARQ" }, headers: headers
      id = json.dig("data", "id")

      patch "/api/v1/financial_accounts/#{id}", params: { currency: "USD" }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(json.dig("data", "attributes", "currency")).to eq("USD")

      post "/api/v1/financial_accounts/#{id}/initial_balance", params: { amount: 100, date: "2026-12-03" }, headers: headers
      patch "/api/v1/financial_accounts/#{id}", params: { currency: "COP" }, headers: headers
      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  describe "POST /api/v1/financial_accounts/:id/initial_balance" do
    it "es idempotente por client_key" do
      post "/api/v1/financial_accounts", params: { name: "ARQ", currency: "USD" }, headers: headers
      id = json.dig("data", "id")

      post "/api/v1/financial_accounts/#{id}/initial_balance", params: { amount: 850, date: "2026-12-03", client_key: "k1" }, headers: headers
      expect(response).to have_http_status(:created)
      expect(json.dig("data", "attributes")).to include("currency" => "USD", "amount_native" => 850.0, "amount_cop" => 2_954_600)

      post "/api/v1/financial_accounts/#{id}/initial_balance", params: { amount: 850, date: "2026-12-03", client_key: "k1" }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(BalanceAdjustment.where(financial_account_id: id).count).to eq(1)
    end
  end

  describe "consolidado en COP" do
    it "convierte las cuentas USD con la TRM de hoy y lo indica" do
      create(:transaction, user: user, month: 4, year: 2026, transaction_type: "income", amount: 5_000_000)
      create(:transaction, user: user, month: 4, year: 2026, amount: 1_000_000)
      post "/api/v1/financial_accounts", params: { name: "ARQ", currency: "USD", initial_balance: 1700, initial_balance_date: "2026-12-03" }, headers: headers

      get "/api/v1/summary", params: { month: 4, year: 2026 }, headers: headers

      expect(json.dig("balance", "net_balance")).to eq(4_000_000 + 5_909_200)
      fx = json.dig("balance", "foreign_currency")
      expect(fx["includes_foreign"]).to be(true)
      expect(fx["note"]).to eq("Incluye 1.700,00 USD a TRM de hoy (3.476,00)")
      expect(fx["accounts"].first).to include("currency" => "USD", "balance" => 1700.0, "balance_cop" => 5_909_200)
    end
  end
end
