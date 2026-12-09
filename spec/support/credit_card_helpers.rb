# ASC-8: ayudas para las pruebas de tarjeta de crédito como pasivo. Todos los montos son sintéticos.
#
# Contrato de la cuenta de pasivo de una tarjeta (metadata de la FinancialAccount):
#   "card_last4"           => terminación de 4 dígitos que trae el correo
#   "debit_day"            => día del débito automático (25 o 26)
#   "installment_debt_ids" => deudas a cuotas ligadas a la tarjeta (su monthly_payment es la cuota)
# Los saldos de pasivos se leen como deuda positiva.
module CreditCardHelpers
  # ASC-10: las tres fechas de la tarjeta (metadata "card_cut_day", "card_payment_due_day", "card_usual_pay_day")
  # sustituyen al día de débito. Solo se escriben cuando la prueba las pide; debit_day se conserva (aditivo).
  def create_card(account, last4:, name:, debit_day: 25, installment_debt_ids: [], opening: 0,
                  cut_day: nil, payment_due_day: nil, usual_pay_day: nil)
    metadata = { "card_last4" => last4, "debit_day" => debit_day, "installment_debt_ids" => installment_debt_ids }
    metadata["card_cut_day"] = cut_day if cut_day
    metadata["card_payment_due_day"] = payment_due_day if payment_due_day
    metadata["card_usual_pay_day"] = usual_pay_day if usual_pay_day
    card = FinancialAccount.create!(
      account_id: account.id, name: name, currency: "COP", kind: "liability", institution: "Banco Sintético",
      metadata: metadata
    )
    if opening.positive?
      BalanceAdjustment.create!(account: account, financial_account_id: card.id, date: Date.new(2026, 12, 9),
                                amount: opening, description: "Saldo inicial #{name}")
    end
    card
  end

  # ASC-10: tarjeta con las fechas reales de la 7248 (corte 24, límite de pago 10, suele pagar el 24).
  def create_card_7248(account, **opts)
    create_card(account, last4: "7248", name: "LifeMiles gastos", cut_day: 24, payment_due_day: 10, usual_pay_day: 24, **opts)
  end

  # Compra sintética con tarjeta: sube el pasivo de la tarjeta y no toca Principal.
  def card_purchase!(user, card, date:, amount:, concept: "Compra sintética")
    y, m, = date.split("-").map(&:to_i)
    create(:transaction, user: user, date: date, year: y, month: m, amount: amount, concept: "#{concept} #{date} #{amount}",
                         payment_source: "credit_card", status: "confirmed", financial_account_id: card.id,
                         product: "TC #{card.metadata['card_last4']}")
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
