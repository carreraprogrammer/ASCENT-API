require "rails_helper"

# ASC-8: las compras con tarjeta desde el corte ya están dentro de los ajustes de saldo de Principal y del pasivo.
# Al pasarlas al pasivo, los ajustes se corrigen en la MISMA operación: el saldo de cada cuenta un instante
# antes y un instante después es el mismo (invariante). Aditiva, idempotente, auditada, sin borrar nada.
#
# Contrato: Finanzas::Interactors::MigrateCardPurchasesToLiability#call(
#   account_id:, since: Date, principal_adjustment_id:, card_adjustment_ids: { "7248" => id }, apply: true|false)
# devuelve { applied:, already:, reassigned:, total_reassigned: }.
RSpec.describe Finanzas::Interactors::MigrateCardPurchasesToLiability do
  subject(:interactor) { described_class.new }

  let(:user) { create(:user, :confirmed) }
  let(:account) { user.default_account }
  let(:cutoff) { Date.new(2026, 11, 23) }

  let!(:principal) { principal_for(account) }
  let!(:card_7248) { create_card(account, last4: "7248", name: "LifeMiles gastos", opening: 1_000_000) }
  let!(:card_1322) { create_card(account, last4: "1322", name: "Suscripciones", opening: 0) }

  let!(:adj_principal) do
    BalanceAdjustment.create!(account: account, financial_account_id: nil, date: Date.new(2026, 12, 9), amount: -250_000,
                              description: "Ajuste de saldo (cuadre sintético)")
  end
  let!(:adj_card) do
    BalanceAdjustment.find_by!(financial_account_id: card_7248.id)
  end
  let!(:seed_fund) do
    BalanceAdjustment.create!(account: account, financial_account_id: nil, date: Date.new(2026, 11, 20), amount: -400_000,
                              description: "Fondo semilla usado — reinicio del ascenso")
  end

  def card_purchase(date:, amount:, product:, concept:)
    y, m, = date.split("-").map(&:to_i)
    create(:transaction, user: user, date: date, year: y, month: m, amount: amount, product: product, concept: concept,
                         payment_source: "credit_card", status: "confirmed")
  end

  let!(:income) { create(:transaction, user: user, month: 12, year: 2026, date: "2026-12-02", transaction_type: "income", amount: 3_000_000) }
  let!(:cash_expense) { create(:transaction, user: user, month: 12, year: 2026, date: "2026-12-02", amount: 500_000) }
  let!(:after_cut_a) { card_purchase(date: "2026-11-25", amount: 200_000, product: "TC 7248", concept: "Compra sintética A") }
  let!(:after_cut_b) { card_purchase(date: "2026-12-02", amount: 150_000, product: "TC 7248", concept: "Compra sintética B") }
  let!(:before_cut) { card_purchase(date: "2026-11-10", amount: 80_000, product: "TC 7248", concept: "Compra anterior al corte") }
  let!(:unknown_card) { card_purchase(date: "2026-12-03", amount: 60_000, product: "TC 9999", concept: "Compra de tarjeta sin cuenta") }

  let(:run_args) do
    { account_id: account.id, since: cutoff, principal_adjustment_id: adj_principal.id,
      card_adjustment_ids: { "7248" => adj_card.id }, apply: true }
  end

  def balances = native_balances_for(account)

  def txn_fingerprints
    Transaction.where(account_id: account.id).order(:id).pluck(:id, :amount, :date, :concept)
  end

  it "ASC-8 CA3: el saldo de cada cuenta es idéntico antes y después de reasignar y corregir los ajustes" do
    before = balances.transform_values(&:to_d)
    expect(before.keys).to include(principal.id, card_7248.id, card_1322.id)

    result = interactor.call(**run_args)

    expect(result).to include(applied: true, reassigned: 2, total_reassigned: 350_000)
    expect(balances.transform_values(&:to_d)).to eq(before)
  end

  it "ASC-8 CA3: reasigna al pasivo solo las compras desde el corte de esa terminación y corrige los ajustes por la suma exacta" do
    interactor.call(**run_args)

    expect(after_cut_a.reload.financial_account_id).to eq(card_7248.id)
    expect(after_cut_b.reload.financial_account_id).to eq(card_7248.id)
    expect(before_cut.reload.financial_account_id).to be_nil
    expect(unknown_card.reload.financial_account_id).to be_nil
    expect(adj_principal.reload.amount).to eq(-250_000 - 350_000)
    expect(adj_card.reload.amount).to eq(1_000_000 - 350_000)
  end

  it "ASC-8 CA3: no borra transacciones ni cambia su monto, fecha ni concepto" do
    before = txn_fingerprints

    interactor.call(**run_args)

    expect(txn_fingerprints).to eq(before)
  end

  it "ASC-8 CA3: es idempotente: la segunda corrida no cambia nada" do
    interactor.call(**run_args)
    snapshot = [ balances.transform_values(&:to_d), adj_principal.reload.amount, adj_card.reload.amount,
                 Transaction.order(:id).pluck(:id, :financial_account_id), AuditEvent.count ]

    result = interactor.call(**run_args)

    expect(result).to include(already: true, reassigned: 0)
    expect([ balances.transform_values(&:to_d), adj_principal.reload.amount, adj_card.reload.amount,
             Transaction.order(:id).pluck(:id, :financial_account_id), AuditEvent.count ]).to eq(snapshot)
  end

  it "ASC-8 CA3: deja auditoría de cada compra reasignada y de cada ajuste corregido" do
    interactor.call(**run_args)

    tx_events = AuditEvent.where(account_id: account.id, record_type: "Transaction")
    expect(tx_events.pluck(:record_id)).to match_array([ after_cut_a.id.to_s, after_cut_b.id.to_s ])
    expect(tx_events.map { |e| [ e.before["financial_account_id"], e.after["financial_account_id"] ] }.uniq).to eq([ [ nil, card_7248.id ] ])
    adj_events = AuditEvent.where(account_id: account.id, record_type: "BalanceAdjustment")
    expect(adj_events.pluck(:record_id)).to match_array([ adj_principal.id.to_s, adj_card.id.to_s ])
    expect(adj_events.map { |e| [ e.before["amount"], e.after["amount"] ] }).to match_array([ [ -250_000, -600_000 ], [ 1_000_000, 650_000 ] ])
  end

  it "ASC-8 CA3: no toca el ajuste Fondo semilla usado — reinicio del ascenso" do
    attrs_before = seed_fund.reload.attributes

    interactor.call(**run_args)

    expect(seed_fund.reload.attributes).to eq(attrs_before)
    expect(AuditEvent.where(record_type: "BalanceAdjustment", record_id: seed_fund.id.to_s)).to be_empty
  end

  it "ASC-8 CA3: en modo prueba (apply: false) no escribe nada" do
    before = [ txn_fingerprints, Transaction.order(:id).pluck(:financial_account_id), adj_principal.amount, adj_card.amount ]

    result = interactor.call(**run_args.merge(apply: false))

    expect(result).to include(applied: false, reassigned: 2, total_reassigned: 350_000)
    expect([ txn_fingerprints, Transaction.order(:id).pluck(:financial_account_id), adj_principal.reload.amount, adj_card.reload.amount ]).to eq(before)
    expect(AuditEvent.count).to eq(0)
  end

  it "ASC-8 CA3: reconoce la terminación con el formato real del correo (****7248 en el concepto, sin producto)" do
    real_format = card_purchase(date: "2026-12-04", amount: 70_000, product: nil,
                                concept: "Compra Tarjeta Credito ****7248 - Comercio sintetico")

    result = interactor.call(**run_args)

    expect(result).to include(applied: true, reassigned: 3, total_reassigned: 420_000)
    expect(real_format.reload.financial_account_id).to eq(card_7248.id)
    expect(adj_principal.reload.amount).to eq(-250_000 - 420_000)
    expect(adj_card.reload.amount).to eq(1_000_000 - 420_000)
  end

  it "ASC-8 CA3: la segunda tarjeta (1322) parte de cero y no recibe compras ni ajuste" do
    interactor.call(**run_args)

    expect(balances[card_1322.id]).to eq(0)
    expect(BalanceAdjustment.where(financial_account_id: card_1322.id)).to be_empty
  end

  it "ASC-8 CA3: no toca la cuenta demo (solo recibe el esquema)" do
    user.update_column(:demo, true)

    expect { interactor.call(**run_args) }.to raise_error(ArgumentError, /demo/)
    expect(after_cut_a.reload.financial_account_id).to be_nil
  end
end
