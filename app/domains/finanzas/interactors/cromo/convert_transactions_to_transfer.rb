module Finanzas
  module Interactors
    module Cromo
      # ASC-7 (convertir_en_traslado de movimientos, sobre ASC-6): un traslado entre cuentas propias que quedó
      # registrado como gasto (y a veces también como ingreso, p. ej. Davivienda → Nu) se reemplaza por un traslado
      # con los montos reales. Los movimientos originales salen de las estadísticas: se quitan en la misma transacción
      # de base de datos, y su copia completa (metadata incluida) queda en la auditoría para poder rehacerlos.
      #
      # Reglas: uno o dos movimientos; si son dos, un gasto y un ingreso. No se convierte un movimiento ligado a una
      # deuda, obligación, bolsillo o meta (primero se desvincula con reclasificar_transaccion). Idempotente por
      # naturaleza: convertir otra vez los mismos movimientos devuelve el traslado ya creado.
      class ConvertTransactionsToTransfer
        LINKS = %w[debt_id recurring_obligation_id sinking_fund_id savings_goal_id].freeze

        def initialize(audit_repo: Finanzas::Repositories::AuditEventRepository.new,
                       query_repo: Finanzas::Repositories::CromoQueryRepository.new,
                       accounts: Finanzas::Repositories::FinancialAccountRepository.new,
                       transfers: Finanzas::Repositories::AccountTransferRepository.new,
                       create: Finanzas::Interactors::CreateAccountTransfer.new,
                       destroy: Finanzas::Interactors::DestroyTransaction.new)
          @audit_repo, @query_repo, @accounts, @transfers = audit_repo, query_repo, accounts, transfers
          @create, @destroy = create, destroy
        end

        def call(account_id:, user_id:, attrs:)
          attrs = attrs.to_h.symbolize_keys
          ids = Array(attrs[:transaction_ids]).map(&:to_i).select(&:positive?).uniq.sort
          raise Finanzas::CromoErrors::Invalid, "pasa uno o dos movimientos" unless (1..2).cover?(ids.size)

          client_key = "cromo:convert:#{ids.join('-')}"
          existing = @transfers.find_by_client_key(account_id: account_id, client_key: client_key)
          if existing
            same = @audit_repo.snapshot("AccountTransfer", existing[:id], account_id: account_id)
            return { record_type: "AccountTransfer", record_id: existing[:id], before: same, after: same }
          end

          originals = ids.map do |id|
            @audit_repo.snapshot("Transaction", id, account_id: account_id, full: true) ||
              raise(Finanzas::CromoErrors::NotFound, "movimiento no encontrado")
          end
          validate!(originals)

          expense = originals.find { |t| t["transaction_type"] == "expense" }
          income = originals.find { |t| t["transaction_type"] == "income" }
          base = expense || income
          default_id = @accounts.ensure_default!(account_id: account_id)[:id]
          transfer = @create.call(
            user_id: user_id, account_id: account_id, client_key: client_key,
            from_account_id: attrs[:from_account_id].presence || (attrs[:from_currency].blank? && expense ? expense["financial_account_id"] || default_id : nil),
            from_currency: attrs[:from_currency].presence,
            to_account_id: attrs[:to_account_id].presence || (attrs[:to_currency].blank? && income ? income["financial_account_id"] || default_id : nil),
            to_currency: attrs[:to_currency].presence,
            from_amount: attrs[:from_amount].presence || native(base),
            to_amount: attrs[:to_amount].presence || (expense && income ? native(income) : nil),
            fee_amount: attrs[:fee_amount].presence, date: @query_repo.date_of(base).iso8601,
            description: attrs[:description].presence || base["concept"]
          )
          ids.each { |id| @destroy.call(id: id, account_id: account_id) }

          { record_type: "AccountTransfer", record_id: transfer[:id], before: { "transactions" => originals },
            after: @audit_repo.snapshot("AccountTransfer", transfer[:id], account_id: account_id), created: true }
        rescue Finanzas::Errors::FinancialAccountNotFound
          raise Finanzas::CromoErrors::NotFound, "cuenta no encontrada"
        end

        private

        def validate!(originals)
          if originals.size == 2 && originals.map { |t| t["transaction_type"] }.sort != %w[expense income]
            raise Finanzas::CromoErrors::Invalid, "con dos movimientos, uno debe ser el gasto y otro el ingreso"
          end
          return unless originals.any? { |t| LINKS.any? { |link| t[link].present? } }

          raise Finanzas::CromoErrors::Invalid,
                "un movimiento está ligado a una deuda, obligación, bolsillo o meta: desvincúlalo primero"
        end

        # El monto en la moneda del movimiento (original_amount si es de otra moneda; si no, el monto en COP).
        def native(snapshot)
          snapshot["original_amount"].presence || snapshot["amount"]
        end
      end
    end
  end
end
