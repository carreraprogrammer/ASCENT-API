module Finanzas
  module Interactors
    module Cromo
      # ASC-7 (crear_o_editar_deuda): con id edita esa deuda; sin id edita la deuda de la cuenta con el mismo nombre
      # (sin distinguir mayúsculas) o, si no hay, la crea. Así repetir la llamada no duplica la deuda.
      class UpsertDebt
        CREATE_FIELDS = %i[name debt_type original_amount current_balance monthly_payment interest_rate status
                           payoff_date notes].freeze
        UPDATE_FIELDS = %i[name current_balance monthly_payment interest_rate status payoff_date notes].freeze

        def initialize(audit_repo: Finanzas::Repositories::AuditEventRepository.new,
                       query_repo: Finanzas::Repositories::CromoQueryRepository.new,
                       debt_repo: Finanzas::Repositories::DebtRepository.new,
                       update: Finanzas::Interactors::UpdateDebt.new,
                       refresh: Finanzas::Interactors::RefreshPlanStructureTotals.new)
          @audit_repo, @query_repo, @debt_repo, @update, @refresh = audit_repo, query_repo, debt_repo, update, refresh
        end

        def call(account_id:, user_id:, attrs:)
          attrs = attrs.to_h.symbolize_keys
          id = attrs[:id].presence || (attrs[:name].present? && @query_repo.debt_id_by_name(attrs[:name], account_id: account_id))

          if id
            before = @audit_repo.snapshot("Debt", id, account_id: account_id)
            raise Finanzas::CromoErrors::NotFound, "deuda no encontrada" unless before

            changes = attrs.slice(*UPDATE_FIELDS).reject { |k, v| before[k.to_s].to_s == v.to_s }
            changes.delete(:name) if changes[:name].to_s.casecmp?(before["name"].to_s)
            @update.call(id: id, account_id: account_id, attrs: changes) if changes.any?
            created = false
          else
            raise Finanzas::CromoErrors::Invalid, "para crear una deuda hace falta el nombre" if attrs[:name].blank?

            before = nil
            id = @debt_repo.create(attrs.slice(*CREATE_FIELDS).compact.merge(user_id: user_id, account_id: account_id))[:id]
            created = true
          end
          refresh(account_id)
          { record_type: "Debt", record_id: id, before: before, created: created,
            after: @audit_repo.snapshot("Debt", id, account_id: account_id) }
        rescue Finanzas::Errors::InvalidTransaction, ActiveRecord::RecordInvalid, ArgumentError => e
          raise Finanzas::CromoErrors::Invalid, e.message
        end

        private

        def refresh(account_id)
          @refresh.call(account_id: account_id)
        rescue StandardError => e
          Rails.logger.warn("[Cromo::UpsertDebt] refresh_plan_totals failed: #{e.class}")
        end
      end
    end
  end
end
