module Finanzas
  module Interactors
    module Cromo
      # ASC-7 (presupuesto): el presupuesto del mes por categoría (y por subcategoría si lo hay) contra lo gastado,
      # confirmado y pendiente. Una categoría con gasto y sin presupuesto sale con limit nil.
      class CompareBudgetWithSpending
        def initialize(budget_repo: Finanzas::Repositories::BudgetRepository.new,
                       repo: Finanzas::Repositories::CromoQueryRepository.new)
          @budget_repo = budget_repo
          @repo = repo
        end

        def call(account_id:, month:, year:)
          month, year = month.to_i, year.to_i
          raise Finanzas::CromoErrors::Invalid, "mes inválido" unless (1..12).cover?(month) && year.positive?

          budgets = @budget_repo.for_month(account_id: account_id, month: month, year: year)
          spent = @repo.expenses_for_month(account_id: account_id, month: month, year: year)
          spent_by_category = Hash.new(0)
          spent_by_subcategory = Hash.new(0)
          spent.each do |(category_id, subcategory_id), amount|
            spent_by_category[category_id] += amount.to_i
            spent_by_subcategory[[ category_id, subcategory_id ]] += amount.to_i
          end

          category_ids = (budgets.map { |b| b[:category_id] } + spent_by_category.keys).uniq
          categories = @repo.categories_by_id(category_ids)
          subcategories = @repo.subcategories_by_id(budgets.map { |b| b[:subcategory_id] })

          rows = category_ids.map do |category_id|
            category = categories[category_id]
            category_budget = budgets.find { |b| b[:category_id] == category_id && b[:subcategory_id].nil? }
            limit = category_budget&.dig(:amount_limit)
            used = spent_by_category[category_id]
            {
              category_id: category_id, name: category&.name || "Sin categoría", code: category&.code,
              category_type: category&.category_type, limit: limit, spent: used, remaining: limit && (limit - used),
              subcategories: budgets.select { |b| b[:category_id] == category_id && b[:subcategory_id] }.map do |b|
                sub_used = spent_by_subcategory[[ category_id, b[:subcategory_id] ]]
                { subcategory_id: b[:subcategory_id], name: subcategories[b[:subcategory_id]]&.name,
                  limit: b[:amount_limit], spent: sub_used, remaining: b[:amount_limit].to_i - sub_used }
              end
            }
          end

          {
            month: month, year: year, currency: "COP",
            total_limit: rows.sum { |r| r[:limit].to_i }, total_spent: rows.sum { |r| r[:spent] },
            categories: rows.sort_by { |r| -r[:spent] }
          }
        end
      end
    end
  end
end
