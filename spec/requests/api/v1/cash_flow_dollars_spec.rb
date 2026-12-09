require "rails_helper"

# ASC-10: el flujo de caja con dólares, GEM semanal en USD, obligaciones con tarjeta, ingresos extraordinarios y las
# fechas reales de las tarjetas. GET /api/v1/cash_flow suma a los campos de ASC-8 (que siguen igual):
#   neto_total      = pesos_disponibles + dolares.equivalente_cop - tarjeta_por_pagar.total
#   neto_solo_pesos = pesos_disponibles - tarjeta_por_pagar.total   (neto_hoy sigue siendo ese mismo valor, un ciclo)
#   titular         = { tipo: "convertir_usd" | "faltante" | "alcanza", texto:, texto_en:, faltante_cop:, fecha:,
#                       usd_a_convertir:, usd_disponibles: }  (convertir_usd: faltan pesos pero alcanzan los dólares)
#   tarjeta_por_pagar.por_tarjeta[]: dia_corte, dia_limite_pago, dia_habitual_pago, proximo_pago_habitual,
#                       limite_sin_intereses, pago_esperado_corte (nada de "débito automático" en ningún texto)
#   proyeccion[] suma: ingresos_usd, ingresos_usd_cop, ingresos_extraordinarios, obligaciones_tarjeta, tarjeta_por_pagar
#   hasta_fin_de_mes.margen_libre incluye los dólares y el ingreso esperado en USD, con su fórmula.
# La proyección paga la tarjeta en dia_habitual_pago (si falta, cae a debit_day: compatibilidad).
# Escenario fijo (hoy jueves 10 dic 2026, TRM 3.476), compartido con los fixtures de UI y agentes:
#   pesos 2.500.000; USD 1.000 = 3.476.000; tarjeta 7248 por pagar 1.200.000; neto_total 4.776.000; neto_solo_pesos 1.300.000;
#   GEM 1.000 USD al mes en 5 jueves de diciembre = 200 USD por jueves; margen libre a fin de mes 9.061.600.
RSpec.describe "Cash flow con dólares (ASC-10)" do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user, :confirmed) }
  # Se genera en cada uso (no memoizado): tras travel_to el JWT debe nacer en la fecha viajada, o caduca (1 h).
  def headers = auth_headers_for(user)
  let(:account) { user.default_account }
  let(:obligation_amount) { 800_000 }
  let(:usd_initial) { 1000 }
  let(:obligation_extra) { {} }
  let!(:card) { create_card_7248(account, opening: 1_200_000) }

  def json = JSON.parse(response.body)

  def attrs = json.dig("data", "attributes")

  def day(rows, date) = rows.find { |r| r["fecha"] == date }

  def fetch_cash_flow
    get "/api/v1/cash_flow", headers: headers
    attrs
  end

  before do
    travel_to Time.zone.local(2026, 12, 10, 12, 0, 0)
    stub_trm(rate: 3476, valid_from: Date.new(2026, 12, 10), valid_to: Date.new(2026, 12, 10))
    seed_principal_month(user)
    post "/api/v1/financial_accounts", params: { name: "ARQ", currency: "USD", initial_balance: usd_initial, initial_balance_date: "2026-12-03" }, headers: headers
    source = create(:income_source, user: user, name: "Fuente sintética", expected_day_from: 28, expected_day_to: 28, expected_amount: 3_000_000)
    create(:income_source_schedule, income_source: source, expected_day_from: 28, expected_day_to: 28, expected_amount: 3_000_000)
    create(:income_source, user: user, name: "GEM sintético", currency: "USD", expected_amount: 1, expected_amount_native: 1000,
                           cadence: "weekly", day_of_week: 4, expected_day_from: 1, expected_day_to: 28)
    create(:recurring_obligation, user: user, account: account, name: "Arriendo sintético", amount: obligation_amount, due_day: 15, **obligation_extra)
  end

  after { travel_back }

  describe "CA7: neto con dólares y neto solo en pesos" do
    it "ASC-10 CA7: neto_total = pesos + dólares a TRM - tarjeta; neto_solo_pesos y neto_hoy no cuentan los dólares" do
      data = fetch_cash_flow

      expect(response).to have_http_status(:ok)
      expect(data["pesos_disponibles"]).to eq(2_500_000)
      expect(data["dolares"]).to include("monto_usd" => 1000.0, "equivalente_cop" => 3_476_000)
      expect(data["tarjeta_por_pagar"]["total"]).to eq(1_200_000)
      expect(data["neto_total"]).to eq(4_776_000)
      expect(data["neto_solo_pesos"]).to eq(1_300_000)
      expect(data["neto_hoy"]).to eq(1_300_000)
    end

    it "ASC-10 CA7: el margen libre incluye dólares y el ingreso esperado en USD y muestra su fórmula" do
      margin = fetch_cash_flow.dig("hasta_fin_de_mes", "margen_libre")

      expect(margin).to include(
        "valor" => 9_061_600,
        "formula" => "pesos + dólares a TRM + ingresos esperados (pesos y USD) - obligaciones pendientes - tarjeta por pagar",
        "pesos_disponibles" => 2_500_000,
        "dolares_cop" => 3_476_000,
        "ingresos_esperados" => 3_000_000,
        "ingresos_esperados_usd" => 600.0,
        "ingresos_esperados_usd_cop" => 2_085_600,
        "obligaciones_pendientes" => 800_000,
        "debito_tarjeta" => 1_200_000
      )
    end
  end

  describe "CA1: el titular cuando faltan pesos" do
    let(:obligation_amount) { 3_038_000 }

    it "ASC-10 CA1: con pesos insuficientes y dólares suficientes dice cuánto convertir, cuándo y a cuántos USD equivale" do
      titular = fetch_cash_flow["titular"]

      expect(titular).to include(
        "tipo" => "convertir_usd",
        "faltante_cop" => 1_738_000,
        "fecha" => "2026-12-24",
        "usd_a_convertir" => 500.0,
        "usd_disponibles" => 1000.0,
        "texto" => "Convierte 500 USD (~$1.738.000 COP) el 24 de diciembre para cubrir lo que falta en pesos",
        "texto_en" => "Convert 500 USD (~COP 1,738,000) on December 24 to cover the peso shortfall"
      )
      expect(titular["texto"]).not_to match(/te faltan/i)
      expect(titular["texto_en"]).not_to match(/you('| a)re short/i)
    end

    context "cuando no alcanza ni con los dólares" do
      let(:usd_initial) { 100 }

      it "ASC-10 CA1: solo entonces dice 'te faltan' a secas" do
        titular = fetch_cash_flow["titular"]

        expect(titular).to include(
          "tipo" => "faltante",
          "faltante_cop" => 1_738_000,
          "fecha" => "2026-12-24",
          "texto" => "Te faltan $1.738.000 el 24 de diciembre",
          "texto_en" => "Short COP 1,738,000 on December 24"
        )
        expect(titular["texto"]).not_to match(/convierte/i)
      end
    end
  end

  it "ASC-10 CA1: sin faltante el titular dice que alcanza y no menciona faltantes" do
    titular = fetch_cash_flow["titular"]

    expect(titular["tipo"]).to eq("alcanza")
    expect(titular["texto"]).not_to match(/te faltan|convierte/i)
  end

  describe "CA2 y CA6: fechas de cada tarjeta" do
    let!(:card_1322) { create_card(account, last4: "1322", name: "Suscripciones", cut_day: 25, payment_due_day: 8, usual_pay_day: 25, opening: 300_000) }

    it "ASC-10 CA2: cada tarjeta trae cuándo suele pagar Daniel y hasta cuándo puede pagar sin intereses" do
      cards = fetch_cash_flow["tarjeta_por_pagar"]["por_tarjeta"].to_h { |c| [ c["terminacion"], c ] }

      expect(cards["7248"]).to include("dia_corte" => 24, "dia_limite_pago" => 10, "dia_habitual_pago" => 24,
                                       "proximo_pago_habitual" => "2026-12-24", "limite_sin_intereses" => "2027-01-10")
      expect(cards["1322"]).to include("dia_corte" => 25, "dia_limite_pago" => 8, "dia_habitual_pago" => 25,
                                       "proximo_pago_habitual" => "2026-12-25", "limite_sin_intereses" => "2027-01-08")
      expect(attrs["tarjeta_por_pagar"]["proximo_pago_habitual"]).to eq("2026-12-24")
    end

    it "ASC-10 CA2: el 25 de diciembre (día después del corte) la 7248 sigue mostrando limite_sin_intereses 2027-01-10, no 2027-02-10" do
      travel_to Time.zone.local(2026, 12, 25, 12, 0, 0)
      stub_trm(rate: 3476, valid_from: Date.new(2026, 12, 25), valid_to: Date.new(2026, 12, 25))

      cards = fetch_cash_flow["tarjeta_por_pagar"]["por_tarjeta"].to_h { |c| [ c["terminacion"], c ] }

      expect(cards["7248"]["limite_sin_intereses"]).to eq("2027-01-10")
    end

    it "ASC-10 CA2: el 11 de enero (límite del extracto ya vencido) la 7248 pasa al límite del corte siguiente, 2027-02-10" do
      travel_to Time.zone.local(2027, 1, 11, 12, 0, 0)
      stub_trm(rate: 3476, valid_from: Date.new(2027, 1, 11), valid_to: Date.new(2027, 1, 11))

      cards = fetch_cash_flow["tarjeta_por_pagar"]["por_tarjeta"].to_h { |c| [ c["terminacion"], c ] }

      expect(cards["7248"]["limite_sin_intereses"]).to eq("2027-02-10")
    end

    it "ASC-10 CA2: la proyección paga cada tarjeta en el día que suele pagar y ningún texto dice 'débito automático'" do
      rows = fetch_cash_flow["proyeccion"]

      expect(day(rows, "2026-12-24")["debito_tarjeta"]).to eq(1_200_000)
      expect(day(rows, "2026-12-25")["debito_tarjeta"]).to eq(300_000)
      expect(response.body).not_to match(/d[eé]bito autom[aá]tico/i)
    end
  end

  describe "CA3: pago semanal en USD" do
    it "ASC-10 CA3: GEM aparece cada jueves con monto mensual / jueves del mes (200 USD) y su equivalente en COP" do
      rows = fetch_cash_flow["proyeccion"]

      %w[2026-12-17 2026-12-24].each do |thursday|
        expect(day(rows, thursday)).to include("ingresos_usd" => 200.0, "ingresos_usd_cop" => 695_200)
      end
      expect(day(rows, "2026-12-16")).to include("ingresos_usd" => 0, "ingresos_usd_cop" => 0)
      expect(day(rows, "2026-12-18")).to include("ingresos_usd" => 0)
      expect(attrs.dig("hasta_fin_de_mes", "proyeccion").select { |r| r["ingresos_usd"].to_f.positive? }.map { |r| r["fecha"] })
        .to eq(%w[2026-12-17 2026-12-24 2026-12-31])
    end

    it "ASC-10 CA3: el ingreso en USD no se suma al saldo en pesos de la proyección" do
      rows = fetch_cash_flow["proyeccion"]

      expect(day(rows, "2026-12-17")["saldo_cop"]).to eq(1_700_000)
      expect(day(rows, "2026-12-17")["ingresos"]).to eq(0)
    end
  end

  describe "CA4: obligación pagada con tarjeta" do
    let(:obligation_extra) { { payment_method: "card", payment_card_id: card.id } }

    it "ASC-10 CA4: no baja los pesos proyectados y sube la tarjeta por pagar en su fecha" do
      rows = fetch_cash_flow["proyeccion"]

      expect(day(rows, "2026-12-14")).to include("tarjeta_por_pagar" => 1_200_000)
      expect(day(rows, "2026-12-15")).to include("obligaciones" => 0, "obligaciones_tarjeta" => 800_000,
                                                  "saldo_cop" => 2_500_000, "tarjeta_por_pagar" => 2_000_000)
    end

    it "ASC-10 CA4: el día de pago de la tarjeta sale el total, obligación incluida, y no se cuenta dos veces" do
      rows = fetch_cash_flow["proyeccion"]

      expect(day(rows, "2026-12-24")).to include("debito_tarjeta" => 2_000_000, "saldo_cop" => 500_000, "tarjeta_por_pagar" => 0)
      expect(attrs["tarjeta_por_pagar"]["total"]).to eq(1_200_000)
    end
  end

  describe "CA5: ingreso extraordinario esperado" do
    def create_prima
      post "/api/v1/expected_incomes",
           params: { name: "Prima sintética", date: "2026-12-20", amount: 2_000_000, currency: "COP" }, headers: headers
    end

    it "ASC-10 CA5: se registra con fecha y monto y entra a la proyección ese día" do
      create_prima

      expect(response).to have_http_status(:created)
      expect(json["data"]["attributes"]).to include("name" => "Prima sintética", "date" => "2026-12-20", "amount" => 2_000_000,
                                                     "currency" => "COP", "status" => "expected")
      row = day(fetch_cash_flow["proyeccion"], "2026-12-20")
      expect(row).to include("ingresos" => 2_000_000, "ingresos_extraordinarios" => 2_000_000)
      expect(day(attrs["hasta_fin_de_mes"]["proyeccion"], "2026-12-31")["saldo_cop"]).to eq(5_500_000)
    end

    it "ASC-10 CA5: al llegar la transacción real queda cumplido y sale de la proyección sin contarse dos veces" do
      create_prima
      expect(fetch_cash_flow.dig("hasta_fin_de_mes", "margen_libre", "ingresos_extraordinarios")).to eq(2_000_000)

      travel_to Time.zone.local(2026, 12, 20, 12, 0, 0)
      real = create(:transaction, user: user, month: 12, year: 2026, date: "2026-12-20", transaction_type: "income", amount: 2_000_000,
                                  concept: "Prima sintética recibida")

      get "/api/v1/expected_incomes", headers: headers
      row = json["data"].find { |r| r["attributes"]["name"] == "Prima sintética" }
      expect(row["attributes"]).to include("status" => "fulfilled", "fulfilled_transaction_id" => real.id)

      data = fetch_cash_flow
      expect(data["hasta_fin_de_mes"]["proyeccion"].sum { |r| r["ingresos_extraordinarios"] }).to eq(0)
      expect(data.dig("hasta_fin_de_mes", "margen_libre", "ingresos_extraordinarios")).to eq(0)
      expect(data["pesos_disponibles"]).to eq(4_500_000)
    end

    it "ASC-10 CA5: GET /cash_flow y GET /expected_incomes no escriben en la base; el cumplimiento se calcula en memoria" do
      create_prima
      travel_to Time.zone.local(2026, 12, 20, 12, 0, 0)
      create(:transaction, user: user, month: 12, year: 2026, date: "2026-12-20", transaction_type: "income", amount: 2_000_000,
                           concept: "Prima sintética recibida")
      snapshot = -> { ExpectedIncome.order(:id).pluck(:id, :status, :fulfilled_transaction_id, :updated_at) }
      before_rows = snapshot.call

      expect { get "/api/v1/cash_flow", headers: headers }.not_to change { snapshot.call }
      expect(attrs["hasta_fin_de_mes"]["proyeccion"].sum { |r| r["ingresos_extraordinarios"] }).to eq(0)
      expect(attrs.dig("hasta_fin_de_mes", "margen_libre", "ingresos_extraordinarios")).to eq(0)

      expect { get "/api/v1/expected_incomes", headers: headers }.not_to change { snapshot.call }
      expect(ExpectedIncome.order(:id).pluck(:id, :status, :fulfilled_transaction_id, :updated_at)).to eq(before_rows)
      expect(before_rows.map { |r| r[1] }).to eq([ "expected" ])
    end

    it "ASC-10 CA5: GET /cash_flow y GET /expected_incomes no llaman a ReconcileExpectedIncomes ni a fulfill!" do
      create_prima
      travel_to Time.zone.local(2026, 12, 20, 12, 0, 0)
      create(:transaction, user: user, month: 12, year: 2026, date: "2026-12-20", transaction_type: "income", amount: 2_000_000,
                           concept: "Prima sintética recibida")
      expect_any_instance_of(Finanzas::Repositories::ExpectedIncomeRepository).not_to receive(:fulfill!)

      get "/api/v1/cash_flow", headers: headers
      expect(response).to have_http_status(:ok)
      get "/api/v1/expected_incomes", headers: headers
      expect(response).to have_http_status(:ok)
    end

    it "ASC-10 CA5: exige autenticación y monto positivo" do
      post "/api/v1/expected_incomes", params: { name: "Prima", date: "2026-12-20", amount: 1, currency: "COP" }
      expect(response).to have_http_status(:unauthorized)

      post "/api/v1/expected_incomes", params: { name: "Prima", date: "2026-12-20", amount: 0, currency: "COP" }, headers: headers
      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  describe "pago esperado del corte por tarjeta" do
    it "ASC-10: la tarjeta trae pago_esperado_corte igual a lo que se debe de ella" do
      card_purchase!(user, card, date: "2026-12-08", amount: 150_000)

      row = fetch_cash_flow["tarjeta_por_pagar"]["por_tarjeta"].first

      expect(row).to include("saldo" => 1_350_000, "pago_esperado_corte" => 1_350_000)
    end
  end
end
