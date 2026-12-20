FactoryBot.define do
  factory :recurring_obligation do
    user
    category
    name    { "Arriendo" }
    amount  { 2_500_000 }
    due_day { 5 }
    active  { true }

    trait :debt_payment do
      name    { "Préstamo Personal" }
      amount  { 866_000 }
      due_day { 10 }
    end

    trait :inactive do
      active { false }
    end

    trait :temporary do
      end_date { 5.months.from_now.to_date }
    end

    # Venció después de crearse: el modelo no deja guardar una fecha final ya pasada.
    trait :expired do
      to_create { |obligation| obligation.save!(validate: false) }
      end_date { 1.month.ago.to_date }
      active   { true }
    end
  end
end
