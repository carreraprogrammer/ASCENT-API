require "rails_helper"

# ASC-6: la conversión USD → COP es un traslado con los dos montos reales; nunca ingreso ni gasto.
RSpec.describe "Account transfers API (ASC-6)" do
  let(:user) { create(:user, :confirmed) }
  let(:headers) { auth_headers_for(user) }
  let(:account) { user.default_account }

  def json = JSON.parse(response.body)

  before do
    stub_trm(rate: 3476, valid_from: Date.new(2026, 12, 10), valid_to: Date.new(2026, 12, 10))
    # Diciembre ya tiene movimientos en COP (el saldo de la Principal cuenta desde que hay gastos).
    create(:transaction, user: user, month: 12, year: 2026, date: "2026-12-02", transaction_type: "income", amount: 3_000_000)
    create(:transaction, user: user, month: 12, year: 2026, date: "2026-12-02", amount: 500_000)
    post "/api/v1/financial_accounts", params: { name: "ARQ", currency: "USD", initial_balance: 1700, initial_balance_date: "2026-12-03" }, headers: headers
  end

  let(:usd_id) { FinancialAccount.find_by(account_id: account.id, currency: "USD").id }
  let(:principal_id) { FinancialAccount.find_by(account_id: account.id, is_default: true).id }

  def summary_balance
    get "/api/v1/summary", params: { month: 12, year: 2026 }, headers: headers
    json["balance"]
  end

  def balances
    get "/api/v1/financial_accounts", headers: headers
    json["data"].to_h { |row| [ row["attributes"]["currency"], row["attributes"]["balance"] ] }
  end

  it "traslada USD → COP con dos montos: 0 en ingresos y gastos, saldos correctos en ambas cuentas" do
    before = summary_balance

    post "/api/v1/account_transfers",
         params: { from_account_id: usd_id, to_account_id: principal_id, from_amount: 1000, to_amount: 3_476_000,
                   date: "2026-12-10", client_key: "conv-1" },
         headers: headers

    expect(response).to have_http_status(:created)
    attrs = json.dig("data", "attributes")
    expect(attrs).to include("from_currency" => "USD", "to_currency" => "COP", "from_amount" => 1000.0,
                             "to_amount" => 3_476_000.0, "implied_rate" => 3476.0, "fee_amount_cop" => 0,
                             "fee_transaction_id" => nil, "created" => true)

    after = summary_balance
    expect(after["income_confirmed"]).to eq(before["income_confirmed"])
    expect(after["expense_confirmed"]).to eq(before["expense_confirmed"])
    expect(balances).to eq("COP" => 2_500_000.0 + 3_476_000, "USD" => 700.0)
  end

  it "registra la diferencia contra la TRM como gasto en Costos financieros" do
    post "/api/v1/account_transfers",
         params: { from_currency: "USD", from_amount: 1000, to_amount: 3_400_000, date: "2026-12-10", client_key: "conv-2" },
         headers: headers

    expect(response).to have_http_status(:created)
    attrs = json.dig("data", "attributes")
    expect(attrs["to_account_id"]).to eq(principal_id)
    expect(attrs["fee_amount_cop"]).to eq(76_000)

    fee = Transaction.find(attrs["fee_transaction_id"])
    expect(fee).to have_attributes(transaction_type: "expense", status: "confirmed", amount: 76_000, currency: "COP")
    category = fee.category
    expect(category.code).to eq("costos_financieros")
    expect(category.color).to be_present
    expect(category.icon).to be_present

    # Los saldos quedan con los montos reales: la comisión no se descuenta dos veces.
    expect(balances).to eq("COP" => 2_500_000.0 + 3_400_000, "USD" => 700.0)
    # Y el gasto sí aparece en el mes.
    expect(summary_balance["expense_confirmed"]).to eq(500_000 + 76_000)
  end

  it "usa fee_amount explícito y reutiliza la categoría si ya existe" do
    Category.create!(account: account, user: user, name: "Costos financieros", code: "costos_financieros",
                     category_type: "necessary", color: "#123456", icon: "cashOutline")

    post "/api/v1/account_transfers",
         params: { from_currency: "USD", from_amount: 100, to_amount: 340_000, fee_amount: 5_000, date: "2026-12-10", client_key: "conv-3" },
         headers: headers

    expect(json.dig("data", "attributes", "fee_amount_cop")).to eq(5_000)
    expect(Category.where(account_id: account.id, code: "costos_financieros").count).to eq(1)
  end

  it "es idempotente por client_key" do
    params = { from_currency: "USD", from_amount: 100, to_amount: 347_600, date: "2026-12-10", client_key: "gmail:abc" }
    post "/api/v1/account_transfers", params: params, headers: headers
    expect(response).to have_http_status(:created)

    expect {
      post "/api/v1/account_transfers", params: params, headers: headers
    }.not_to change(AccountTransfer, :count)
    expect(response).to have_http_status(:ok)
    expect(json.dig("data", "attributes", "created")).to be(false)
  end

  it "rechaza un traslado a la misma cuenta" do
    post "/api/v1/account_transfers", params: { from_account_id: usd_id, to_account_id: usd_id, from_amount: 1, client_key: "x" }, headers: headers
    expect(response).to have_http_status(:unprocessable_entity)
    expect(json.dig("errors", 0, "code")).to eq("same_account")
  end

  it "lista los traslados del mes" do
    post "/api/v1/account_transfers", params: { from_currency: "USD", from_amount: 100, to_amount: 347_600, date: "2026-12-10", client_key: "k" }, headers: headers
    get "/api/v1/account_transfers", params: { month: 12, year: 2026 }, headers: headers
    expect(json["data"].size).to eq(1)
  end
end
