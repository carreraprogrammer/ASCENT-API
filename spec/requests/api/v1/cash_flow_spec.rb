require "rails_helper"

# ASC-8: el flujo de caja siempre visible. GET /api/v1/cash_flow responde, con datos de la cuenta:
#   pesos_disponibles (activos COP), dolares, tarjeta_por_pagar, neto_hoy, proyeccion (día por día hasta el
#   próximo ingreso), proximo_ingreso, punto_mas_bajo, faltante y hasta_fin_de_mes.
# Reglas fijadas por estas pruebas:
#   neto_hoy = pesos_disponibles - tarjeta_por_pagar.total (los dólares no entran, solo se muestran con su equivalente).
#   La proyección suma ingresos esperados por fecha, resta obligaciones por due_day y el débito de la tarjeta en su día.
#   faltante = el punto más bajo cuando queda en negativo (monto positivo y el día en que ocurre), si no null.
RSpec.describe "Cash flow API (ASC-8)" do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user, :confirmed) }
  let(:headers) { auth_headers_for(user) }
  let(:account) { user.default_account }
  let(:obligation_amount) { 800_000 }

  def json = JSON.parse(response.body)

  def attrs = json.dig("data", "attributes")

  def day(rows, date) = rows.find { |r| r["fecha"] == date }

  before do
    travel_to Time.zone.local(2026, 12, 10, 12, 0, 0)
    stub_trm(rate: 3476, valid_from: Date.new(2026, 12, 10), valid_to: Date.new(2026, 12, 10))
    seed_principal_month(user) # Principal: 2.500.000
    post "/api/v1/financial_accounts", params: { name: "ARQ", currency: "USD", initial_balance: 1000, initial_balance_date: "2026-12-03" }, headers: headers
    create_card(account, last4: "7248", name: "LifeMiles gastos", debit_day: 25, opening: 1_200_000)
    source = create(:income_source, user: user, name: "Fuente sintética", expected_day_from: 28, expected_day_to: 28, expected_amount: 3_000_000)
    create(:income_source_schedule, income_source: source, expected_day_from: 28, expected_day_to: 28, expected_amount: 3_000_000)
    create(:recurring_obligation, user: user, account: account, name: "Arriendo sintético", amount: obligation_amount, due_day: 15)
  end

  after { travel_back }

  it "ASC-8 CA4: responde pesos disponibles, dólares con TRM, tarjeta por pagar con próximo débito y neto de hoy" do
    get "/api/v1/cash_flow", headers: headers

    expect(response).to have_http_status(:ok)
    expect(attrs["pesos_disponibles"]).to eq(2_500_000)
    expect(attrs["dolares"]).to include("monto_usd" => 1000.0, "equivalente_cop" => 3_476_000, "trm" => 3476.0, "fecha_trm" => "2026-12-10")
    expect(attrs["tarjeta_por_pagar"]["total"]).to eq(1_200_000)
    expect(attrs["tarjeta_por_pagar"]["proximo_debito"]).to eq("2026-12-25")
    expect(attrs["tarjeta_por_pagar"]["por_tarjeta"].size).to eq(1)
    expect(attrs["tarjeta_por_pagar"]["por_tarjeta"].first).to include("terminacion" => "7248", "nombre" => "LifeMiles gastos", "saldo" => 1_200_000)
    expect(attrs["neto_hoy"]).to eq(1_300_000)
  end

  it "ASC-8 CA4: los dólares no se suman a los pesos disponibles ni al neto" do
    get "/api/v1/cash_flow", headers: headers

    expect(attrs["pesos_disponibles"]).not_to eq(2_500_000 + 3_476_000)
    expect(attrs["neto_hoy"]).to eq(attrs["pesos_disponibles"] - attrs["tarjeta_por_pagar"]["total"])
  end

  it "ASC-8 CA4: la proyección día por día hasta el próximo ingreso trae ingresos, obligaciones, débito de tarjeta y saldo" do
    get "/api/v1/cash_flow", headers: headers

    rows = attrs["proyeccion"]
    expect(rows.first["fecha"]).to eq("2026-12-10")
    expect(rows.last["fecha"]).to eq("2026-12-28")
    expect(rows.size).to eq(19)
    expect(rows.first).to include("ingresos" => 0, "obligaciones" => 0, "debito_tarjeta" => 0, "saldo_cop" => 2_500_000)
    expect(day(rows, "2026-12-15")).to include("ingresos" => 0, "obligaciones" => 800_000, "debito_tarjeta" => 0, "saldo_cop" => 1_700_000)
    expect(day(rows, "2026-12-25")).to include("ingresos" => 0, "obligaciones" => 0, "debito_tarjeta" => 1_200_000, "saldo_cop" => 500_000)
    expect(day(rows, "2026-12-28")).to include("ingresos" => 3_000_000, "saldo_cop" => 3_500_000)
    expect(attrs["proximo_ingreso"]).to include("fecha" => "2026-12-28", "fuente" => "Fuente sintética")
  end

  it "ASC-8 CA4: el punto más bajo antes del próximo ingreso y sin faltante cuando alcanza" do
    get "/api/v1/cash_flow", headers: headers

    expect(attrs["punto_mas_bajo"]).to eq("fecha" => "2026-12-25", "saldo" => 500_000)
    expect(attrs["faltante"]).to be_nil
  end

  it "ASC-8 CA4: hasta fin de mes trae el mismo resumen y llega al 31 de diciembre" do
    get "/api/v1/cash_flow", headers: headers

    eom = attrs["hasta_fin_de_mes"]
    expect(eom["proyeccion"].last).to include("fecha" => "2026-12-31", "saldo_cop" => 3_500_000)
    expect(eom["punto_mas_bajo"]).to eq("fecha" => "2026-12-25", "saldo" => 500_000)
    expect(eom["faltante"]).to be_nil
  end

  context "cuando no alcanza antes del próximo ingreso" do
    let(:obligation_amount) { 3_000_000 }

    it "ASC-8 CA4: muestra cuánto falta y qué día" do
      get "/api/v1/cash_flow", headers: headers

      expect(day(attrs["proyeccion"], "2026-12-15")["saldo_cop"]).to eq(-500_000)
      expect(attrs["punto_mas_bajo"]).to eq("fecha" => "2026-12-25", "saldo" => -1_700_000)
      expect(attrs["faltante"]).to eq("monto" => 1_700_000, "fecha" => "2026-12-25")
      expect(attrs["hasta_fin_de_mes"]["faltante"]).to eq("monto" => 1_700_000, "fecha" => "2026-12-25")
    end
  end

  it "ASC-8 CA4: exige autenticación" do
    get "/api/v1/cash_flow"

    expect(response).to have_http_status(:unauthorized)
  end
end
