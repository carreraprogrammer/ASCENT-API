require "rails_helper"

# ASC-14 Parte 3: crear_o_editar_fuente_de_ingreso y el ingreso del período que ya entró.
# Contrato fijado por estas pruebas (bajo /api/v1/cromo, service account, parámetros dentro de `cromo`):
#   POST /income_sources   id? (sin id edita la fuente con el mismo nombre sin distinguir mayúsculas, o la crea),
#                          name, amount (expected_amount), currency (COP/USD...), cadence (monthly, biweekly, weekly,
#                          irregular), expected_day_from, expected_day_to, payment_days? ([7, 22]: una agenda por día,
#                          con el monto repartido en partes iguales), day_of_week?, classification (base, variable,
#                          seasonal, one_time), active.
# Scope de escritura: income_sources:update. Auditoría: record_type "IncomeSource", herramienta
# "crear_o_editar_fuente_de_ingreso". data.record es la foto de la fuente. Valores inválidos: 422.
RSpec.describe "Cromo: fuentes de ingreso (ASC-14)" do
  include_context "cromo asc14"

  let(:body) do
    { name: "Sueldo", amount: 3_000_000, currency: "COP", cadence: "monthly", expected_day_from: 28,
      expected_day_to: 28, classification: "base", active: true }
  end

  describe "crear_o_editar_fuente_de_ingreso" do
    it "ASC-14 CA3.2: crea la fuente con sus valores, auditada" do
      cromo_post("income_sources", body, key: "is-1")

      expect(response).to have_http_status(:created)
      source = IncomeSource.find(json["data"]["record_id"])
      expect(source).to have_attributes(name: "Sueldo", expected_amount: 3_000_000, currency: "COP", cadence: "monthly",
                                        expected_day_from: 28, expected_day_to: 28, classification: "base", active: true,
                                        account_id: account.id)
      expect(AuditEvent.last).to have_attributes(tool: "crear_o_editar_fuente_de_ingreso", record_type: "IncomeSource",
                                                 record_id: source.id.to_s, actor: "u_owner", idempotency_key: "is-1",
                                                 service_account_id: service_account.id)
      expect(AuditEvent.last.before).to be_nil
    end

    it "ASC-14 CA3.2: edita por id y audita antes y después" do
      source = create(:income_source, user: user, account: account, name: "Sueldo", expected_amount: 3_000_000)
      cromo_post("income_sources", { id: source.id, amount: 3_200_000, active: false }, key: "is-2")

      expect(response).to have_http_status(:ok)
      expect(source.reload).to have_attributes(expected_amount: 3_200_000, active: false)
      expect(AuditEvent.last.before).to include("expected_amount" => 3_000_000, "active" => true)
      expect(AuditEvent.last.after).to include("expected_amount" => 3_200_000, "active" => false)
    end

    it "ASC-14 CA3.2: sin id edita la fuente del mismo nombre en vez de duplicarla" do
      create(:income_source, user: user, account: account, name: "Sueldo", expected_amount: 3_000_000)
      cromo_post("income_sources", body.merge(name: "sueldo", amount: 3_100_000))

      expect(IncomeSource.where(account_id: account.id).count).to eq(1)
      expect(IncomeSource.last.expected_amount).to eq(3_100_000)
    end

    it "ASC-14 CA3.2: la misma clave de idempotencia dos veces crea una sola fuente y un solo evento" do
      2.times { cromo_post("income_sources", body, key: "is-3") }

      expect(json["data"]).to include("replayed" => true)
      expect(IncomeSource.where(account_id: account.id).count).to eq(1)
      expect(AuditEvent.where(tool: "crear_o_editar_fuente_de_ingreso").count).to eq(1)
    end

    it "ASC-14 CA3.2: una fuente quincenal con payment_days 7 y 22 queda con dos agendas de 1.500.000" do
      cromo_post("income_sources", body.merge(name: "Quincena", cadence: "biweekly", expected_day_from: 7,
                                              expected_day_to: 22, payment_days: [ 7, 22 ]))

      source = IncomeSource.find(json["data"]["record_id"])
      expect(source.schedules.order(:ordinal).map { |s| [ s.expected_day_to, s.expected_amount ] })
        .to eq([ [ 7, 1_500_000 ], [ 22, 1_500_000 ] ])
      expect(source.expected_amount).to eq(3_000_000)
    end

    it "ASC-14 CA3.2: una cadencia desconocida responde 422 y no crea nada" do
      cromo_post("income_sources", body.merge(cadence: "quincenal-rara"))

      expect(response).to have_http_status(:unprocessable_entity)
      expect(IncomeSource.where(account_id: account.id).count).to eq(0)
      expect(AuditEvent.count).to eq(0)
    end

    it "ASC-14 CA3.2: una clasificación o un monto inválidos responden 422" do
      cromo_post("income_sources", body.merge(classification: "inventada"))
      expect(response).to have_http_status(:unprocessable_entity)

      cromo_post("income_sources", body.merge(amount: 0))
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "ASC-14 CA3.2: una delegación sin income_sources:update recibe 403" do
      delegation.update!(scopes: %w[income_sources:read transactions:read])
      cromo_post("income_sources", body, key: "is-4")

      expect(response).to have_http_status(:forbidden)
      expect(IncomeSource.where(account_id: account.id).count).to eq(0)
      expect(AuditEvent.count).to eq(0)
    end

    it "ASC-14 CA3.2: la fuente de otra cuenta responde 404 y no se edita" do
      foreign = create(:income_source, user: foreign_user, account: foreign_user.default_account, name: "Ajena",
                                       expected_amount: 1_000_000)
      cromo_post("income_sources", { id: foreign.id, amount: 9_000_000 }, key: "is-5")

      expect(response).to have_http_status(:not_found)
      expect(foreign.reload.expected_amount).to eq(1_000_000)
    end

    it "ASC-14 CA3.2: la cuenta demo no escribe: 403 y sin cambios" do
      demo = Demo::Interactors::ResetDemoAccount.new.call
      owner_id = Account.find(demo[:account_id]).owner_user_id
      Delegation.create!(user_id: owner_id, account_id: demo[:account_id], service_account: service_account,
                         agent_type: agent_type, scopes: scopes, granted_at: Time.current)
      before = IncomeSource.where(account_id: demo[:account_id]).count
      post "/api/v1/cromo/income_sources", params: { cromo: body },
                                           headers: headers(key: "demo-is", account_id: demo[:account_id]), as: :json

      expect(response).to have_http_status(:forbidden)
      expect(IncomeSource.where(account_id: demo[:account_id]).count).to eq(before)
      expect(AuditEvent.count).to eq(0)
    end
  end

  describe "ingreso del período que ya entró no se proyecta otra vez" do
    let!(:source) do
      create(:income_source, user: user, account: account, name: "Quincena", cadence: "biweekly", expected_day_from: 5,
                             expected_day_to: 22, expected_amount: 3_000_000).tap do |s|
        create(:income_source_schedule, income_source: s, ordinal: 1, expected_day_from: 5, expected_day_to: 7,
                                        expected_amount: 1_500_000)
        create(:income_source_schedule, income_source: s, ordinal: 2, expected_day_from: 20, expected_day_to: 22,
                                        expected_amount: 1_500_000)
      end
    end

    def received(date, **attrs)
      create(:transaction, { user: user, account: account, date: date, year: 2026, month: 12, concept: "Quincena",
                             transaction_type: "income", amount: 1_500_000, income_source_id: source.id }.merge(attrs))
    end

    def flow
      get "/api/v1/cash_flow", headers: auth_headers_for(user)
      json.dig("data", "attributes")
    end

    def row(rows, date) = rows.find { |r| r["fecha"] == date }

    before { travel_to Time.zone.local(2026, 12, 19, 12, 0, 0) }

    it "ASC-14 CA3.3: sin el ingreso del 18 de diciembre, la quincena se proyecta el 22" do
      received("2026-12-07")

      attrs = flow
      expect(row(attrs["proyeccion"], "2026-12-22")).to include("ingresos" => 1_500_000)
      expect(attrs["proximo_ingreso"]).to include("fecha" => "2026-12-22")
    end

    it "ASC-14 CA3.3: con ingreso real el 18 (ventana esperada el 22) el flujo no lo proyecta otra vez" do
      received("2026-12-07")
      received("2026-12-18")

      attrs = flow
      expect(row(attrs["hasta_fin_de_mes"]["proyeccion"], "2026-12-22")).to include("ingresos" => 0)
      expect(attrs["proximo_ingreso"]).to include("fecha" => "2027-01-07")
    end

    it "ASC-14 CA3.3: la quincena siguiente sí se proyecta" do
      received("2026-12-07")
      received("2026-12-18")

      attrs = flow
      expect(attrs["proyeccion"].last).to include("fecha" => "2027-01-07", "ingresos" => 1_500_000)
    end

    it "ASC-14 CA3.3: un ingreso de otra fuente el 18 no cancela la quincena del 22" do
      received("2026-12-07")
      other = create(:income_source, user: user, account: account, name: "Otra", expected_amount: 500_000)
      received("2026-12-18", income_source_id: other.id)

      expect(row(flow["proyeccion"], "2026-12-22")).to include("ingresos" => 1_500_000)
    end
  end
end
