module Finanzas
  module Interactors
    module Cromo
      # ASC-7 (convertir_en_traslado, traslado nuevo, sobre ASC-6): un traslado entre cuentas propias con los dos
      # montos reales (CreateAccountTransfer). No es ingreso ni gasto. Con llave, client_key "cromo:<llave>".
      class CreateTransfer
        FIELDS = %i[from_account_id from_currency to_account_id to_currency from_amount to_amount fee_amount date
                    description].freeze

        def initialize(audit_repo: Finanzas::Repositories::AuditEventRepository.new,
                       create: Finanzas::Interactors::CreateAccountTransfer.new)
          @audit_repo, @create = audit_repo, create
        end

        def call(account_id:, user_id:, attrs:, idempotency_key: nil)
          attrs = attrs.to_h.symbolize_keys.slice(*FIELDS).compact_blank
          transfer = @create.call(user_id: user_id, account_id: account_id,
                                  client_key: idempotency_key.present? ? "cromo:#{idempotency_key}" : nil, **attrs)
          after = @audit_repo.snapshot("AccountTransfer", transfer[:id], account_id: account_id)
          { record_type: "AccountTransfer", record_id: transfer[:id], before: transfer[:created] ? nil : after,
            after: after, created: transfer[:created] }
        rescue Finanzas::Errors::FinancialAccountNotFound
          raise Finanzas::CromoErrors::NotFound, "cuenta no encontrada"
        end
      end
    end
  end
end
