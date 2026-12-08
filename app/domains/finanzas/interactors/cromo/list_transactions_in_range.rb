module Finanzas
  module Interactors
    module Cromo
      # ASC-7 (listar_transacciones): movimientos de cualquier rango de fechas, con filtros y paginados. En COP.
      class ListTransactionsInRange
        DEFAULT_PER_PAGE = 50
        MAX_PER_PAGE = 200
        MAX_RANGE_DAYS = 3 * 366

        def initialize(repo: Finanzas::Repositories::CromoQueryRepository.new,
                       category_repo: Finanzas::Repositories::CategoryRepository.new)
          @repo = repo
          @category_repo = category_repo
        end

        def call(account_id:, from:, to:, filters: {}, page: 1, per_page: DEFAULT_PER_PAGE)
          from, to = DateRange.parse!(from, to)
          filters = resolve_filter_codes(filters, account_id)
          rows = @repo.transactions_in_range(account_id: account_id, from: from, to: to, filters: filters)

          page = [ page.to_i, 1 ].max
          per_page = per_page.to_i.positive? ? [ per_page.to_i, MAX_PER_PAGE ].min : DEFAULT_PER_PAGE
          {
            data: rows.slice((page - 1) * per_page, per_page) || [],
            meta: { total: rows.size, page: page, per_page: per_page, total_pages: (rows.size.to_f / per_page).ceil,
                    has_next_page: page * per_page < rows.size, currency: "COP",
                    from: from.iso8601, to: to.iso8601 }
          }
        end

        private

        # category_code y subcategory_code a ids. Sin inferir la categoría desde la subcategoría: filtrar por una
        # subcategoría no debe esconder los movimientos que la usan bajo otra gaveta.
        def resolve_filter_codes(filters, account_id)
          filters = filters.dup
          if (code = filters.delete(:category_code)).present?
            filters[:category_id] ||= @category_repo.resolve_codes({ category_code: code }, account_id: account_id)[:category_id] ||
                                      raise(Finanzas::CromoErrors::Invalid, "categoría no encontrada")
          end
          if (code = filters.delete(:subcategory_code)).present?
            filters[:subcategory_id] ||= @category_repo.resolve_codes({ subcategory_code: code, category_id: filters[:category_id] },
                                                                      account_id: account_id)[:subcategory_id] ||
                                         raise(Finanzas::CromoErrors::Invalid, "subcategoría no encontrada")
          end
          filters
        end

        public

        # El rango de fechas de las lecturas: YYYY-MM-DD, from <= to, como mucho tres años.
        module DateRange
          def self.parse!(from, to)
            from = Date.iso8601(from.to_s)
            to = Date.iso8601(to.to_s)
            raise Finanzas::CromoErrors::Invalid, "from debe ser anterior o igual a to" if from > to
            raise Finanzas::CromoErrors::Invalid, "el rango no puede pasar de tres años" if (to - from) > MAX_RANGE_DAYS

            [ from, to ]
          rescue Date::Error
            raise Finanzas::CromoErrors::Invalid, "from y to deben ser fechas YYYY-MM-DD"
          end
        end
      end
    end
  end
end
