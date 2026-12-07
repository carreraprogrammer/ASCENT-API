module Finanzas
  module Interactors
    module Cromo
      # ASC-7 (confirmar_transaccion): pasa un movimiento de pending a confirmed. Si ya estaba confirmado no cambia nada.
      class ConfirmTransaction
        def initialize(audit_repo: Finanzas::Repositories::AuditEventRepository.new,
                       update: Finanzas::Interactors::UpdateTransaction.new)
          @audit_repo = audit_repo
          @update = update
        end

        def call(account_id:, id:)
          before = @audit_repo.snapshot("Transaction", id, account_id: account_id)
          raise Finanzas::CromoErrors::NotFound, "movimiento no encontrado" unless before

          @update.call(id: id, account_id: account_id, status: "confirmed") unless before["status"] == "confirmed"
          { record_type: "Transaction", record_id: id, before: before,
            after: @audit_repo.snapshot("Transaction", id, account_id: account_id) }
        end
      end
    end
  end
end
