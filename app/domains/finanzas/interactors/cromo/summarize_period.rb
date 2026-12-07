module Finanzas
  module Interactors
    module Cromo
      # ASC-7 (resumen_periodo): totales de ingreso y gasto, y gasto por gaveta (categoría) y subcategoría, para
      # cualquier rango. Confirmado y pendiente por separado (regla de Daniel: nada queda en pending).
      class SummarizePeriod
        def initialize(repo: Finanzas::Repositories::CromoQueryRepository.new)
          @repo = repo
        end

        def call(account_id:, from:, to:)
          from, to = ListTransactionsInRange::DateRange.parse!(from, to)
          # Los movimientos convertidos en traslado (status transfer) no son ingreso ni gasto.
          rows = @repo.transactions_in_range(account_id: account_id, from: from, to: to,
                                             filters: { status: ::Transaction::COUNTED_STATUSES })
          incomes, expenses = rows.partition { |r| r[:transaction_type] == "income" }

          {
            from: from.iso8601, to: to.iso8601, currency: "COP",
            income: totals(incomes),
            expense: totals(expenses),
            by_category: group(expenses, :category).map do |category, list|
              (category || { id: nil, code: nil, name: "Sin categoría", category_type: nil })
                .merge(totals(list))
                .merge(subcategories: group(list, :subcategory).map do |sub, sub_list|
                  (sub || { id: nil, code: nil, name: "Sin subcategoría" }).merge(totals(sub_list))
                end.sort_by { |s| -s[:total] })
            end.sort_by { |c| -c[:total] },
            income_by_source: group(incomes, :income_source).map do |source, list|
              (source || { id: nil, name: "Sin fuente" }).merge(totals(list))
            end.sort_by { |s| -s[:total] }
          }
        end

        private

        def group(rows, key)
          rows.group_by { |r| r[key] }
        end

        def totals(rows)
          confirmed = rows.select { |r| r[:status] == "confirmed" }.sum { |r| r[:amount].to_i }
          pending = rows.select { |r| r[:status] == "pending" }.sum { |r| r[:amount].to_i }
          { total: confirmed + pending, confirmed: confirmed, pending: pending, count: rows.size }
        end
      end
    end
  end
end
