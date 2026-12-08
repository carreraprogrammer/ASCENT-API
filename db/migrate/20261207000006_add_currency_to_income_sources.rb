# ASC-6: una fuente de ingreso puede estar en otra moneda (GEM en USD). `expected_amount` sigue en COP
# (valor de planeación); `expected_amount_native` es el monto en la moneda de la fuente. Aditiva.
class AddCurrencyToIncomeSources < ActiveRecord::Migration[8.0]
  def change
    add_column :income_sources, :currency, :string, null: false, default: "COP", limit: 3
    add_column :income_sources, :expected_amount_native, :decimal, precision: 15, scale: 2
  end
end
