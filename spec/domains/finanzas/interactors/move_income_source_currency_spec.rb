require "rails_helper"

# ASC-6: mueve la fuente provisional de GEM (cargada en COP) a USD sin perder ni duplicar su historia.
RSpec.describe Finanzas::Interactors::MoveIncomeSourceCurrency do
  let(:user) { create(:user, :confirmed) }
  let(:account) { user.default_account }
  let!(:gem) do
    create(:income_source, user: user, name: "GEM Fire & Security", expected_amount: 5_909_200,
                           expected_day_from: 1, expected_day_to: 28, classification: "variable")
  end
  let!(:linked) do
    create(:transaction, user: user, transaction_type: "income", amount: 2_954_600, income_source: gem,
                         month: 12, year: 2026, date: "2026-12-03")
  end

  it "en modo prueba no escribe nada" do
    result = described_class.new.call(account_id: account.id, name: "GEM Fire & Security", currency: "USD",
                                      native_amount: 1700, apply: false)

    expect(result).to include(found: true, applied: false, linked_transactions: 1)
    expect(gem.reload.currency).to eq("COP")
  end

  it "pasa la fuente a USD conservando su id, su monto en COP y sus transacciones" do
    expect {
      described_class.new.call(account_id: account.id, name: "GEM Fire & Security", currency: "USD",
                               native_amount: 1700, apply: true)
    }.not_to change(IncomeSource, :count)

    gem.reload
    expect(gem.currency).to eq("USD")
    expect(gem.expected_amount_native).to eq(1700)
    expect(gem.expected_amount).to eq(5_909_200)
    expect(gem.notes).to include("ASC-6")
    expect(linked.reload.income_source_id).to eq(gem.id)
    expect(linked.amount).to eq(2_954_600)
  end

  it "es idempotente" do
    2.times do
      described_class.new.call(account_id: account.id, name: "GEM Fire & Security", currency: "USD", native_amount: 1700, apply: true)
    end
    expect(gem.reload.notes.scan("ASC-6").size).to eq(1)
  end

  it "se puede revertir a COP" do
    described_class.new.call(account_id: account.id, name: "GEM Fire & Security", currency: "USD", native_amount: 1700, apply: true)
    described_class.new.call(account_id: account.id, name: "GEM Fire & Security", currency: "COP", apply: true)

    expect(gem.reload).to have_attributes(currency: "COP", expected_amount_native: nil, expected_amount: 5_909_200)
  end

  it "no toca la cuenta demo" do
    user.update_column(:demo, true)
    expect {
      described_class.new.call(account_id: account.id, name: "GEM Fire & Security", currency: "USD", native_amount: 1700, apply: true)
    }.to raise_error(ArgumentError, /demo/)
  end
end
