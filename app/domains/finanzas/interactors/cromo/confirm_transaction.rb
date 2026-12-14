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

        def call(account_id:, id:, acknowledge_possible_transfer: false)
          before = @audit_repo.snapshot("Transaction", id, account_id: account_id)
          raise Finanzas::CromoErrors::NotFound, "movimiento no encontrado" unless before
          if before["status"] == ::Transaction::TRANSFER_STATUS
            raise Finanzas::CromoErrors::Invalid, "ese movimiento es parte de un traslado; no se confirma como ingreso o gasto"
          end

          unless before["status"] == "confirmed"
            @update.call(id: id, account_id: account_id, status: "confirmed",
                         acknowledge_possible_transfer: acknowledge_possible_transfer)
          end
          { record_type: "Transaction", record_id: id, before: before,
            after: @audit_repo.snapshot("Transaction", id, account_id: account_id) }
        end
      end
    end
  end
end
