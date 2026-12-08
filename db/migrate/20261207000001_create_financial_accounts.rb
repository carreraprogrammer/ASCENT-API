# ASC-6: cuentas de dinero con moneda (COP por defecto) y tipo activo/pasivo.
# No confundir con `accounts`, que es el tenant. Migración aditiva: no crea ni toca datos;
# la cuenta "Principal" de cada tenant se crea sola la primera vez que se usa.
class CreateFinancialAccounts < ActiveRecord::Migration[8.0]
  def change
    create_table :financial_accounts do |t|
      t.references :account, null: false, foreign_key: true
      t.string :name, null: false
      t.string :currency, null: false, default: "COP", limit: 3
      t.string :kind, null: false, default: "asset" # asset | liability (tarjeta: ticket aparte)
      t.string :institution
      t.boolean :is_default, null: false, default: false
      t.datetime :archived_at
      t.jsonb :metadata, null: false, default: {}
      t.timestamps
    end
    add_index :financial_accounts, [ :account_id, :name ], unique: true
    add_index :financial_accounts, :account_id, unique: true, where: "is_default", name: "index_financial_accounts_one_default"
  end
end
