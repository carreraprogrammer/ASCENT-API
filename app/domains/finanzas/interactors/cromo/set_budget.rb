module Finanzas
  module Interactors
    module Cromo
      # ASC-7 (fijar_presupuesto): el presupuesto de un mes para una categoría (o una subcategoría dentro de ella).
      # Es un upsert: fijar el mismo valor otra vez no cambia nada.
      class SetBudget
        def initialize(audit_repo: Finanzas::Repositories::AuditEventRepository.new,
                       query_repo: Finanzas::Repositories::CromoQueryRepository.new,
                       category_repo: Finanzas::Repositories::CategoryRepository.new,
                       budget_repo: Finanzas::Repositories::BudgetRepository.new)
          @audit_repo, @query_repo, @category_repo, @budget_repo = audit_repo, query_repo, category_repo, budget_repo
        end

        def call(account_id:, user_id:, attrs:)
          attrs = @category_repo.resolve_codes(attrs.to_h.symbolize_keys, account_id: account_id)
          month, year, limit = attrs[:month].to_i, attrs[:year].to_i, attrs[:amount_limit]
          raise Finanzas::CromoErrors::Invalid, "mes inválido" unless (1..12).cover?(month) && year.positive?
          raise Finanzas::CromoErrors::Invalid, "el presupuesto no puede ser negativo" if limit.blank? || limit.to_i.negative?
          unless attrs[:category_id] && @query_repo.category_visible?(attrs[:category_id], account_id: account_id)
            raise Finanzas::CromoErrors::Invalid, "categoría no encontrada"
          end

          lookup = { account_id: account_id, month: month, year: year, category_id: attrs[:category_id].to_i,
                     subcategory_id: attrs[:subcategory_id].presence&.to_i }
          before_id = @query_repo.budget_id(**lookup)
          before = before_id && @audit_repo.snapshot("Budget", before_id, account_id: account_id)
          unless before && before["amount_limit"].to_i == limit.to_i
            @budget_repo.upsert_bulk(user_id: user_id, account_id: account_id, month: month, year: year,
                                     budgets: [ { category_id: lookup[:category_id], subcategory_id: lookup[:subcategory_id],
                                                  amount_limit: limit.to_i } ])
          end
          id = @query_repo.budget_id(**lookup)
          { record_type: "Budget", record_id: id, before: before, created: before.nil?,
            after: @audit_repo.snapshot("Budget", id, account_id: account_id) }
        rescue Finanzas::Errors::InvalidTransaction => e
          raise Finanzas::CromoErrors::Invalid, e.message
        end
      end
    end
  end
end
