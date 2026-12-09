# ASC-10: ingresos extraordinarios esperados (por ejemplo la prima de diciembre). Entran a la proyección del flujo de
# caja con su fecha y monto y salen cuando llega el ingreso real (status "fulfilled" + la transacción que lo cumplió).
class CreateExpectedIncomes < ActiveRecord::Migration[8.0]
  def change
    create_table :expected_incomes do |t|
      t.references :account, null: false, foreign_key: true
      t.references :user, null: false, foreign_key: true
      t.string :name, null: false
      t.date :date, null: false
      t.decimal :amount, precision: 15, scale: 2, null: false
      t.string :currency, null: false, default: "COP", limit: 3
      t.string :status, null: false, default: "expected"
      t.bigint :fulfilled_transaction_id
      t.timestamps
    end
    add_index :expected_incomes, [ :account_id, :status ]
    add_index :expected_incomes, :fulfilled_transaction_id
  end
end
