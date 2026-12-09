# ASC-8: ayudas para las pruebas de tarjeta de crédito como pasivo. Todos los montos son sintéticos.
#
# Contrato de la cuenta de pasivo de una tarjeta (metadata de la FinancialAccount):
#   "card_last4"           => terminación de 4 dígitos que trae el correo
#   "debit_day"            => día del débito automático (25 o 26)
#   "installment_debt_ids" => deudas a cuotas ligadas a la tarjeta (su monthly_payment es la cuota)
# Los saldos de pasivos se leen como deuda positiva.
module CreditCardHelpers
  def create_card(account, last4:, name:, debit_day: 25, installment_debt_ids: [], opening: 0)
    card = FinancialAccount.create!(
      account_id: account.id, name: name, currency: "COP", kind: "liability", institution: "Banco Sintético",
      metadata: { "card_last4" => last4, "debit_day" => debit_day, "installment_debt_ids" => installment_debt_ids }
    )
    if opening.positive?
      BalanceAdjustment.create!(account: account, financial_account_id: card.id, date: Date.new(2026, 12, 9),
                                amount: opening, description: "Saldo inicial #{name}")
    end
    card
  end

  def principal_for(account)
    id = Finanzas::Repositories::FinancialAccountRepository.new.ensure_default!(account_id: account.id)[:id]
    FinancialAccount.find(id)
  end

  # { financial_account_id => BigDecimal } con la misma lectura de saldos que usa el panel.
  def native_balances_for(account)
    Finanzas::Repositories::FinancialAccountRepository.new.native_balances(account_id: account.id)
  end

  # Diciembre con ingreso y gasto en COP: la Principal queda en 2.500.000.
  def seed_principal_month(user)
    create(:transaction, user: user, month: 12, year: 2026, date: "2026-12-02", transaction_type: "income", amount: 3_000_000)
    create(:transaction, user: user, month: 12, year: 2026, date: "2026-12-02", amount: 500_000)
  end
end

RSpec.configure do |config|
  config.include CreditCardHelpers
end
