require "rails_helper"

# ASC-10: el esquema nuevo es aditivo. Nada se renombra ni se borra: los campos viejos siguen y los nuevos traen defecto.
RSpec.describe "Esquema de ASC-10" do
  it "ASC-10: recurring_obligations gana payment_method (cash por defecto), payment_card_id y payment_method_needs_review" do
    columns = RecurringObligation.columns_hash

    expect(columns.keys).to include("payment_method", "payment_card_id", "payment_method_needs_review")
    expect(RecurringObligation.new).to have_attributes(payment_method: "cash", payment_card_id: nil, payment_method_needs_review: false)
    expect(columns.keys).to include("due_day", "amount", "source_type") # lo existente sigue
  end

  it "ASC-10: payment_method solo admite cash o card y card exige tarjeta" do
    user = create(:user, :confirmed)
    base = { user: user, account: user.default_account, name: "Sintética", amount: 1_000, due_day: 3 }

    expect(RecurringObligation.new(base.merge(payment_method: "cheque"))).not_to be_valid
    expect(RecurringObligation.new(base.merge(payment_method: "card", payment_card_id: nil))).not_to be_valid
    expect(RecurringObligation.new(base.merge(payment_method: "cash"))).to be_valid
  end

  it "ASC-10: income_sources gana day_of_week (0 domingo .. 6 sábado, jueves = 4) y solo para fuentes semanales" do
    expect(IncomeSource.columns_hash.keys).to include("day_of_week")
    user = create(:user, :confirmed)

    expect(build(:income_source, user: user, cadence: "weekly", day_of_week: 4)).to be_valid
    expect(build(:income_source, user: user, cadence: "weekly", day_of_week: 7)).not_to be_valid
    expect(build(:income_source, user: user, cadence: "weekly", day_of_week: nil)).not_to be_valid
    expect(build(:income_source, user: user, cadence: "monthly", day_of_week: nil)).to be_valid
    # La presencia se exige solo al crear y en COP: una fuente semanal en USD sin día es válida (no se proyecta)
    expect(build(:income_source, user: user, cadence: "weekly", currency: "USD", day_of_week: nil)).to be_valid
  end

  it "ASC-10: expected_incomes guarda fecha, monto, moneda y estado (expected/fulfilled) con la transacción que lo cumplió" do
    expect(ExpectedIncome.column_names).to include("account_id", "user_id", "name", "date", "amount", "currency", "status",
                                                    "fulfilled_transaction_id")
    user = create(:user, :confirmed)
    income = ExpectedIncome.new(user: user, account: user.default_account, name: "Prima sintética", date: Date.new(2026, 12, 20),
                                amount: 2_000_000)

    expect(income).to be_valid
    expect(income).to have_attributes(currency: "COP", status: "expected")
    expect(ExpectedIncome.new(income.attributes.merge("amount" => 0))).not_to be_valid
    expect(ExpectedIncome.new(income.attributes.merge("status" => "perdido"))).not_to be_valid
  end

  it "ASC-10: las tarjetas conservan debit_day en su configuración (compatibilidad un ciclo)" do
    user = create(:user, :confirmed)
    card = create_card_7248(user.default_account, debit_day: 25)

    expect(card.metadata).to include("debit_day" => 25, "card_cut_day" => 24, "card_payment_due_day" => 10, "card_usual_pay_day" => 24)
  end
end
