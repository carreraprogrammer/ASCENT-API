# ASC-6: traslado entre cuentas propias con los dos montos reales. No es ingreso ni gasto.
class AccountTransfer < ApplicationRecord
  FEE_SIDES = %w[from to].freeze

  belongs_to :account
  belongs_to :from_financial_account, class_name: "FinancialAccount"
  belongs_to :to_financial_account, class_name: "FinancialAccount"
  belongs_to :fee_transaction, class_name: "Transaction", optional: true

  validates :date, :year, :month, :client_key, presence: true
  validates :from_amount, :to_amount, numericality: { greater_than: 0 }
  validates :fee_amount_cop, numericality: { greater_than_or_equal_to: 0 }
  validates :fee_side, inclusion: { in: FEE_SIDES }, allow_nil: true
  validates :client_key, uniqueness: { scope: :account_id }
end
