# Ajuste de conciliación del saldo. Solo afecta el saldo acumulado ("disponible real"),
# nunca ingresos, gastos ni estadísticas. amount lleva signo.
class BalanceAdjustment < ApplicationRecord
  belongs_to :account
  belongs_to :financial_account, optional: true # ASC-6: nil = cuenta Principal

  validates :date, :description, presence: true
  validates :amount, numericality: { other_than: 0 }
  validates :currency, inclusion: { in: FinancialAccount::CURRENCIES }
end
