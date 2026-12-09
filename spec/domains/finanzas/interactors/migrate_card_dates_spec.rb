require "rails_helper"

# ASC-10 CA6 (migración): "debit_day" se convierte en "card_usual_pay_day" y se cargan las fechas dadas por Daniel.
# Aditiva e idempotente: debit_day se conserva (compatibilidad un ciclo), no se tocan saldos, ni transacciones.
#
# Contrato: Finanzas::Interactors::MigrateCardDates#call(account_id:) devuelve { migrated: n, seeded: n }.
#   7248: corte 24, límite de pago 10, suele pagar el 24 (dato de Daniel).
#   1322: corte 25, límite de pago 8, suele pagar el 25 (SUPUESTO del cerebro: se marca card_dates_assumed = true).
#   Una tarjeta con otra terminación solo migra debit_day -> card_usual_pay_day y no inventa corte ni límite.
RSpec.describe Finanzas::Interactors::MigrateCardDates do
  subject(:interactor) { described_class.new }

  let(:user) { create(:user, :confirmed) }
  let(:account) { user.default_account }

  let!(:card_7248) { create_card(account, last4: "7248", name: "LifeMiles gastos", debit_day: 25, opening: 1_200_000) }
  let!(:card_1322) { create_card(account, last4: "1322", name: "Suscripciones", debit_day: 26, opening: 300_000) }
  let!(:card_other) { create_card(account, last4: "9999", name: "Otra", debit_day: 15, opening: 100_000) }

  before { seed_principal_month(user) }

  it "ASC-10 CA6: mueve debit_day a card_usual_pay_day y carga corte y límite de la 7248 sin marcarla como supuesto" do
    interactor.call(account_id: account.id)

    expect(card_7248.reload.metadata).to include("card_cut_day" => 24, "card_payment_due_day" => 10, "card_usual_pay_day" => 24)
    expect(card_7248.metadata["card_dates_assumed"]).to be_falsey
  end

  it "ASC-10 CA6: carga la 1322 con corte 25, límite 8 y paga el 25, marcada como supuesto" do
    interactor.call(account_id: account.id)

    expect(card_1322.reload.metadata).to include("card_cut_day" => 25, "card_payment_due_day" => 8, "card_usual_pay_day" => 25,
                                                 "card_dates_assumed" => true)
  end

  it "ASC-10 CA6: una tarjeta desconocida solo migra debit_day y no inventa corte ni límite" do
    interactor.call(account_id: account.id)

    metadata = card_other.reload.metadata
    expect(metadata["card_usual_pay_day"]).to eq(15)
    expect(metadata).not_to include("card_cut_day", "card_payment_due_day")
  end

  it "ASC-10 CA6: es aditiva e idempotente: conserva debit_day, no cambia saldos ni transacciones y repetir no cambia nada" do
    balances = native_balances_for(account).transform_values(&:to_d)
    transactions = Transaction.where(account_id: account.id).order(:id).pluck(:id, :amount, :date, :concept)

    interactor.call(account_id: account.id)
    snapshot = FinancialAccount.order(:id).pluck(:id, :metadata)
    expect { interactor.call(account_id: account.id) }.not_to change { FinancialAccount.order(:id).pluck(:id, :metadata) }

    expect(snapshot.map { |_, m| m["debit_day"] }).to include(25, 26, 15)
    expect(native_balances_for(account).transform_values(&:to_d)).to eq(balances)
    expect(Transaction.where(account_id: account.id).order(:id).pluck(:id, :amount, :date, :concept)).to eq(transactions)
  end

  it "ASC-10 CA6: no pisa fechas que Daniel ya editó" do
    card_7248.update!(metadata: card_7248.metadata.merge("card_cut_day" => 23, "card_usual_pay_day" => 26))

    interactor.call(account_id: account.id)

    expect(card_7248.reload.metadata).to include("card_cut_day" => 23, "card_usual_pay_day" => 26)
  end
end
