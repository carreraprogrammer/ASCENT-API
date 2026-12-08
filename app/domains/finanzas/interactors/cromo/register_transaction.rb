module Finanzas
  module Interactors
    module Cromo
      # ASC-7 (registrar_gasto y registrar_ingreso): crea un movimiento confirmado con las reglas de la app
      # (CreateTransaction). Con llave de idempotencia, el movimiento lleva source_event_id "cromo:<llave>", así ni una
      # carrera puede duplicarlo.
      class RegisterTransaction
        FIELDS = %i[date concept amount category_id subcategory_id category_code subcategory_code payment_source
                    income_source_id debt_id recurring_obligation_id].freeze

        def initialize(audit_repo: Finanzas::Repositories::AuditEventRepository.new,
                       category_repo: Finanzas::Repositories::CategoryRepository.new,
                       create: Finanzas::Interactors::CreateTransaction.new)
          @audit_repo = audit_repo
          @category_repo = category_repo
          @create = create
        end

        def call(account_id:, user_id:, transaction_type:, attrs:, idempotency_key: nil)
          attrs = attrs.to_h.symbolize_keys.slice(*FIELDS).compact_blank
          raise Finanzas::CromoErrors::Invalid, "faltan fecha, concepto o monto" unless attrs.values_at(:date, :concept, :amount).all?
          raise Finanzas::CromoErrors::Invalid, "el monto debe ser positivo" unless attrs[:amount].to_i.positive?

          attrs = @category_repo.resolve_codes(attrs, account_id: account_id)
          metadata = { "origin" => "cromo" }
          metadata["source_event_id"] = "cromo:#{idempotency_key}" if idempotency_key.present?
          txn = @create.call(user_id: user_id, account_id: account_id, transaction_type: transaction_type,
                             source: "manual", status: "confirmed", metadata: metadata,
                             **attrs.merge(amount: attrs[:amount].to_i, concept: attrs[:concept].to_s.strip.first(200)))
          { record_type: "Transaction", record_id: txn.id, before: nil, created: true,
            after: @audit_repo.snapshot("Transaction", txn.id, account_id: account_id) }
        rescue Finanzas::Errors::DuplicateTransaction => e
          after = @audit_repo.snapshot("Transaction", e.existing_id, account_id: account_id)
          { record_type: "Transaction", record_id: e.existing_id, before: after, after: after }
        rescue Finanzas::Errors::InvalidTransaction => e
          raise Finanzas::CromoErrors::Invalid, e.message
        end
      end
    end
  end
end
