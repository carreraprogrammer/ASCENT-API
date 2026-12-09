# ASC-10: ingreso extraordinario esperado (por ejemplo la prima de diciembre). Entra a la proyección del flujo de caja
# mientras está "expected" y sale al llegar el ingreso real ("fulfilled", con la transacción que lo cumplió).
class ExpectedIncome < ApplicationRecord
  include AccountScopedFromUser

  STATUSES = %w[expected fulfilled].freeze

  belongs_to :user
  belongs_to :account, optional: true

  validates :name, presence: true
  validates :date, presence: true
  validates :amount, numericality: { greater_than: 0 }
  validates :currency, inclusion: { in: FinancialAccount::CURRENCIES }
  validates :status, inclusion: { in: STATUSES }

  scope :pending, -> { where(status: "expected") }
end
