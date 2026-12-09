require "rails_helper"

# ASC-8: una compra con tarjeta de crédito es deuda (pasivo de su tarjeta), no salida de pesos.
# Sigue siendo gasto del mes para presupuesto y ritmo diario.
RSpec.describe "Credit card purchases as liability (ASC-8)" do
  let(:user) { create(:user, :confirmed) }
  let(:headers) { auth_headers_for(user) }
  let(:account) { user.default_account }

  def json = JSON.parse(response.body)

  def balance_of(name)
    get "/api/v1/financial_accounts", headers: headers
    row = json["data"].find { |r| r["attributes"]["name"] == name }
    row["attributes"]["balance"]
  end

  def expense_confirmed
    get "/api/v1/summary", params: { month: 12, year: 2026 }, headers: headers
    json.dig("balance", "expense_confirmed")
  end

  def post_purchase(amount:, last4:, key:)
    post "/api/v1/transactions",
         params: { date: "2026-12-10", concept: "Compra sintética #{key}", amount: amount, transaction_type: "expense",
                   payment_source: "credit_card", status: "confirmed", source: "gmail",
                   metadata: { card_last4: last4, source_event_id: "gmail:#{key}" } },
         headers: headers
  end

  before do
    seed_principal_month(user)
    principal_for(account)
    create_card(account, last4: "7248", name: "LifeMiles gastos", opening: 1_000_000)
    create_card(account, last4: "1322", name: "Suscripciones", opening: 0)
  end

  it "ASC-8 CA1: una compra con tarjeta terminada en 7248 sube el pasivo de esa tarjeta y deja Principal igual" do
    expect(balance_of("Principal")).to eq(2_500_000.0)

    post_purchase(amount: 200_000, last4: "7248", key: "p1")

    expect(response).to have_http_status(:created)
    attrs = json.dig("data", "attributes")
    expect(attrs["financial_account_id"]).to eq(FinancialAccount.find_by(name: "LifeMiles gastos").id)
    expect(attrs["status"]).to eq("confirmed")
    expect(balance_of("Principal")).to eq(2_500_000.0)
    expect(balance_of("LifeMiles gastos")).to eq(1_200_000.0)
    expect(balance_of("Suscripciones")).to eq(0.0)
  end

  it "ASC-8 CA1: una compra con la segunda tarjeta terminada en 1322 sube su propio pasivo y deja Principal igual" do
    post_purchase(amount: 45_000, last4: "1322", key: "p2")

    expect(response).to have_http_status(:created)
    expect(json.dig("data", "attributes", "financial_account_id")).to eq(FinancialAccount.find_by(name: "Suscripciones").id)
    expect(balance_of("Principal")).to eq(2_500_000.0)
    expect(balance_of("Suscripciones")).to eq(45_000.0)
    expect(balance_of("LifeMiles gastos")).to eq(1_000_000.0)
  end

  it "ASC-8 CA1: sin card_last4 en metadata reconoce la terminación del concepto con el formato real (****1322)" do
    post "/api/v1/transactions",
         params: { date: "2026-12-10", concept: "Compra Tarjeta Credito ****1322 - Suscripcion sintetica", amount: 30_000,
                   transaction_type: "expense", payment_source: "credit_card", status: "confirmed", source: "gmail",
                   metadata: { source_event_id: "gmail:p-ast" } },
         headers: headers

    expect(response).to have_http_status(:created)
    expect(json.dig("data", "attributes", "financial_account_id")).to eq(FinancialAccount.find_by(name: "Suscripciones").id)
    expect(balance_of("Principal")).to eq(2_500_000.0)
    expect(balance_of("Suscripciones")).to eq(30_000.0)
  end

  it "ASC-8 CA1: la compra con tarjeta sigue contando como gasto del mes aunque no sea salida de caja" do
    expect(expense_confirmed).to eq(500_000)

    post_purchase(amount: 200_000, last4: "7248", key: "p3")

    expect(expense_confirmed).to eq(700_000)
    expect(balance_of("Principal")).to eq(2_500_000.0)
  end

  it "ASC-8 CA1: sin terminación conocida la compra queda por revisar y no toca Principal ni ningún pasivo" do
    post_purchase(amount: 90_000, last4: "0000", key: "p4")

    expect(response).to have_http_status(:created)
    attrs = json.dig("data", "attributes")
    expect(attrs["status"]).to eq("pending")
    expect(attrs["financial_account_id"]).to be_nil
    expect(attrs.dig("metadata", "review_reason")).to eq("unknown_card")
    expect(balance_of("Principal")).to eq(2_500_000.0)
    expect(balance_of("LifeMiles gastos")).to eq(1_000_000.0)
    expect(balance_of("Suscripciones")).to eq(0.0)
  end

  it "ASC-8 reversión: una compra reversada baja el pasivo, deja Principal igual, anula el gasto del mes y no borra la fila" do
    post_purchase(amount: 200_000, last4: "7248", key: "p5")
    id = json.dig("data", "id")
    expect(balance_of("LifeMiles gastos")).to eq(1_200_000.0)
    expect(expense_confirmed).to eq(700_000)

    post "/api/v1/transaction_reversals",
         params: { card_last4: "7248", amount: 200_000, date: "2026-12-11", client_key: "gmail:rev-p5" },
         headers: headers

    expect(response).to have_http_status(:created)
    expect(balance_of("LifeMiles gastos")).to eq(1_000_000.0)
    expect(balance_of("Principal")).to eq(2_500_000.0)
    expect(expense_confirmed).to eq(500_000)
    row = Transaction.find_by(id: id)
    expect(row).to be_present
    expect(row.status).to eq("transfer")
  end
end
