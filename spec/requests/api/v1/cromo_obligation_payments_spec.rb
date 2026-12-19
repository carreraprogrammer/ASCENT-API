require "rails_helper"

# ASC-14 Partes 1 y 3 (obligaciones): cada pago ligado a una obligación cubre un período (mes de vencimiento, YYYY-MM).
# Contrato fijado por estas pruebas (rutas bajo /api/v1/cromo, service account, parámetros dentro de `cromo`):
#   POST /obligation_payments          aplicar_pago_a_obligacion: transaction_id, obligation_id, period? (YYYY-MM)
#   POST /obligation_payments/unapply  desaplicar: transaction_id (no borra; deja recurring_obligation_id y
#                                      obligation_period en null)
#   GET  /upcoming_obligations         obligaciones_proximas: from? (fecha, por defecto hoy en Bogotá), days? (15);
#                                      data: [{ id, name, amount, due_date, period }] ordenado por due_date; no trae los
#                                      períodos cubiertos, omitidos ni pausados
#   POST /recurring_obligations        acepta omit_periods: ["YYYY-MM"] y pause_until: "YYYY-MM-DD"
# Scopes: escribir exige recurring_obligations:update; leer recurring_obligations:read.
# La respuesta de escritura es la de RunAuditedWrite; data.record es la foto de la transacción (con obligation_period).
RSpec.describe "Cromo: pagos a obligaciones y pausas (ASC-14)" do
  include_context "cromo asc14"

  let(:amount) { 800_000 }
  let(:due_day) { 29 }
  let!(:obligation) do
    create(:recurring_obligation, user: user, account: account, name: "Crédito moto", amount: amount, due_day: due_day)
  end

  def apply_payment(txn, period: nil, key: nil, obligation_id: obligation.id)
    body = { transaction_id: txn.id, obligation_id: obligation_id }
    body[:period] = period if period
    cromo_post("obligation_payments", body, key: key)
  end

  def upcoming(days: 15, from: nil)
    query = { days: days }
    query[:from] = from if from
    get "/api/v1/cromo/upcoming_obligations", params: { cromo: query }, headers: headers
    expect(response).to have_http_status(:ok)
    json["data"]
  end

  def flow_row(date, section: "hasta_fin_de_mes")
    get "/api/v1/cash_flow", headers: auth_headers_for(user)
    attrs = json.dig("data", "attributes")
    rows = section == "proyeccion" ? attrs["proyeccion"] : attrs["hasta_fin_de_mes"]["proyeccion"]
    rows.find { |r| r["fecha"] == date }
  end

  context "con vencimiento el día 29 y hoy 20 de diciembre de 2026" do
    before { travel_to Time.zone.local(2026, 12, 20, 12, 0, 0) }

    it "ASC-14 CA1.1: sin pago el vencimiento del 29 aparece en obligaciones próximas y en el flujo de caja" do
      expect(upcoming).to eq([ { "id" => obligation.id, "name" => "Crédito moto", "amount" => 800_000,
                                 "due_date" => "2026-12-29", "period" => "2026-12" } ])
      expect(flow_row("2026-12-29")).to include("obligaciones" => 800_000)
    end

    it "ASC-14 CA1.1: un pago ligado el 18 de diciembre cubre el período 2026-12 (obligaciones próximas y flujo)" do
      apply_payment(payment_txn(date: "2026-12-18"), key: "ap-1")

      expect(response).to have_http_status(:ok)
      expect(json["data"]).to include("changed" => true, "replayed" => false, "record_type" => "Transaction")
      expect(json["data"]["record"]).to include("recurring_obligation_id" => obligation.id, "obligation_period" => "2026-12")
      expect(upcoming).to eq([])
      expect(flow_row("2026-12-29")).to include("obligaciones" => 0)
    end

    it "ASC-14 CA1.1: un pago ya ligado antes (sin período guardado) también cubre el período del ciclo" do
      payment_txn(date: "2026-12-18", recurring_obligation_id: obligation.id)

      expect(upcoming).to eq([])
      expect(flow_row("2026-12-29")).to include("obligaciones" => 0)
    end

    it "ASC-14 CA1.1: ligar el pago con reclasificar_transaccion y recurring_obligation_id también cubre el período" do
      txn = payment_txn(date: "2026-12-18")
      cromo_post("transactions/#{txn.id}/reclassify", { recurring_obligation_id: obligation.id }, key: "rc-1")

      expect(response).to have_http_status(:ok)
      expect(upcoming).to eq([])
    end

    it "ASC-14 CA1.1: el pago de un período no cubre el siguiente (sigue pendiente el de enero)" do
      apply_payment(payment_txn(date: "2026-12-18"))

      expect(upcoming(days: 45).map { |o| o["due_date"] }).to eq([ "2027-01-29" ])
    end
  end

  context "con vencimiento el día 2 y pago anticipado el 15 de diciembre de 2026" do
    let(:due_day) { 2 }

    before { travel_to Time.zone.local(2026, 12, 15, 12, 0, 0) }

    it "ASC-14 CA1.2: sin pago los vencimientos de 2026-12 y 2027-01 están pendientes" do
      expect(upcoming(from: "2026-12-01", days: 45).map { |o| [ o["period"], o["due_date"] ] })
        .to eq([ %w[2026-12 2026-12-02], %w[2027-01 2027-01-02] ])
    end

    it "ASC-14 CA1.2: el pago con period 2027-01 cubre enero y deja diciembre pendiente" do
      apply_payment(payment_txn(date: "2026-12-15"), period: "2027-01", key: "ap-2")

      expect(response).to have_http_status(:ok)
      expect(json["data"]["record"]).to include("obligation_period" => "2027-01")
      expect(upcoming(from: "2026-12-01", days: 45).map { |o| [ o["period"], o["due_date"] ] })
        .to eq([ %w[2026-12 2026-12-02] ])
    end

    it "ASC-14 CA1.2: ni obligaciones próximas ni el flujo cuentan 2027-01 después del pago anticipado" do
      travel_to Time.zone.local(2026, 12, 31, 12, 0, 0)
      create(:income_source, user: user, name: "Fuente sintética", expected_day_from: 28, expected_day_to: 28,
                             expected_amount: 3_000_000)
      apply_payment(payment_txn(date: "2026-12-15"), period: "2027-01")

      expect(upcoming(days: 5)).to eq([])
      expect(flow_row("2027-01-02", section: "proyeccion")).to include("obligaciones" => 0)
    end

    it "ASC-14 CA1.2: el flujo sí cuenta 2027-01 cuando no hay pago anticipado" do
      travel_to Time.zone.local(2026, 12, 31, 12, 0, 0)
      create(:income_source, user: user, name: "Fuente sintética", expected_day_from: 28, expected_day_to: 28,
                             expected_amount: 3_000_000)

      expect(flow_row("2027-01-02", section: "proyeccion")).to include("obligaciones" => 800_000)
    end
  end

  describe "aplicar_pago_a_obligacion (POST /obligation_payments)" do
    before { travel_to Time.zone.local(2026, 12, 20, 12, 0, 0) }

    let(:txn) { payment_txn }

    it "ASC-14 CA1.3: audita quién, cuándo, antes y después" do
      apply_payment(txn, key: "ap-3")

      event = AuditEvent.last
      expect(event).to have_attributes(account_id: account.id, actor: "u_owner", client_id: "claude-chat",
                                       tool: "aplicar_pago_a_obligacion", record_type: "Transaction",
                                       record_id: txn.id.to_s, idempotency_key: "ap-3",
                                       service_account_id: service_account.id)
      expect(event.before["recurring_obligation_id"]).to be_nil
      expect(event.after).to include("recurring_obligation_id" => obligation.id, "obligation_period" => "2026-12")
    end

    it "ASC-14 CA1.3: la misma clave de idempotencia dos veces es un solo efecto" do
      2.times { apply_payment(txn, period: "2027-01", key: "ap-4") }

      expect(json["data"]).to include("replayed" => true)
      expect(AuditEvent.where(tool: "aplicar_pago_a_obligacion").count).to eq(1)
      expect(txn.reload).to have_attributes(recurring_obligation_id: obligation.id, obligation_period: "2027-01")
    end

    it "ASC-14 CA1.3: repetirlo sin clave no cambia nada ni audita otra vez" do
      2.times { apply_payment(txn) }

      expect(json["data"]).to include("changed" => false)
      expect(AuditEvent.where(tool: "aplicar_pago_a_obligacion").count).to eq(1)
    end

    it "ASC-14 CA1.3: un period con formato distinto de YYYY-MM responde 422 y no cambia nada" do
      %w[2027-1 2026-13 dic-2026 2027-01-15].each do |bad|
        apply_payment(txn, period: bad)
        expect(response).to have_http_status(:unprocessable_entity), "period #{bad}"
      end
      expect(txn.reload.recurring_obligation_id).to be_nil
      expect(AuditEvent.count).to eq(0)
    end

    it "ASC-14 CA1.3: desaplicar deja la transacción intacta, sin borrarla, y el período vuelve a pendiente" do
      apply_payment(txn, key: "ap-5")
      expect(upcoming).to eq([])

      cromo_post("obligation_payments/unapply", { transaction_id: txn.id }, key: "un-1")

      expect(response).to have_http_status(:ok)
      expect(Transaction.exists?(txn.id)).to be(true)
      expect(txn.reload).to have_attributes(amount: 100_000, date: "2026-12-18", concept: "Pago",
                                            recurring_obligation_id: nil, obligation_period: nil)
      expect(AuditEvent.last).to have_attributes(tool: "desaplicar_pago_a_obligacion", record_id: txn.id.to_s)
      expect(upcoming.map { |o| o["due_date"] }).to eq([ "2026-12-29" ])
    end

    it "ASC-14 CA1.3: desaplicar es idempotente con la misma clave" do
      apply_payment(txn)
      2.times { cromo_post("obligation_payments/unapply", { transaction_id: txn.id }, key: "un-2") }

      expect(json["data"]).to include("replayed" => true)
      expect(AuditEvent.where(tool: "desaplicar_pago_a_obligacion").count).to eq(1)
    end

    it "ASC-14 CA1.4: una delegación sin scope de escritura recibe 403 y no cambia nada" do
      delegation.update!(scopes: %w[transactions:read recurring_obligations:read])
      apply_payment(txn, key: "ap-6")
      expect(response).to have_http_status(:forbidden)

      cromo_post("obligation_payments/unapply", { transaction_id: txn.id }, key: "un-3")
      expect(response).to have_http_status(:forbidden)
      expect(txn.reload.recurring_obligation_id).to be_nil
      expect(AuditEvent.count).to eq(0)
    end

    it "ASC-14 CA1.4: la transacción de otra cuenta responde 404 y no se toca" do
      foreign = create(:transaction, user: foreign_user, account: foreign_user.default_account, date: "2026-12-18",
                                     year: 2026, month: 12)
      apply_payment(foreign, key: "ap-7")

      expect(response).to have_http_status(:not_found)
      expect(foreign.reload.recurring_obligation_id).to be_nil
      expect(AuditEvent.count).to eq(0)
    end

    it "ASC-14 CA1.4: la obligación de otra cuenta responde 404" do
      other = create(:recurring_obligation, user: foreign_user, account: foreign_user.default_account, name: "Ajena")
      apply_payment(txn, obligation_id: other.id, key: "ap-8")

      expect(response).to have_http_status(:not_found)
      expect(txn.reload.recurring_obligation_id).to be_nil
    end

    it "ASC-14 CA1.4: la cuenta demo no escribe: 403 y sin cambios" do
      demo = Demo::Interactors::ResetDemoAccount.new.call
      owner_id = Account.find(demo[:account_id]).owner_user_id
      Delegation.create!(user_id: owner_id, account_id: demo[:account_id], service_account: service_account,
                         agent_type: agent_type, scopes: scopes, granted_at: Time.current)
      before = Transaction.where(account_id: demo[:account_id]).count
      post "/api/v1/cromo/obligation_payments", params: { cromo: { transaction_id: txn.id, obligation_id: obligation.id } },
                                                headers: headers(key: "demo-ap", account_id: demo[:account_id]), as: :json

      expect(response).to have_http_status(:forbidden)
      expect(Transaction.where(account_id: demo[:account_id]).count).to eq(before)
      expect(AuditEvent.count).to eq(0)
    end
  end

  describe "crear_o_editar_obligacion con omitir_periodos y pausar_hasta (POST /recurring_obligations)" do
    let(:due_day) { 2 }

    before { travel_to Time.zone.local(2026, 12, 20, 12, 0, 0) }

    it "ASC-14 CA3.1: omit_periods deja la obligación activa y no la cuenta en 2027-01, sí en 2027-02" do
      cromo_post("recurring_obligations", { id: obligation.id, omit_periods: [ "2027-01" ] }, key: "om-1")

      expect(response).to have_http_status(:ok)
      expect(json["data"]["record"]).to include("active" => true, "omit_periods" => [ "2027-01" ])
      expect(obligation.reload.active).to be(true)
      expect(AuditEvent.last).to have_attributes(tool: "crear_o_editar_obligacion")
      expect(upcoming(days: 60).map { |o| o["due_date"] }).to eq([ "2027-02-02" ])
    end

    it "ASC-14 CA3.1: el flujo no suma la obligación en un mes omitido" do
      travel_to Time.zone.local(2026, 12, 31, 12, 0, 0)
      create(:income_source, user: user, name: "Fuente sintética", expected_day_from: 28, expected_day_to: 28,
                             expected_amount: 3_000_000)
      cromo_post("recurring_obligations", { id: obligation.id, omit_periods: [ "2027-01" ] })

      expect(flow_row("2027-01-02", section: "proyeccion")).to include("obligaciones" => 0)
    end

    it "ASC-14 CA3.1: pause_until 2027-01-31 no cuenta hasta esa fecha inclusive y vuelve sola en febrero" do
      cromo_post("recurring_obligations", { id: obligation.id, pause_until: "2027-01-31" }, key: "pa-1")

      expect(response).to have_http_status(:ok)
      expect(json["data"]["record"]).to include("active" => true, "pause_until" => "2027-01-31")
      expect(upcoming(days: 60).map { |o| o["due_date"] }).to eq([ "2027-02-02" ])
    end

    it "ASC-14 CA3.1: pause_until es inclusivo: no cuenta ningún vencimiento hasta el 31 de enero, el siguiente es el 28 de febrero" do
      obligation.update!(due_day: 31)
      cromo_post("recurring_obligations", { id: obligation.id, pause_until: "2027-01-31" })

      # 2026-12-31 y 2027-01-31 caen dentro de la pausa (fecha <= pause_until); 2027-03-31 queda fuera de los 90 días.
      expect(upcoming(days: 90).map { |o| o["due_date"] }).to eq([ "2027-02-28" ])
    end

    it "ASC-14 CA3.1: crear con omit_periods lo guarda en la obligación nueva" do
      cromo_post("recurring_obligations", { name: "Arriendo", amount: 2_500_000, due_day: 5, omit_periods: [ "2027-01" ] },
                 key: "om-2")

      expect(response).to have_http_status(:created)
      created = RecurringObligation.find(json["data"]["record_id"])
      expect(created).to have_attributes(active: true, omit_periods: [ "2027-01" ])
    end

    it "ASC-14 CA3.1: omit_periods con formato inválido o pause_until inválido responden 422" do
      cromo_post("recurring_obligations", { id: obligation.id, omit_periods: [ "2027-13" ] })
      expect(response).to have_http_status(:unprocessable_entity)

      cromo_post("recurring_obligations", { id: obligation.id, pause_until: "no-es-fecha" })
      expect(response).to have_http_status(:unprocessable_entity)
      expect(AuditEvent.count).to eq(0)
    end

    it "ASC-14 CA3.1: la misma clave de idempotencia aplica la pausa una sola vez" do
      2.times { cromo_post("recurring_obligations", { id: obligation.id, omit_periods: [ "2027-01" ] }, key: "om-3") }

      expect(json["data"]).to include("replayed" => true)
      expect(AuditEvent.where(tool: "crear_o_editar_obligacion").count).to eq(1)
    end
  end
end
