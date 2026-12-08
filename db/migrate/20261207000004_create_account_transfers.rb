# ASC-6: traslados entre cuentas propias (p. ej. monetizar USD a COP). Guardan los dos montos reales;
# no son ingreso ni gasto. La diferencia contra la TRM va como gasto (fee_transaction) en
# "Costos financieros", asociada al lado en COP (fee_side).
class CreateAccountTransfers < ActiveRecord::Migration[8.0]
  def change
    create_table :account_transfers do |t|
      t.references :account, null: false, foreign_key: true
      t.references :from_financial_account, null: false, foreign_key: { to_table: :financial_accounts }
      t.references :to_financial_account, null: false, foreign_key: { to_table: :financial_accounts }
      t.decimal :from_amount, precision: 15, scale: 2, null: false
      t.decimal :to_amount, precision: 15, scale: 2, null: false
      t.date :date, null: false
      t.integer :year, null: false
      t.integer :month, null: false
      t.string :description
      t.decimal :reference_rate, precision: 14, scale: 4
      t.integer :fee_amount_cop, null: false, default: 0
      t.string :fee_side # from | to | nil
      t.references :fee_transaction, foreign_key: { to_table: :transactions }
      t.string :client_key, null: false
      t.jsonb :metadata, null: false, default: {}
      t.timestamps
    end
    add_index :account_transfers, [ :account_id, :client_key ], unique: true
    add_index :account_transfers, [ :account_id, :year, :month ]
  end
end
