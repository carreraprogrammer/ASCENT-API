# ASC-6: caché diaria de la TRM (datos.gov.co, Banco de la República). `fallback` marca los días
# sin TRM publicada en los que se usó la del último día hábil (`source_date`).
class CreateExchangeRates < ActiveRecord::Migration[8.0]
  def change
    create_table :exchange_rates do |t|
      t.string :currency, null: false, limit: 3
      t.date :date, null: false
      t.decimal :rate, precision: 14, scale: 4, null: false
      t.date :source_date, null: false
      t.boolean :fallback, null: false, default: false
      t.string :source, null: false, default: "trm"
      t.timestamps
    end
    add_index :exchange_rates, [ :currency, :date ], unique: true
  end
end
