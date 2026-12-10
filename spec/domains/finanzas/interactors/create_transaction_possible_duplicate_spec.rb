require "rails_helper"

# ASC-12: el mismo pago anunciado y luego confirmado llega en dos correos distintos (source_event_id
# distinto). Un ingreso con la misma fuente resuelta, moneda y monto a 3 días o menos de otro es un
# posible duplicado: queda pendiente por revisar y no mueve el saldo hasta que el usuario lo confirme.
RSpec.describe Finanzas::Interactors::CreateTransaction, "possible duplicate income (ASC-12)" do
  subject(:interactor) { described_class.new }

  let(:user) { create(:user, :confirmed) }
  let(:account_id) { user.default_account.id }
  let!(:usd_account) do
    Finanzas::Interactors::ManageFinancialAccounts.new.create(account_id: account_id, name: "Cuenta USD", currency: "USD")
  end
  let!(:source) do
    create(:income_source, user: user, name: "Proveedor Ficticio Alfa", currency: "USD", expected_amount: 2_954_600,
                           expected_amount_native: 850, cadence: "weekly", is_variable: true,
                           expected_day_from: 1, expected_day_to: 28)
  end

  before { stub_trm(rate: 3476, valid_from: Date.new(2026, 12, 3), valid_to: Date.new(2026, 12, 8)) }

  def income(date:, event:, status: "pending", income_source_id: source.id, concept: "Payment received from Proveedor Ficticio Alfa")
    interactor.call(
      user_id: user.id, account_id: account_id, date: date, concept: concept, amount: 850, currency: "USD",
      transaction_type: "income", status: status, source: "gmail", income_source_id: income_source_id,
      metadata: { "source_event_id" => event }
    )
  end

  def usd_balance
    row = Finanzas::Interactors::AccountBalances.new.call(account_id: account_id)[:accounts].find { |a| a[:currency] == "USD" }
    row[:balance]
  end

  def total_cop = Finanzas::Interactors::AccountBalances.new.call(account_id: account_id)[:total_cop]

  it "ASC-12 CA6: a second income from the same source, currency and amount one day apart stays pending with possible_duplicate_of and does not move the balance" do
    first = income(date: "2026-12-03", event: "gmail:msg-aaa-1")
    expect(first.status).to eq("confirmed")
    balance_before = usd_balance
    total_before = total_cop
    expect(balance_before).to eq(850.0)

    second = income(date: "2026-12-04", event: "gmail:msg-bbb-2")

    record = Transaction.find(second.id)
    expect(record.status).to eq("pending")
    expect(record.metadata["possible_duplicate_of"]).to eq(first.id)
    expect(record.metadata["auto_confirmed_reason"]).to be_nil
    expect(usd_balance).to eq(balance_before)
    expect(total_cop).to eq(total_before)
  end

  it "ASC-12 CA6: the possible duplicate is never discarded, both transactions exist" do
    income(date: "2026-12-03", event: "gmail:msg-aaa-1")
    income(date: "2026-12-04", event: "gmail:msg-bbb-2")

    expect(Transaction.where(transaction_type: "income", currency: "USD").count).to eq(2)
  end

  it "ASC-12 CA7: the same two incomes seven days apart are both confirmed and both move the balance" do
    first = income(date: "2026-12-01", event: "gmail:msg-aaa-1")
    second = income(date: "2026-12-08", event: "gmail:msg-bbb-2")

    expect(first.status).to eq("confirmed")
    expect(second.status).to eq("confirmed")
    expect(Transaction.find(second.id).metadata).not_to have_key("possible_duplicate_of")
    expect(usd_balance).to eq(1700.0)
  end

  it "ASC-12 CA8: the same source_event_id still raises DuplicateTransaction with the existing id" do
    first = income(date: "2026-12-03", event: "gmail:msg-aaa-1")

    expect { income(date: "2026-12-04", event: "gmail:msg-aaa-1") }
      .to raise_error(Finanzas::Errors::DuplicateTransaction) { |err| expect(err.existing_id).to eq(first.id) }
    expect(Transaction.where(transaction_type: "income").count).to eq(1)
  end

  # Hallazgo de revisión: AGENTS manda los ingresos con fuente conocida ya confirmados (status "confirmed").
  context "when the automated adapter sends the income already confirmed" do
    it "ASC-12 CA6: a confirmed gmail income with resolved source one day after an equal one is lowered to pending with possible_duplicate_of and does not move the balance" do
      first = income(date: "2026-12-03", event: "gmail:msg-aaa-1", status: "confirmed")
      expect(first.status).to eq("confirmed")
      balance_before = usd_balance
      total_before = total_cop
      expect(balance_before).to eq(850.0)

      second = income(date: "2026-12-04", event: "gmail:msg-bbb-2", status: "confirmed")

      record = Transaction.find(second.id)
      expect(record.status).to eq("pending")
      expect(record.metadata["possible_duplicate_of"]).to eq(first.id)
      expect(usd_balance).to eq(balance_before)
      expect(total_cop).to eq(total_before)
      expect(Transaction.where(transaction_type: "income", currency: "USD").count).to eq(2)
    end

    it "ASC-12 CA7: the same two confirmed gmail incomes seven days apart are both confirmed and both move the balance" do
      first = income(date: "2026-12-01", event: "gmail:msg-aaa-1", status: "confirmed")
      second = income(date: "2026-12-08", event: "gmail:msg-bbb-2", status: "confirmed")

      expect(first.status).to eq("confirmed")
      expect(second.status).to eq("confirmed")
      expect(Transaction.find(second.id).metadata).not_to have_key("possible_duplicate_of")
      expect(usd_balance).to eq(1700.0)
    end
  end

  context "without a resolved income source" do
    let!(:source) { nil }

    it "ASC-12 CA9: two equal incomes one day apart keep the status they were sent with and carry no possible_duplicate_of" do
      first = income(date: "2026-12-03", event: "gmail:msg-aaa-1", status: "confirmed", income_source_id: nil, concept: "Pago sin fuente")
      second = income(date: "2026-12-04", event: "gmail:msg-bbb-2", status: "pending", income_source_id: nil, concept: "Pago sin fuente")

      expect(first.status).to eq("confirmed")
      expect(second.status).to eq("pending")
      expect(Transaction.find(second.id).income_source_id).to be_nil
      expect(Transaction.find(second.id).metadata).not_to have_key("possible_duplicate_of")
    end

    it "ASC-12 CA9: a confirmed second income without source stays confirmed and moves the balance" do
      income(date: "2026-12-03", event: "gmail:msg-aaa-1", status: "confirmed", income_source_id: nil, concept: "Pago sin fuente")
      second = income(date: "2026-12-04", event: "gmail:msg-bbb-2", status: "confirmed", income_source_id: nil, concept: "Pago sin fuente")

      expect(second.status).to eq("confirmed")
      expect(usd_balance).to eq(1700.0)
    end
  end
end
