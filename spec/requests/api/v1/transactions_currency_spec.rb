require "rails_helper"

# ASC-6: ingresos en otra moneda se guardan en su moneda + equivalente en COP con la TRM de esa fecha.
RSpec.describe "Transactions in foreign currency (ASC-6)" do
  let(:user) { create(:user, :confirmed) }
  let(:headers) { auth_headers_for(user) }
  let(:account) { user.default_account }

  def json = JSON.parse(response.body)

  before { stub_trm(rate: 3476, valid_from: Date.new(2026, 12, 3), valid_to: Date.new(2026, 12, 3)) }

  context "con la cuenta USD creada" do
    before { post "/api/v1/financial_accounts", params: { name: "ARQ", currency: "USD" }, headers: headers }

    it "registra un ingreso en USD con su equivalente en COP" do
      post "/api/v1/transactions",
           params: { date: "2026-12-03", concept: "You received 850 USD from GEM", amount: 850, currency: "USD",
                     transaction_type: "income", status: "pending", source: "gmail",
                     metadata: { source_event_id: "gmail:usd-1" } },
           headers: headers

      expect(response).to have_http_status(:created)
      attrs = json.dig("data", "attributes")
      expect(attrs).to include("currency" => "USD", "original_amount" => 850.0, "amount" => 2_954_600,
                               "exchange_rate" => 3476.0)
      expect(attrs["financial_account_id"]).to eq(FinancialAccount.find_by(currency: "USD").id)
      expect(attrs.dig("metadata", "fx")).to include("rate" => 3476.0, "source_date" => "2026-12-03", "fallback" => false)
    end

    it "un ingreso que coincide con la fuente de GEM en USD entra confirmado" do
      create(:income_source, user: user, name: "GEM Fire & Security", currency: "USD", expected_amount: 5_909_200,
                             expected_amount_native: 1700, cadence: "weekly", is_variable: true,
                             expected_day_from: 1, expected_day_to: 28)

      post "/api/v1/transactions",
           params: { date: "2026-12-03", concept: "You received 850 USD from GEM FIRE & SECURITY LLC", amount: 850,
                     currency: "USD", transaction_type: "income", status: "pending", source: "gmail" },
           headers: headers

      attrs = json.dig("data", "attributes")
      expect(attrs["status"]).to eq("confirmed")
      expect(attrs["income_source_id"]).to eq(IncomeSource.last.id)
      expect(attrs.dig("metadata", "auto_confirmed_reason")).to eq("income_source_match")
    end

    it "es idempotente por source_event_id con un correo en USD" do
      params = { date: "2026-12-03", concept: "USD", amount: 850, currency: "USD", transaction_type: "income",
                 source: "gmail", metadata: { source_event_id: "gmail:usd-2" } }
      post "/api/v1/transactions", params: params, headers: headers
      expect(response).to have_http_status(:created)
      post "/api/v1/transactions", params: params, headers: headers
      expect(response).to have_http_status(:conflict)
      expect(Transaction.where(currency: "USD").count).to eq(1)
    end

    it "suma el ingreso USD a la cuenta USD (no a la Principal) y cuenta como ingreso del mes en COP" do
      post "/api/v1/transactions",
           params: { date: "2026-12-03", concept: "GEM", amount: 850, currency: "USD", transaction_type: "income" },
           headers: headers

      get "/api/v1/summary", params: { month: 12, year: 2026 }, headers: headers
      expect(json.dig("balance", "income_confirmed")).to eq(2_954_600)

      get "/api/v1/financial_accounts", headers: headers
      by_currency = json["data"].to_h { |row| [ row["attributes"]["currency"], row["attributes"]["balance"] ] }
      expect(by_currency["USD"]).to eq(850.0)
    end
  end

  it "responde 422 no_account_for_currency si no hay cuenta en esa moneda" do
    post "/api/v1/transactions",
         params: { date: "2026-12-03", concept: "GEM", amount: 850, currency: "USD", transaction_type: "income" },
         headers: headers
    expect(response).to have_http_status(:unprocessable_entity)
    expect(json.dig("errors", 0, "code")).to eq("no_account_for_currency")
  end

  it "expone la TRM en GET /exchange_rates" do
    get "/api/v1/exchange_rates", params: { currency: "USD", date: "2026-12-03" }, headers: headers
    expect(response).to have_http_status(:ok)
    expect(json["data"]).to include("currency" => "USD", "rate" => 3476.0, "fallback" => false)
  end
end
