# ASC-6: cuenta de dinero del usuario (banco, efectivo, cuenta en USD; tarjeta como pasivo en su ticket).
# No confundir con Account, que es el tenant. La cuenta is_default ("Principal", COP) es la dueña de
# las transacciones sin financial_account_id, es decir, de todo lo registrado antes de este ticket.
class FinancialAccount < ApplicationRecord
  MAIN_CURRENCY = "COP".freeze
  CURRENCIES = %w[COP USD].freeze
  KINDS = %w[asset liability].freeze

  belongs_to :account
  has_many :transactions, dependent: :restrict_with_exception
  has_many :balance_adjustments, dependent: :restrict_with_exception

  validates :name, presence: true, uniqueness: { scope: :account_id, case_sensitive: false }
  validates :currency, inclusion: { in: CURRENCIES }
  validates :kind, inclusion: { in: KINDS }

  scope :active, -> { where(archived_at: nil) }
end
