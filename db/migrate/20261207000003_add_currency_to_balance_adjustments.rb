# ASC-6: los ajustes de saldo (incluido el saldo inicial) pueden ser de una cuenta y de otra moneda.
# `amount` sigue en COP; `original_amount` es el monto en la moneda de la cuenta. Aditiva.
class AddCurrencyToBalanceAdjustments < ActiveRecord::Migration[8.0]
  def change
    add_reference :balance_adjustments, :financial_account, null: true, foreign_key: true
    add_column :balance_adjustments, :currency, :string, null: false, default: "COP", limit: 3
    add_column :balance_adjustments, :original_amount, :decimal, precision: 15, scale: 2
    add_column :balance_adjustments, :client_key, :string
    add_index :balance_adjustments, [ :account_id, :client_key ], unique: true, where: "client_key IS NOT NULL"
  end
end
