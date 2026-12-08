module Finanzas
  module Interactors
    module Cromo
      # ASC-7 (crear_o_editar_obligacion): con id edita; sin id edita la obligación activa con el mismo nombre o la
      # crea. Aplica las reglas del modelo (p. ej. la subcategoría Créditos exige una deuda ligada).
      class UpsertObligation
        FIELDS = %i[name amount due_day category_id subcategory_id active notes source_type source_id end_date].freeze

        def initialize(audit_repo: Finanzas::Repositories::AuditEventRepository.new,
                       query_repo: Finanzas::Repositories::CromoQueryRepository.new,
                       category_repo: Finanzas::Repositories::CategoryRepository.new,
                       obligation_repo: Finanzas::Repositories::RecurringObligationRepository.new,
                       refresh: Finanzas::Interactors::RefreshPlanStructureTotals.new)
          @audit_repo, @query_repo, @category_repo = audit_repo, query_repo, category_repo
          @obligation_repo, @refresh = obligation_repo, refresh
        end

        def call(account_id:, user_id:, attrs:)
          attrs = @category_repo.resolve_codes(attrs.to_h.symbolize_keys, account_id: account_id)
          if attrs[:debt_id].present?                     # atajo: ligar a una deuda
            raise Finanzas::CromoErrors::Invalid, "deuda no encontrada" unless @query_repo.debt_in_account?(attrs[:debt_id], account_id: account_id)

            attrs = attrs.merge(source_type: "Debt", source_id: attrs[:debt_id])
          end
          id = attrs[:id].presence || (attrs[:name].present? && @query_repo.obligation_id_by_name(attrs[:name], account_id: account_id))

          if id
            before = @audit_repo.snapshot("RecurringObligation", id, account_id: account_id)
            raise Finanzas::CromoErrors::NotFound, "obligación no encontrada" unless before

            changes = attrs.slice(*FIELDS).reject { |k, v| before[k.to_s].to_s == v.to_s }
            changes.delete(:name) if changes[:name].to_s.casecmp?(before["name"].to_s)
            @obligation_repo.update(id, changes, account_id: account_id) if changes.any?
            created = false
          else
            raise Finanzas::CromoErrors::Invalid, "para crear una obligación hacen falta nombre y monto" if attrs[:name].blank? || attrs[:amount].blank?

            before = nil
            id = @obligation_repo.create(attrs.slice(*FIELDS).compact.merge(user_id: user_id, account_id: account_id))[:id]
            created = true
          end
          refresh(account_id)
          { record_type: "RecurringObligation", record_id: id, before: before, created: created,
            after: @audit_repo.snapshot("RecurringObligation", id, account_id: account_id) }
        rescue Finanzas::Errors::InvalidTransaction, ActiveRecord::RecordInvalid, ArgumentError => e
          raise Finanzas::CromoErrors::Invalid, e.message
        end

        private

        def refresh(account_id)
          @refresh.call(account_id: account_id)
        rescue StandardError => e
          Rails.logger.warn("[Cromo::UpsertObligation] refresh_plan_totals failed: #{e.class}")
        end
      end
    end
  end
end
