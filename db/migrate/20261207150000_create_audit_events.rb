# ASC-7: auditoría de las escrituras que llegan por las herramientas del cromo (MCP).
# Quién (actor = sub del token del cerebro, client_id y service account), cuándo, qué herramienta, sobre qué registro,
# el antes y el después, y la llave de idempotencia con la huella de la petición para repetirla sin duplicar.
class CreateAuditEvents < ActiveRecord::Migration[8.0]
  def change
    create_table :audit_events do |t|
      t.bigint :account_id, null: false
      t.bigint :service_account_id
      t.string :actor, null: false
      t.string :client_id
      t.string :tool, null: false
      t.string :record_type
      t.string :record_id
      t.jsonb :before
      t.jsonb :after
      t.string :idempotency_key
      t.string :request_fingerprint
      t.integer :response_status
      t.timestamps
    end
    add_index :audit_events, [ :account_id, :created_at ]
    add_index :audit_events, [ :record_type, :record_id ]
    add_index :audit_events, [ :account_id, :idempotency_key ], unique: true, where: "idempotency_key IS NOT NULL"
  end
end
