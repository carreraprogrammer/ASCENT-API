class RecurringObligation < ApplicationRecord
  include AccountScopedFromUser

  SOURCE_TYPES    = %w[Debt Investment SavingsGoal SinkingFund].freeze
  DEBT_SOURCE_TYPE = "Debt".freeze
  # ASC-10: de dónde sale el pago. "card" suma a la tarjeta por pagar (payment_card_id = pasivo de la tarjeta).
  PAYMENT_METHODS = %w[cash card].freeze

  belongs_to :user
  belongs_to :account,     optional: true
  belongs_to :category,    optional: true
  belongs_to :subcategory, optional: true
  belongs_to :source, polymorphic: true, optional: true
  # Al borrar una obligación, sus transacciones sobreviven pero se desvinculan
  # (recurring_obligation_id -> nil), evitando que la FK bloquee el borrado.
  has_many :transactions, dependent: :nullify

  BUDGET_CATEGORIES = %w[
    housing utilities groceries transportation health
    debt_payoff dining_leisure personal_care savings_buffer
  ].freeze

  validates :name,   presence: true
  validates :amount, numericality: { greater_than: 0 }
  validates :due_day, numericality: { in: 1..31 }, allow_nil: true
  validates :budget_category, inclusion: { in: BUDGET_CATEGORIES }, allow_nil: true
  validates :source_type, inclusion: { in: SOURCE_TYPES }, allow_nil: true
  validates :payment_method, inclusion: { in: PAYMENT_METHODS }

  validate :source_reference_must_be_complete
  validate :card_payment_requires_card
  validate :debt_source_must_exist
  validate :debt_source_must_use_credit_subcategory
  validate :credit_subcategory_requires_debt_source
  validate :category_must_match_subcategory_tier
  validate :end_date_not_in_past, if: -> { end_date.present? && end_date_changed? }

  # Excludes obligations whose end_date has already passed.
  scope :active, -> { where(active: true).where("end_date IS NULL OR end_date >= ?", Date.current).order(:due_day) }

  def debt_source?
    source_type == DEBT_SOURCE_TYPE
  end

  # ASC-10: asignar el medio de pago (a mano o con la propuesta inicial) deja la fecha en que se fijó; una
  # obligación con fecha ya no vuelve a proponerse. Solo asigna atributos, no es un callback.
  def payment_method=(value)
    super
    self.payment_method_reviewed_at ||= Time.current
  end

  def temporary?
    end_date.present?
  end

  def expiring_within?(months)
    end_date.present? && end_date <= Date.current + months.months
  end

  def add_ai_observation(text)
    observations = (ai_analysis || []) + [ { "date" => Date.today.iso8601, "text" => text } ]
    update!(ai_analysis: observations)
  end

  private

  def card_payment_requires_card
    return unless payment_method == "card"

    if payment_card_id.blank?
      errors.add(:payment_card_id, "es obligatoria cuando el medio de pago es tarjeta")
      return
    end

    cards = FinancialAccount.where(id: payment_card_id, kind: "liability")
    cards = cards.where(account_id: account_id) if account_id.present?
    errors.add(:payment_card_id, "debe ser una tarjeta de la cuenta") unless cards.exists?
  end

  def source_reference_must_be_complete
    return if source_type.blank? && source_id.blank?

    if source_type.blank? || source_id.blank?
      errors.add(:base, "source_type and source_id must be provided together")
    end
  end

  def debt_source_must_exist
    return unless source_type == DEBT_SOURCE_TYPE && source_id.present?
    return if Debt.exists?(id: source_id)

    errors.add(:source_id, "must reference an existing debt")
  end

  def debt_source_must_use_credit_subcategory
    return unless source_type == DEBT_SOURCE_TYPE && source_id.present?
    return if subcategory&.code == "creditos"

    errors.add(:base, "debt links require the 'Créditos' subcategory")
  end

  def credit_subcategory_requires_debt_source
    return unless subcategory&.code == "creditos"
    return if source_type == DEBT_SOURCE_TYPE && source_id.present?

    errors.add(:base, "La subcategoría 'Créditos' requiere vincular una deuda (source_type: Debt, source_id: id)")
  end

  def end_date_not_in_past
    errors.add(:end_date, "no puede ser anterior a hoy") if end_date < Date.current
  end

  # RFC-0001: la subcategoría (función) puede pertenecer a varios tiers vía el m2m
  # category_subcategories. El tier (category) de la obligación debe ser uno de esos.
  # Evita el caso que rompía el wizard: obligación con category=Flexible y sub=Salud
  # (Salud solo vive en Necesario) → recurrente "huérfano" repartido a ciegas.
  def category_must_match_subcategory_tier
    return if category_id.blank? || subcategory.blank?

    valid_ids = subcategory.linked_categories.pluck(:id)
    valid_ids = [ subcategory.category_id ].compact if valid_ids.empty?
    return if valid_ids.empty? || valid_ids.include?(category_id)

    errors.add(:category_id, "no coincide con ningún tier de la subcategoría '#{subcategory.name}'")
  end
end
