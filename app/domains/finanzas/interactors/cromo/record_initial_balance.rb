module Finanzas
  module Interactors
    module Cromo
      # ASC-7 (registrar_saldo_inicial, sobre ASC-6): el saldo inicial de una cuenta como balance_adjustment
      # (nunca una transacción: no toca ingresos, gastos ni presupuestos). Con llave, el ajuste lleva
      # client_key "cromo:<llave>" y repetirlo no crea otro.
      class RecordInitialBalance
        def initialize(audit_repo: Finanzas::Repositories::AuditEventRepository.new,
                       manage: Finanzas::Interactors::ManageFinancialAccounts.new)
          @audit_repo, @manage = audit_repo, manage
        end

        def call(account_id:, financial_account_id:, attrs:, idempotency_key: nil)
          attrs = attrs.to_h.symbolize_keys
          raise Finanzas::CromoErrors::Invalid, "falta el monto" if attrs[:amount].blank?

          adjustment = @manage.record_initial_balance(
            account_id: account_id, financial_account_id: financial_account_id, amount: attrs[:amount],
            date: attrs[:date].presence, description: attrs[:description].presence,
            client_key: idempotency_key.present? ? "cromo:#{idempotency_key}" : nil
          )
          after = @audit_repo.snapshot("BalanceAdjustment", adjustment[:id], account_id: account_id)
          { record_type: "BalanceAdjustment", record_id: adjustment[:id], before: adjustment[:created] ? nil : after,
            after: after, created: adjustment[:created] }
        rescue Finanzas::Errors::FinancialAccountNotFound
          raise Finanzas::CromoErrors::NotFound, "cuenta no encontrada"
        end
      end
    end
  end
end
