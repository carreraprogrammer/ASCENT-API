# ASC-10: cada obligación recurrente dice si sale de los pesos (cash) o de una tarjeta (card + payment_card_id, el
# pasivo de la tarjeta). payment_method_needs_review marca las que el sistema no pudo proponer con claridad y
# payment_method_reviewed_at guarda cuándo se fijó el medio de pago (a mano o por la propuesta inicial). Aditiva:
# todo lo existente queda en "cash", como se proyectaba hasta hoy.
class AddPaymentMethodToRecurringObligations < ActiveRecord::Migration[8.0]
  def change
    add_column :recurring_obligations, :payment_method, :string, null: false, default: "cash"
    add_column :recurring_obligations, :payment_card_id, :bigint
    add_column :recurring_obligations, :payment_method_needs_review, :boolean, null: false, default: false
    add_column :recurring_obligations, :payment_method_reviewed_at, :datetime
    add_index :recurring_obligations, :payment_card_id
  end
end
