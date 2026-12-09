require "rails_helper"

# ASC-10 CA6: las fechas de cada tarjeta se ven y se editan, y la API las devuelve.
# GET /api/v1/financial_accounts: cada tarjeta (pasivo con terminación) trae
#   terminacion (String, metadata card_last4), dia_corte (card_cut_day), dia_limite_pago (card_payment_due_day),
#   dia_habitual_pago (card_usual_pay_day) y fechas_supuestas (Boolean, metadata card_dates_assumed).
# PATCH /api/v1/financial_accounts/:id acepta esos cuatro campos (días 1..31, terminación de 4 dígitos); fuera de rango, 422.
# Las cuentas que no son tarjeta devuelven esos campos en nil.
RSpec.describe "Financial accounts: fechas de la tarjeta (ASC-10)" do
  let(:user) { create(:user, :confirmed) }
  let(:headers) { auth_headers_for(user) }
  let(:account) { user.default_account }

  before do
    stub_trm(rate: 3476, valid_from: Date.current - 1, valid_to: Date.current + 1)
    principal_for(account)
  end

  def json = JSON.parse(response.body)

  def row_named(name) = json["data"].find { |r| r["attributes"]["name"] == name }

  it "ASC-10 CA6: GET devuelve terminación y las tres fechas de cada tarjeta" do
    create_card_7248(account)
    create_card(account, last4: "1322", name: "Suscripciones", cut_day: 25, payment_due_day: 8, usual_pay_day: 25)

    get "/api/v1/financial_accounts", headers: headers

    expect(response).to have_http_status(:ok)
    expect(row_named("LifeMiles gastos")["attributes"]).to include("terminacion" => "7248", "dia_corte" => 24, "dia_limite_pago" => 10,
                                                                    "dia_habitual_pago" => 24)
    expect(row_named("Suscripciones")["attributes"]).to include("terminacion" => "1322", "dia_corte" => 25, "dia_limite_pago" => 8,
                                                                 "dia_habitual_pago" => 25)
  end

  it "ASC-10 CA6: una cuenta que no es tarjeta devuelve esos campos en nil" do
    get "/api/v1/financial_accounts", headers: headers

    expect(row_named("Principal")["attributes"]).to include("terminacion" => nil, "dia_corte" => nil, "dia_limite_pago" => nil,
                                                            "dia_habitual_pago" => nil)
  end

  it "ASC-10 CA6: marca como supuestas las fechas cargadas sin verificar" do
    card = create_card(account, last4: "1322", name: "Suscripciones", cut_day: 25, payment_due_day: 8, usual_pay_day: 25)
    card.update!(metadata: card.metadata.merge("card_dates_assumed" => true))

    get "/api/v1/financial_accounts", headers: headers

    expect(row_named("Suscripciones")["attributes"]["fechas_supuestas"]).to be(true)
  end

  describe "PATCH" do
    let!(:card) { create_card_7248(account) }

    it "ASC-10 CA6: edita las tres fechas y la terminación y lo guarda en la configuración de la tarjeta" do
      patch "/api/v1/financial_accounts/#{card.id}",
            params: { terminacion: "7249", dia_corte: 23, dia_limite_pago: 9, dia_habitual_pago: 25 }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(json["data"]["attributes"]).to include("terminacion" => "7249", "dia_corte" => 23, "dia_limite_pago" => 9,
                                                     "dia_habitual_pago" => 25)
      expect(card.reload.metadata).to include("card_last4" => "7249", "card_cut_day" => 23, "card_payment_due_day" => 9,
                                              "card_usual_pay_day" => 25)
    end

    it "ASC-10 CA6: editar una fecha deja el resto y marca que ya no es un supuesto" do
      card.update!(metadata: card.metadata.merge("card_dates_assumed" => true))

      patch "/api/v1/financial_accounts/#{card.id}", params: { dia_habitual_pago: 25 }, headers: headers

      expect(json["data"]["attributes"]).to include("dia_corte" => 24, "dia_limite_pago" => 10, "dia_habitual_pago" => 25,
                                                     "fechas_supuestas" => false)
    end

    context "con la 1322 y sus fechas supuestas" do
      let!(:card_1322) do
        c = create_card(account, last4: "1322", name: "Suscripciones", cut_day: 25, payment_due_day: 8, usual_pay_day: 25)
        c.update!(metadata: c.metadata.merge("card_dates_assumed" => true))
        c
      end

      it "ASC-10 CA6: editar solo el nombre y reenviar las mismas tres fechas conserva fechas_supuestas en true" do
        patch "/api/v1/financial_accounts/#{card_1322.id}",
              params: { name: "Suscripciones web", dia_corte: 25, dia_limite_pago: 8, dia_habitual_pago: 25 }, headers: headers

        expect(response).to have_http_status(:ok)
        expect(json["data"]["attributes"]).to include("name" => "Suscripciones web", "dia_corte" => 25, "dia_limite_pago" => 8,
                                                       "dia_habitual_pago" => 25, "fechas_supuestas" => true)
        expect(card_1322.reload.metadata["card_dates_assumed"]).to be(true)
      end

      it "ASC-10 CA6: editar solo el nombre sin enviar fechas conserva fechas_supuestas en true" do
        patch "/api/v1/financial_accounts/#{card_1322.id}", params: { name: "Suscripciones web" }, headers: headers

        expect(json["data"]["attributes"]).to include("fechas_supuestas" => true)
      end

      it "ASC-10 CA6: cambiar una sola fecha (aunque se reenvíen las otras) apaga fechas_supuestas" do
        patch "/api/v1/financial_accounts/#{card_1322.id}",
              params: { dia_corte: 25, dia_limite_pago: 8, dia_habitual_pago: 7 }, headers: headers

        expect(json["data"]["attributes"]).to include("dia_habitual_pago" => 7, "fechas_supuestas" => false)
        expect(card_1322.reload.metadata["card_dates_assumed"]).to be(false)
      end
    end

    it "ASC-10 CA6: POST de una tarjeta respeta terminación y las tres fechas enviadas al crear" do
      post "/api/v1/financial_accounts",
           params: { name: "Tarjeta nueva", kind: "liability", currency: "COP", terminacion: "5555", dia_corte: 12,
                     dia_limite_pago: 28, dia_habitual_pago: 27 }, headers: headers

      expect(response).to have_http_status(:created)
      expect(json["data"]["attributes"]).to include("terminacion" => "5555", "dia_corte" => 12, "dia_limite_pago" => 28,
                                                     "dia_habitual_pago" => 27)
      created = FinancialAccount.find(json["data"]["id"])
      expect(created.metadata).to include("card_last4" => "5555", "card_cut_day" => 12, "card_payment_due_day" => 28,
                                          "card_usual_pay_day" => 27)
    end

    it "ASC-10 CA6: rechaza días fuera de 1..31 y terminaciones que no son de 4 dígitos" do
      patch "/api/v1/financial_accounts/#{card.id}", params: { dia_corte: 32 }, headers: headers
      expect(response).to have_http_status(:unprocessable_entity)

      patch "/api/v1/financial_accounts/#{card.id}", params: { terminacion: "72" }, headers: headers
      expect(response).to have_http_status(:unprocessable_entity)
      expect(card.reload.metadata).to include("card_cut_day" => 24, "card_last4" => "7248")
    end

    it "ASC-10 CA6: rechaza fechas de tarjeta en una cuenta que no es tarjeta" do
      principal = principal_for(account)

      patch "/api/v1/financial_accounts/#{principal.id}", params: { dia_corte: 24 }, headers: headers

      expect(response).to have_http_status(:unprocessable_entity)
    end
  end
end
