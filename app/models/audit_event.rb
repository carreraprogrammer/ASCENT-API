# ASC-7: una escritura hecha por una herramienta del cromo. Solo se crea; nunca se edita ni se borra desde la API.
class AuditEvent < ApplicationRecord
  validates :account_id, :actor, :tool, presence: true
  validates :idempotency_key, uniqueness: { scope: :account_id }, allow_nil: true

  def readonly?
    persisted? || super
  end
end
