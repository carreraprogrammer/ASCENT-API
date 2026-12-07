# ASC-6: moneda por transacción. `amount` sigue siendo el equivalente en COP (moneda principal);
# en otra moneda se guarda el monto real en `original_amount` y la tasa usada en `exchange_rate`.
# Aditiva: las transacciones existentes quedan en COP y sin cuenta (= cuenta Principal).
class AddCurrencyToTransactions < ActiveRecord::Migration[8.0]
  def change
    add_reference :transactions, :financial_account, null: true, foreign_key: true
    add_column :transactions, :currency, :string, null: false, default: "COP", limit: 3
    add_column :transactions, :original_amount, :decimal, precision: 15, scale: 2
    add_column :transactions, :exchange_rate, :decimal, precision: 14, scale: 4
  end
end
