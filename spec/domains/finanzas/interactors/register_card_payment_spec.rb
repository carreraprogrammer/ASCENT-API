require "rails_helper"

# ASC-8: "Descuento Pago Tarjeta de Credito" es un traslado de Principal al pasivo de la tarjeta, nunca un gasto.
# El correo no dice a cuál tarjeta va: se decide por monto contra saldos y fecha contra el día de débito.
# Una única candidata clara se aplica; empate o ninguna candidata deja el movimiento por revisar sin mover saldos.
#
# Contrato: Finanzas::Interactors::RegisterCardPayment#call(user_id:, account_id:, amount:, date:, concept:, client_key:)
# devuelve { status: "applied" | "needs_review", card_financial_account_id:, transaction_id: (solo por revisar) }.
RSpec.describe Finanzas::Interactors::RegisterCardPayment do
  subject(:interactor) { described_class.new }

  let(:user) { create(:user, :confirmed) }
  let(:account) { user.default_account }
  let(:concept) { "Descuento Pago Tarjeta de Credito" }

  before do
    seed_principal_month(user)
    @principal = principal_for(account)
  end

  def pay(amount:, date: "2026-12-25", key: "gmail:pago-1")
    interactor.call(user_id: user.id, account_id: account.id, amount: amount, date: date, concept: concept, client_key: key)
  end

  def balances = native_balances_for(account)

  def expenses_count = Transaction.where(account_id: account.id, transaction_type: "expense").count

  context "con una sola tarjeta y una deuda a cuotas que no está ligada a ella" do
    let!(:debt) { create(:debt, user: user, name: "iPhone sintético", current_balance: 3_000_000, monthly_payment: 300_000, interest_rate: 0) }
    let!(:card) { create_card(account, last4: "7248", name: "LifeMiles gastos", opening: 1_200_000) }

    it "ASC-8 CA2: el pago baja Principal y el pasivo por el mismo monto y se registra como traslado" do
      result = nil
      expect { result = pay(amount: 1_200_000) }.to change(AccountTransfer, :count).by(1)

      expect(result[:status]).to eq("applied")
      expect(result[:card_financial_account_id]).to eq(card.id)
      transfer = AccountTransfer.last
      expect(transfer).to have_attributes(from_financial_account_id: @principal.id, to_financial_account_id: card.id,
                                          from_amount: 1_200_000, to_amount: 1_200_000, fee_amount_cop: 0)
      expect(balances[@principal.id]).to eq(1_300_000)
      expect(balances[card.id]).to eq(0)
    end

    it "ASC-8 CA2: el pago no aparece como gasto ni cambia el total de gastos del mes" do
      expect { pay(amount: 1_200_000) }.not_to change { expenses_count }

      month_expenses = Transaction.where(account_id: account.id, transaction_type: "expense", status: "confirmed", month: 12, year: 2026).sum(:amount)
      expect(month_expenses).to eq(500_000)
    end

    it "ASC-8 CA2: es idempotente por client_key" do
      pay(amount: 1_200_000, key: "gmail:pago-x")

      expect { pay(amount: 1_200_000, key: "gmail:pago-x") }.not_to change(AccountTransfer, :count)
      expect(balances[@principal.id]).to eq(1_300_000)
    end

    it "ASC-8 cuota: si la tarjeta no tiene deudas ligadas, todo el débito va al pasivo y la deuda no se toca" do
      pay(amount: 1_200_000)

      expect(AccountTransfer.last.to_amount).to eq(1_200_000)
      expect(debt.reload.current_balance).to eq(3_000_000)
    end
  end

  context "con la deuda a cuotas ligada a la tarjeta (metadata installment_debt_ids)" do
    let!(:debt) { create(:debt, user: user, name: "iPhone sintético", current_balance: 3_000_000, monthly_payment: 300_000, interest_rate: 0) }
    let!(:card) { create_card(account, last4: "7248", name: "LifeMiles gastos", opening: 900_000, installment_debt_ids: [ debt.id ]) }

    it "ASC-8 cuota: del débito, la cuota de la deuda ligada se aplica a la deuda y el resto al pasivo de gastos" do
      result = pay(amount: 1_200_000)

      expect(result[:status]).to eq("applied")
      expect(AccountTransfer.last).to have_attributes(from_financial_account_id: @principal.id, to_financial_account_id: card.id,
                                                      to_amount: 900_000)
      expect(debt.reload.current_balance).to eq(2_700_000)
      installment = Transaction.where(account_id: account.id, debt_id: debt.id).sole
      expect(installment).to have_attributes(amount: 300_000, transaction_type: "expense", status: "confirmed", financial_account_id: nil)
      expect(balances[card.id]).to eq(0)
      # Principal pierde el débito completo: 900.000 por traslado + 300.000 de la cuota.
      expect(balances[@principal.id]).to eq(1_300_000)
    end

    it "ASC-8 cuota: solo la cuota de la deuda cuenta como gasto nuevo; el resto del pago no" do
      pay(amount: 1_200_000)

      new_expenses = Transaction.where(account_id: account.id, transaction_type: "expense").where.not(amount: 500_000)
      expect(new_expenses.pluck(:amount)).to eq([ 300_000 ])
    end
  end

  context "heurística con varias tarjetas" do
    let!(:card_a) { create_card(account, last4: "7248", name: "LifeMiles gastos", opening: 1_200_000) }
    let!(:card_b) { create_card(account, last4: "1322", name: "Suscripciones", opening: 800_000) }

    it "ASC-8 CA2: si el monto cuadra con una sola tarjeta, el pago se aplica a esa" do
      result = pay(amount: 800_000)

      expect(result[:status]).to eq("applied")
      expect(result[:card_financial_account_id]).to eq(card_b.id)
      expect(balances[card_b.id]).to eq(0)
      expect(balances[card_a.id]).to eq(1_200_000)
      expect(balances[@principal.id]).to eq(1_700_000)
    end

    it "ASC-8 ambiguo: un pago que cuadra con dos tarjetas queda por revisar y no mueve saldos" do
      BalanceAdjustment.where(financial_account_id: card_b.id).update_all(amount: 1_200_000)

      result = nil
      expect {
        result = pay(amount: 1_200_000)
      }.not_to change { [ AccountTransfer.count, balances[@principal.id], balances[card_a.id], balances[card_b.id] ] }

      expect(result[:status]).to eq("needs_review")
      review = Transaction.find(result[:transaction_id])
      expect(review).to have_attributes(status: "pending", amount: 1_200_000, financial_account_id: nil)
      expect(review.metadata["review_reason"]).to eq("ambiguous_card_payment")
    end

    it "ASC-8 ambiguo: un pago que no cuadra con ninguna tarjeta queda por revisar y no mueve saldos" do
      result = nil
      expect {
        result = pay(amount: 123_456)
      }.not_to change { [ AccountTransfer.count, balances[@principal.id], balances[card_a.id], balances[card_b.id] ] }

      expect(result[:status]).to eq("needs_review")
      expect(Transaction.find(result[:transaction_id]).metadata["review_reason"]).to eq("no_card_match")
    end
  end
end
