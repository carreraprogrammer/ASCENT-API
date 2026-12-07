# ASC-6: TRM cacheada por día. fallback=true cuando ese día no tenía TRM y se usó la del último día hábil.
class ExchangeRate < ApplicationRecord
  validates :currency, :date, :rate, :source_date, presence: true
  validates :date, uniqueness: { scope: :currency }
end
