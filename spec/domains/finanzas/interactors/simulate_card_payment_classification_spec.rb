require "rails_helper"

# ASC-10 (criterio adicional): el clasificador de pagos de tarjeta en simulación, sin escribir, separa los abonos
# sueltos del pago del corte y no deja ninguno como gasto. Reporta solo conteos por patrón.
# Datos sintéticos con la forma de los movimientos de la 7248 del 24 oct al 25 nov de 2026 (la corrida real sobre
# datos de Daniel es posterior al merge).
#
# Contrato: Finanzas::Interactors::SimulateCardPaymentClassification#call(account_id:, payments:)
#   payments: [{ date: "YYYY-MM-DD", amount: Integer, client_key: String }] (en orden cronológico)
#   devuelve { simulated: true, counts: { abono_suelto: n, pago_corte: n, por_revisar: n, gasto: 0 } } y nada más:
#   ni montos, ni conceptos, ni ids. No escribe nada y no aplica la fecha de corte de saldos (9 dic) porque solo simula.
RSpec.describe Finanzas::Interactors::SimulateCardPaymentClassification do
  subject(:interactor) { described_class.new }

  let(:user) { create(:user, :confirmed) }
  let(:account) { user.default_account }

  let!(:debt) { create(:debt, user: user, name: "iPhone sintético", current_balance: 3_000_000, monthly_payment: 300_000, interest_rate: 0) }
  let!(:card) { create_card_7248(account, installment_debt_ids: [ debt.id ]) }

  let(:payments) do
    [
      { date: "2026-10-28", amount: 110_000, client_key: "sim:1" },
      { date: "2026-11-04", amount: 80_000, client_key: "sim:2" },
      { date: "2026-11-11", amount: 70_000, client_key: "sim:3" },
      { date: "2026-11-14", amount: 55_555, client_key: "sim:4" },
      { date: "2026-11-25", amount: 617_000, client_key: "sim:5" } # 305.000 de compras + 300.000 de cuota + 12.000 de intereses
    ]
  end

  before do
    seed_principal_month(user)
    principal_for(account)
    card_purchase!(user, card, date: "2026-10-27", amount: 110_000)
    card_purchase!(user, card, date: "2026-11-03", amount: 45_000)
    card_purchase!(user, card, date: "2026-11-03", amount: 35_000)
    card_purchase!(user, card, date: "2026-11-10", amount: 70_000)
    card_purchase!(user, card, date: "2026-11-18", amount: 210_000)
    card_purchase!(user, card, date: "2026-11-20", amount: 95_000)
  end

  def write_counts = [ Transaction.count, AccountTransfer.count, BalanceAdjustment.count, Debt.pluck(:id, :current_balance) ]

  it "ASC-10 simulación: separa los abonos sueltos del pago del corte del 25 nov y ninguno queda como gasto" do
    result = interactor.call(account_id: account.id, payments: payments)

    expect(result[:simulated]).to be(true)
    expect(result[:counts]).to eq(abono_suelto: 3, pago_corte: 1, por_revisar: 1, gasto: 0)
  end

  it "ASC-10 simulación: no escribe nada (transacciones, traslados, ajustes ni deudas) y los saldos quedan iguales" do
    before_balances = native_balances_for(account).transform_values(&:to_d)

    expect { interactor.call(account_id: account.id, payments: payments) }.not_to change { write_counts }

    expect(native_balances_for(account).transform_values(&:to_d)).to eq(before_balances)
  end

  it "ASC-10 simulación: reporta solo conteos, sin montos, conceptos ni ids" do
    result = interactor.call(account_id: account.id, payments: payments)

    expect(result.keys).to match_array(%i[simulated counts])
    expect(result[:counts].values).to all(be_a(Integer))
    serialized = result.to_json
    %w[617000 110000 80000 55555 sim: Compra].each { |leak| expect(serialized).not_to include(leak) }
  end
end
