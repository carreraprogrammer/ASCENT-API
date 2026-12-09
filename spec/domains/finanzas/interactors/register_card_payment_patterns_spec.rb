require "rails_helper"

# ASC-10: "Descuento Pago Tarjeta de Credito" llega con el mismo texto para dos patrones y sin decir la tarjeta.
#   Patrón A "abono_suelto": Daniel abona una compra (o la suma de varias) de esa tarjeta días después de comprar.
#     Traslado de Principal al pasivo de la tarjeta; no toca la deuda a cuotas; no es el pago del corte.
#   Patrón B "pago_corte": desde el día del corte (o el siguiente) paga el mínimo = compras del corte no abonadas
#     + cuota de las deudas a cuotas ligadas + intereses/cargos. Cuota -> deuda; compras -> pasivo; el residuo
#     -> gasto en "Costos financieros" (lo único de este movimiento que cuenta como gasto).
#   Duda -> "needs_review" (transacción pendiente con metadata review_reason, suggested_pattern y candidate_card_ids),
#     nunca gasto y sin mover saldos. Pagos con fecha anterior al 9 dic 2026 ya están en los ajustes de saldo 8 y 9:
#     no se reaplican (status "skipped", skip_reason "before_cutover").
#
# Contrato (reemplaza la heurística de ASC-8):
#   Finanzas::Interactors::RegisterCardPayment#call(user_id:, account_id:, amount:, date:, concept:, client_key:)
#   devuelve { status: "applied" | "needs_review" | "skipped", pattern: "abono_suelto" | "pago_corte" (solo applied),
#              card_financial_account_id:, transaction_id: (solo needs_review), review_reason:, skip_reason: }
#   Constante Finanzas::Interactors::RegisterCardPayment::CUTOVER_DATE = Date.new(2026, 12, 9).
RSpec.describe Finanzas::Interactors::RegisterCardPayment do
  subject(:interactor) { described_class.new }

  let(:user) { create(:user, :confirmed) }
  let(:account) { user.default_account }
  let(:concept) { "Descuento Pago Tarjeta de Credito" }

  before do
    seed_principal_month(user) # Principal: 2.500.000
    @principal = principal_for(account)
  end

  def pay(amount:, date:, key:)
    interactor.call(user_id: user.id, account_id: account.id, amount: amount, date: date, concept: concept, client_key: key)
  end

  def balances = native_balances_for(account)

  def expenses = Transaction.where(account_id: account.id, transaction_type: "expense")

  def moved_state = [ AccountTransfer.count, Transaction.count, balances.transform_values(&:to_d) ]

  it "ASC-10: expone la fecha de corte de saldos como constante" do
    expect(described_class::CUTOVER_DATE).to eq(Date.new(2026, 12, 9))
  end

  context "patrón A: abono suelto" do
    let!(:card) { create_card_7248(account, opening: 1_000_000) }

    it "ASC-10 patrón A: una compra y al día siguiente un abono igual: el pasivo vuelve, Principal baja y no hay gasto nuevo" do
      card_purchase!(user, card, date: "2026-12-12", amount: 200_000)
      expect(balances[card.id]).to eq(1_200_000)
      principal_before = balances[@principal.id]

      result = nil
      expect { result = pay(amount: 200_000, date: "2026-12-13", key: "gmail:abono-1") }.not_to change { expenses.count }

      expect(result).to include(status: "applied", pattern: "abono_suelto", card_financial_account_id: card.id)
      expect(balances[card.id]).to eq(1_000_000)
      expect(balances[@principal.id]).to eq(principal_before - 200_000)
      expect(AccountTransfer.last).to have_attributes(from_financial_account_id: @principal.id, to_financial_account_id: card.id,
                                                      from_amount: 200_000, to_amount: 200_000, fee_amount_cop: 0)
    end

    it "ASC-10 patrón A: tres compras y un abono por la suma de las tres" do
      card_purchase!(user, card, date: "2026-12-11", amount: 120_000)
      card_purchase!(user, card, date: "2026-12-11", amount: 80_000)
      card_purchase!(user, card, date: "2026-12-12", amount: 50_000)
      principal_before = balances[@principal.id]

      result = nil
      expect { result = pay(amount: 250_000, date: "2026-12-13", key: "gmail:abono-suma") }.not_to change { expenses.count }

      expect(result).to include(status: "applied", pattern: "abono_suelto", card_financial_account_id: card.id)
      expect(balances[card.id]).to eq(1_000_000)
      expect(balances[@principal.id]).to eq(principal_before - 250_000)
    end

    it "ASC-10 patrón A: no toca la deuda a cuotas ligada a la tarjeta" do
      debt = create(:debt, user: user, name: "iPhone sintético", current_balance: 3_000_000, monthly_payment: 300_000, interest_rate: 0)
      FinancialAccount.find(card.id).update!(metadata: card.metadata.merge("installment_debt_ids" => [ debt.id ]))
      card_purchase!(user, card, date: "2026-12-12", amount: 200_000)

      pay(amount: 200_000, date: "2026-12-13", key: "gmail:abono-deuda")

      expect(debt.reload.current_balance).to eq(3_000_000)
      expect(Transaction.where(account_id: account.id, debt_id: debt.id)).to be_empty
    end

    it "ASC-10 patrón A: es idempotente por client_key" do
      card_purchase!(user, card, date: "2026-12-12", amount: 200_000)
      pay(amount: 200_000, date: "2026-12-13", key: "gmail:abono-dup")

      expect { pay(amount: 200_000, date: "2026-12-13", key: "gmail:abono-dup") }.not_to change { moved_state }
    end
  end

  context "patrón B: pago del corte" do
    let!(:debt) { create(:debt, user: user, name: "iPhone sintético", current_balance: 3_000_000, monthly_payment: 300_000, interest_rate: 0) }
    let!(:card) { create_card_7248(account, installment_debt_ids: [ debt.id ]) }

    it "ASC-10 patrón B: pago del corte con cuota de deuda e intereses se reparte en deuda, pasivo y Costos financieros" do
      card_purchase!(user, card, date: "2026-12-15", amount: 250_000)
      card_purchase!(user, card, date: "2026-12-20", amount: 150_000)
      principal_before = balances[@principal.id]
      # 400.000 de compras + 300.000 de cuota + 25.000 de intereses = 725.000
      result = pay(amount: 725_000, date: "2026-12-24", key: "gmail:corte-1")

      expect(result).to include(status: "applied", pattern: "pago_corte", card_financial_account_id: card.id)
      expect(balances[card.id]).to eq(0)
      expect(debt.reload.current_balance).to eq(2_700_000)
      fee = Transaction.where(account_id: account.id, transaction_type: "expense", amount: 25_000).sole
      expect(fee).to have_attributes(status: "confirmed", currency: "COP")
      expect(fee.category.code).to eq("costos_financieros")
      expect(balances[@principal.id]).to eq(principal_before - 725_000)
    end

    it "ASC-10 patrón B: lo único que cuenta como gasto del pago es el residuo de Costos financieros (y la cuota va a la deuda)" do
      card_purchase!(user, card, date: "2026-12-15", amount: 400_000)
      before_ids = expenses.pluck(:id)

      pay(amount: 725_000, date: "2026-12-25", key: "gmail:corte-2")

      new_expenses = expenses.where.not(id: before_ids)
      expect(new_expenses.where(debt_id: nil).pluck(:amount, :financial_account_id)).to eq([ [ 25_000, nil ] ])
      expect(new_expenses.where(debt_id: nil).sole.category.code).to eq("costos_financieros")
      expect(new_expenses.where(debt_id: debt.id).pluck(:amount)).to eq([ 300_000 ])
    end
  end

  context "los dos patrones el mismo día" do
    let!(:debt) { create(:debt, user: user, name: "iPhone sintético", current_balance: 3_000_000, monthly_payment: 300_000, interest_rate: 0) }
    let!(:card) { create_card_7248(account, installment_debt_ids: [ debt.id ]) }

    it "ASC-10 patrón A y B: un abono suelto el día del corte y el pago del corte quedan cada uno en su patrón" do
      card_purchase!(user, card, date: "2026-12-20", amount: 90_000)
      card_purchase!(user, card, date: "2026-12-21", amount: 160_000)
      principal_before = balances[@principal.id]

      abono = pay(amount: 90_000, date: "2026-12-24", key: "gmail:mismo-dia-a")
      corte = pay(amount: 460_000, date: "2026-12-24", key: "gmail:mismo-dia-b") # 160.000 de compras + 300.000 de cuota

      expect(abono).to include(status: "applied", pattern: "abono_suelto", card_financial_account_id: card.id)
      expect(corte).to include(status: "applied", pattern: "pago_corte", card_financial_account_id: card.id)
      expect(balances[card.id]).to eq(0)
      expect(debt.reload.current_balance).to eq(2_700_000)
      expect(balances[@principal.id]).to eq(principal_before - 90_000 - 460_000)
      # Sin gasto nuevo en Principal: solo queda el gasto sintético de seed_principal_month y la cuota de la deuda.
      expect(expenses.where(financial_account_id: nil, debt_id: nil).pluck(:amount)).to eq([ 500_000 ])
      expect(expenses.where(debt_id: debt.id).pluck(:amount)).to eq([ 300_000 ])
    end
  end

  context "por revisar" do
    let!(:card_a) { create_card(account, last4: "7248", name: "LifeMiles gastos", cut_day: 24, payment_due_day: 10, usual_pay_day: 24) }
    let!(:card_b) { create_card(account, last4: "1322", name: "Suscripciones", cut_day: 25, payment_due_day: 8, usual_pay_day: 25) }

    it "ASC-10 por revisar: dos tarjetas con compras del mismo monto dejan el pago por revisar sin mover saldos" do
      card_purchase!(user, card_a, date: "2026-12-12", amount: 130_000)
      card_purchase!(user, card_b, date: "2026-12-12", amount: 130_000)

      result = nil
      expect { result = pay(amount: 130_000, date: "2026-12-13", key: "gmail:ambiguo") }
        .not_to change { [ AccountTransfer.count, balances.transform_values(&:to_d) ] }

      expect(result[:status]).to eq("needs_review")
      review = Transaction.find(result[:transaction_id])
      expect(review).to have_attributes(status: "pending", amount: 130_000, financial_account_id: nil, transaction_type: "expense")
      expect(review.metadata["review_reason"]).to eq("ambiguous_card_payment")
      expect(review.metadata["suggested_pattern"]).to eq("abono_suelto")
      expect(review.metadata["candidate_card_ids"]).to match_array([ card_a.id, card_b.id ])
      expect(Transaction.where(account_id: account.id, status: "confirmed", amount: 130_000, financial_account_id: nil)).to be_empty
    end

    it "ASC-10 por revisar: un pago que no coincide con nada queda por revisar y no mueve saldos" do
      card_purchase!(user, card_a, date: "2026-12-12", amount: 130_000)

      result = nil
      expect { result = pay(amount: 123_456, date: "2026-12-13", key: "gmail:sin-match") }
        .not_to change { [ AccountTransfer.count, balances.transform_values(&:to_d) ] }

      expect(result[:status]).to eq("needs_review")
      review = Transaction.find(result[:transaction_id])
      expect(review.metadata["review_reason"]).to eq("no_card_match")
      expect(review).to have_attributes(status: "pending", financial_account_id: nil)
    end
  end

  context "pagos anteriores al 9 dic 2026" do
    let!(:card) { create_card_7248(account, opening: 500_000) }

    it "ASC-10: un pago del 8 dic no se reaplica: ningún traslado, ninguna transacción y los saldos de hoy no cambian" do
      result = nil
      expect { result = pay(amount: 500_000, date: "2026-12-08", key: "gmail:previo") }.not_to change { moved_state }

      expect(result).to include(status: "skipped", skip_reason: "before_cutover")
    end

    it "ASC-10: un pago del 9 dic sí se procesa (la fecha de corte es inclusiva)" do
      card_purchase!(user, card, date: "2026-12-09", amount: 70_000)

      result = pay(amount: 70_000, date: "2026-12-09", key: "gmail:corte-dia")

      expect(result).to include(status: "applied", pattern: "abono_suelto")
    end
  end

  context "pago esperado del corte", type: :request do
    include ActiveSupport::Testing::TimeHelpers

    # Se genera en cada uso: tras travel_to el JWT debe nacer en la fecha viajada (caduca en 1 h).
    def headers = auth_headers_for(user)
    let!(:card) { create_card_7248(account, opening: 0) }

    before do
      travel_to Time.zone.local(2026, 12, 14, 12, 0, 0)
      stub_trm(rate: 3476, valid_from: Date.new(2026, 12, 14), valid_to: Date.new(2026, 12, 14))
    end

    after { travel_back }

    def expected_payment
      get "/api/v1/cash_flow", headers: headers
      JSON.parse(response.body).dig("data", "attributes", "tarjeta_por_pagar", "por_tarjeta").first["pago_esperado_corte"]
    end

    it "ASC-10: tras un abono suelto, lo que se espera pagar en el corte baja en ese monto" do
      card_purchase!(user, card, date: "2026-12-11", amount: 300_000)
      card_purchase!(user, card, date: "2026-12-12", amount: 100_000)
      expect(expected_payment).to eq(400_000)

      pay(amount: 100_000, date: "2026-12-13", key: "gmail:abono-baja")

      expect(expected_payment).to eq(300_000)
    end
  end
end
