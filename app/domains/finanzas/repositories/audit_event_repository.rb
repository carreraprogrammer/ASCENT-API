module Finanzas
  module Repositories
    # ASC-7: la auditoría de las escrituras del cromo, y las fotos (antes/después) de los registros que tocan.
    class AuditEventRepository
      # Lo que no entra en la foto: marcas de tiempo, análisis del agente y metadata (puede traer el texto del correo).
      SNAPSHOT_EXCLUDED = %w[created_at updated_at ai_analysis metadata].freeze
      MODELS = {
        "Transaction" => ::Transaction,
        "Debt" => ::Debt,
        "RecurringObligation" => ::RecurringObligation,
        "Budget" => ::Budget,
        # ASC-6: cuentas de dinero, saldos iniciales y traslados.
        "FinancialAccount" => ::FinancialAccount,
        "BalanceAdjustment" => ::BalanceAdjustment,
        "AccountTransfer" => ::AccountTransfer
      }.freeze

      def transaction(&block)
        ::AuditEvent.transaction(requires_new: true, &block)
      end

      def find_by_key(account_id:, idempotency_key:)
        return nil if idempotency_key.blank?

        ::AuditEvent.find_by(account_id: account_id, idempotency_key: idempotency_key)
      end

      def create!(attrs)
        ::AuditEvent.create!(attrs)
      end

      # La foto de un registro de la cuenta, o nil si no existe en ella. full: true la guarda completa (metadata
      # incluida): es la copia que permite rehacer un registro que una conversión reemplaza.
      def snapshot(record_type, id, account_id:, full: false)
        return nil if id.blank?

        record = MODELS.fetch(record_type).find_by(id: id, account_id: account_id)
        return nil unless record

        full ? record.attributes.as_json : record.attributes.except(*SNAPSHOT_EXCLUDED).as_json
      end
    end
  end
end
