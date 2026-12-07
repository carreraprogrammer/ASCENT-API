class Transaction < ApplicationRecord
  include AccountScopedFromUser

  belongs_to :user
  belongs_to :account, optional: true
  belongs_to :category, optional: true
  belongs_to :subcategory, optional: true
  belongs_to :debt, optional: true
  belongs_to :recurring_obligation, optional: true
  belongs_to :income_source, optional: true
  belongs_to :sinking_fund, optional: true
  belongs_to :savings_goal, optional: true
  belongs_to :financial_account, optional: true

  TYPES = %w[expense income].freeze
  SOURCES = %w[telegram gmail manual brain].freeze
  # ASC-7: "transfer" = el movimiento quedó convertido en un traslado entre cuentas propias (account_transfers,
  # metadata.converted_to_transfer_id). Se conserva, pero no cuenta como ingreso ni gasto, ni en presupuestos ni en
  # saldos: las sumas usan solo COUNTED_STATUSES.
  TRANSFER_STATUS = "transfer".freeze
  COUNTED_STATUSES = %w[confirmed pending].freeze
  STATUSES = (COUNTED_STATUSES + [ TRANSFER_STATUS ]).freeze
  PAYMENT_SOURCES = %w[credit_card debit cash].freeze
  CREDIT_CARD_STATUSES = %w[pending settled].freeze

  validates :date, presence: true
  validates :concept, presence: true
  validates :amount, presence: true, numericality: { greater_than: 0 }
  validates :transaction_type, inclusion: { in: TYPES }
  validates :source, inclusion: { in: SOURCES }
  validates :status, inclusion: { in: STATUSES }
  validates :year, presence: true
  validates :month, presence: true
  validates :source_event_id, uniqueness: { scope: [ :account_id, :source ], allow_nil: true }, if: -> { source_event_id.present? }
  validates :payment_source, inclusion: { in: PAYMENT_SOURCES }, allow_nil: true
  validates :credit_card_status, inclusion: { in: CREDIT_CARD_STATUSES }, allow_nil: true
  validates :currency, inclusion: { in: FinancialAccount::CURRENCIES }
end
