require "rails_helper"

# ASC-10: medio de pago por obligación recurrente. Columnas nuevas en recurring_obligations:
#   payment_method ("cash" | "card", por defecto "cash"), payment_card_id (financial_account de la tarjeta, nil en cash),
#   payment_method_needs_review (boolean, por defecto false).
# El valor inicial se propone mirando con qué se pagaron las últimas 3 veces (transacciones ligadas a la obligación):
#   las 3 con tarjeta de la misma tarjeta -> card; las 3 en pesos -> cash; mezcla o menos de 3 -> needs_review (queda en cash).
# Contrato: Finanzas::Interactors::ProposeObligationPaymentMethods#call(account_id:) devuelve { card: n, cash: n, needs_review: n }.
# PATCH /api/v1/recurring_obligations/:id acepta payment_method y payment_card_id (y los devuelve).
RSpec.describe Finanzas::Interactors::ProposeObligationPaymentMethods do
  subject(:interactor) { described_class.new }

  let(:user) { create(:user, :confirmed) }
  let(:account) { user.default_account }
  let!(:card) { create_card_7248(account) }

  def obligation(name) = create(:recurring_obligation, user: user, account: account, name: name, amount: 100_000, due_day: 12)

  def paid(obligation, dates, via:)
    dates.each do |date|
      y, m, = date.split("-").map(&:to_i)
      attrs = { user: user, date: date, year: y, month: m, amount: 100_000, concept: "#{obligation.name} #{date}",
                recurring_obligation_id: obligation.id, status: "confirmed" }
      attrs.merge!(via == :card ? { payment_source: "credit_card", financial_account_id: card.id } : { payment_source: "debit" })
      create(:transaction, **attrs)
    end
  end

  it "ASC-10: tres pagos seguidos con la tarjeta proponen card con esa tarjeta, sin revisión" do
    streaming = obligation("Streaming sintético")
    paid(streaming, %w[2026-09-12 2026-10-12 2026-11-12], via: :card)

    result = interactor.call(account_id: account.id)

    expect(streaming.reload).to have_attributes(payment_method: "card", payment_card_id: card.id, payment_method_needs_review: false)
    expect(result).to include(card: 1)
  end

  it "ASC-10: tres pagos en pesos proponen cash, sin revisión" do
    gym = obligation("Gimnasio sintético")
    paid(gym, %w[2026-09-12 2026-10-12 2026-11-12], via: :debit)

    interactor.call(account_id: account.id)

    expect(gym.reload).to have_attributes(payment_method: "cash", payment_card_id: nil, payment_method_needs_review: false)
  end

  it "ASC-10: pagos mezclados o sin historial quedan en cash y por revisar" do
    mixed = obligation("Mixta sintética")
    paid(mixed, %w[2026-09-12 2026-10-12], via: :card)
    paid(mixed, %w[2026-11-12], via: :debit)
    nueva = obligation("Nueva sintética")

    result = interactor.call(account_id: account.id)

    expect(mixed.reload).to have_attributes(payment_method: "cash", payment_card_id: nil, payment_method_needs_review: true)
    expect(nueva.reload).to have_attributes(payment_method: "cash", payment_method_needs_review: true)
    expect(result).to include(needs_review: 2)
  end

  it "ASC-10: no cambia una obligación cuyo medio de pago ya revisó Daniel" do
    streaming = obligation("Streaming sintético")
    streaming.update!(payment_method: "cash", payment_method_needs_review: false)
    paid(streaming, %w[2026-09-12 2026-10-12 2026-11-12], via: :card)

    interactor.call(account_id: account.id)

    expect(streaming.reload).to have_attributes(payment_method: "cash")
  end

  describe "PATCH /api/v1/recurring_obligations/:id", type: :request do
    let(:headers) { auth_headers_for(user) }

    it "ASC-10: guarda payment_method y payment_card_id y los devuelve" do
      streaming = obligation("Streaming sintético")

      patch "/api/v1/recurring_obligations/#{streaming.id}", params: { payment_method: "card", payment_card_id: card.id }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)["data"]).to include("payment_method" => "card", "payment_card_id" => card.id,
                                                            "payment_method_needs_review" => false)
    end

    it "ASC-10: rechaza card sin tarjeta y métodos desconocidos" do
      streaming = obligation("Streaming sintético")

      patch "/api/v1/recurring_obligations/#{streaming.id}", params: { payment_method: "card" }, headers: headers
      expect(response).to have_http_status(:unprocessable_entity)

      patch "/api/v1/recurring_obligations/#{streaming.id}", params: { payment_method: "cheque" }, headers: headers
      expect(response).to have_http_status(:unprocessable_entity)
    end
  end
end
