module Finanzas
  module Repositories
    # ASC-7: lecturas del cromo que no caben en los repos de la app: movimientos por rango de fechas (no solo un mes)
    # con su clasificación y vínculos, y búsquedas por nombre para la idempotencia natural de crear_o_editar_*.
    class CromoQueryRepository
      DATE_ISO      = /\A(\d{4})-(\d{2})-(\d{2})\z/
      DATE_DDMMYYYY = %r{\A(\d{2})/(\d{2})/(\d{4})\z}
      DATE_DDMM     = %r{\A(\d{2})/(\d{2})\z}
      TIME          = /\A\d{1,2}:\d{2}(:\d{2})?\z/
      INCLUDES = (%i[category subcategory debt recurring_obligation income_source] +
                  (::Transaction.reflect_on_association(:financial_account) ? %i[financial_account] : [])).freeze

      # Movimientos de la cuenta entre from y to (Date, inclusive), del más reciente al más antiguo.
      # Filtra primero por los meses del rango en SQL y luego por el día, porque la fecha es un string
      # (ISO, DD/MM/YYYY o DD/MM según la época del registro).
      def transactions_in_range(account_id:, from:, to:, filters: {})
        scope = ::Transaction.includes(*INCLUDES)
                             .where(account_id: account_id)
                             .where("(year * 100 + month) BETWEEN ? AND ?", from.year * 100 + from.month,
                                    to.year * 100 + to.month)
        scope = apply_filters(scope, filters)

        scope.map { |record| row(record) }
             .select { |r| r[:date] >= from && r[:date] <= to }
             .sort_by { |r| [ r[:date], r[:created_at] ] }
             .reverse
      end

      # ASC-14: un movimiento de la cuenta con su clasificación y el razonamiento guardado (metadata), o nil. La
      # metadata completa no sale: solo classification_reasoning.
      def transaction_for_reading(id, account_id:)
        record = ::Transaction.includes(:category, :subcategory).find_by(id: id, account_id: account_id)
        return nil unless record

        meta = record.metadata.is_a?(Hash) ? record.metadata : {}
        reasoning = meta["classification_reasoning"]
        {
          id: record.id.to_s,
          concept: record.concept,
          amount: record.amount,
          date: parse_date(record).iso8601,
          transaction_type: record.transaction_type,
          category: record.category && { id: record.category.id, code: record.category.code, name: record.category.name },
          subcategory: record.subcategory && { id: record.subcategory.id, code: record.subcategory.code,
                                               name: record.subcategory.name },
          classification_reasoning: reasoning.is_a?(String) && reasoning.present? ? reasoning : nil
        }
      end

      # Gasto del mes (confirmado y pendiente) por categoría y subcategoría.
      def expenses_for_month(account_id:, month:, year:)
        ::Transaction.where(account_id: account_id, month: month, year: year, transaction_type: "expense",
                            status: ::Transaction::COUNTED_STATUSES)
                     .group(:category_id, :subcategory_id)
                     .sum(:amount)
      end

      def categories_by_id(ids)
        ::Category.where(id: ids.compact.uniq).index_by(&:id)
      end

      def subcategories_by_id(ids)
        ::Subcategory.where(id: ids.compact.uniq).index_by(&:id)
      end

      def category_visible?(id, account_id:)
        ::Category.where(id: id).where("account_id = ? OR user_id IS NULL", account_id).exists?
      end

      def subcategory_exists?(id)
        ::Subcategory.exists?(id: id)
      end

      def debt_in_account?(id, account_id:)
        ::Debt.exists?(id: id, account_id: account_id)
      end

      def debt_id_by_name(name, account_id:)
        ::Debt.where(account_id: account_id).where("LOWER(name) = ?", name.to_s.strip.downcase).order(:id).pick(:id)
      end

      def obligation_id_by_name(name, account_id:)
        ::RecurringObligation.where(account_id: account_id, active: true)
                             .where("LOWER(name) = ?", name.to_s.strip.downcase).order(:id).pick(:id)
      end

      def income_source_id_by_name(name, account_id:)
        ::IncomeSource.where(account_id: account_id).where("LOWER(name) = ?", name.to_s.strip.downcase).order(:id).pick(:id)
      end

      def income_source_payment_days(id, account_id:)
        ::IncomeSourceSchedule.where(income_source_id: ::IncomeSource.where(id: id, account_id: account_id).select(:id))
                              .reorder(:ordinal).pluck(:expected_day_to)
      end

      def obligation(id, account_id:)
        ::RecurringObligation.find_by(id: id, account_id: account_id)
      end

      def obligation_in_account?(id, account_id:)
        ::RecurringObligation.exists?(id: id, account_id: account_id)
      end

      # ASC-14: pagos ligados a obligaciones (gastos contados) con su fecha real y el período guardado, si lo tienen.
      # [{ id:, obligation_id:, date: Date, period: String | nil }]
      def obligation_payments(account_id:, obligation_ids:)
        return [] if obligation_ids.blank?

        ::Transaction.where(account_id: account_id, recurring_obligation_id: obligation_ids,
                            status: ::Transaction::COUNTED_STATUSES)
                     .map do |t|
          { id: t.id, obligation_id: t.recurring_obligation_id, date: parse_date(t), period: t.obligation_period.presence }
        end
      end

      # ASC-14: ingresos contados ligados a una fuente entre from y to (Date, inclusive): [{ source_id:, date: }].
      def income_receipts(account_id:, source_ids:, from:, to:)
        return [] if source_ids.blank?

        ::Transaction.where(account_id: account_id, income_source_id: source_ids, transaction_type: "income",
                            status: ::Transaction::COUNTED_STATUSES)
                     .where("(year * 100 + month) BETWEEN ? AND ?", from.year * 100 + from.month, to.year * 100 + to.month)
                     .map { |t| { source_id: t.income_source_id, date: parse_date(t) } }
                     .select { |r| r[:date] >= from && r[:date] <= to }
      end

      def financial_account_id_by_name(name, account_id:)
        ::FinancialAccount.where(account_id: account_id).where("LOWER(name) = ?", name.to_s.strip.downcase).pick(:id)
      end

      # La fecha real de un movimiento a partir de su foto (date, year, month).
      def date_of(snapshot)
        record = ::Transaction.new(date: snapshot["date"], year: snapshot["year"], month: snapshot["month"])
        parse_date(record)
      end

      def budget_id(account_id:, month:, year:, category_id:, subcategory_id:)
        ::Budget.where(account_id: account_id, month: month, year: year, category_id: category_id,
                       subcategory_id: subcategory_id.presence).pick(:id)
      end

      private

      def apply_filters(scope, filters)
        scope = scope.where(transaction_type: filters[:transaction_type]) if filters[:transaction_type].present?
        scope = scope.where(status: filters[:status]) if filters[:status].present?
        scope = scope.where(category_id: filters[:category_id]) if filters[:category_id].present?
        scope = scope.where(subcategory_id: filters[:subcategory_id]) if filters[:subcategory_id].present?
        scope = scope.where(payment_source: filters[:payment_source]) if filters[:payment_source].present?
        if filters[:q].present?
          query = "%#{ActiveRecord::Base.sanitize_sql_like(filters[:q].to_s.strip.downcase)}%"
          scope = scope.where("LOWER(concept) LIKE :q OR LOWER(COALESCE(product, '')) LIKE :q", q: query)
        end
        scope
      end

      def row(record)
        {
          id: record.id.to_s,
          date: parse_date(record),
          time: time_of(record),
          amount: record.amount,
          concept: record.concept,
          transaction_type: record.transaction_type,
          status: record.status,
          payment_source: record.payment_source,
          credit_card_status: record.credit_card_status,
          category: record.category && { id: record.category.id, code: record.category.code,
                                         name: record.category.name, category_type: record.category.category_type },
          subcategory: record.subcategory && { id: record.subcategory.id, code: record.subcategory.code,
                                               name: record.subcategory.name },
          debt: record.debt && { id: record.debt.id, name: record.debt.name },
          recurring_obligation: record.recurring_obligation && { id: record.recurring_obligation.id,
                                                                 name: record.recurring_obligation.name },
          income_source: record.income_source && { id: record.income_source.id, name: record.income_source.name },
          source: record.source,
          created_at: record.created_at
        }.merge(money_fields(record))
      end

      # ASC-6: moneda, monto nativo y cuenta de dinero del movimiento, si el modelo ya los tiene. Sin cuenta, el
      # movimiento es de la cuenta por defecto (Principal, COP).
      def money_fields(record)
        return { currency: "COP" } unless record.has_attribute?(:currency)

        fa = record.respond_to?(:financial_account) ? record.financial_account : nil
        {
          currency: record.currency.presence || "COP",
          original_amount: record.original_amount&.to_f,
          financial_account: fa && { id: fa.id, name: fa.name, currency: fa.currency }
        }
      end

      # La fecha real del movimiento. DD/MM toma el año de la columna year; un formato raro cae al 1 de su mes.
      def parse_date(record)
        str = record.date.to_s.strip
        if (m = str.match(DATE_ISO))
          Date.new(m[1].to_i, m[2].to_i, m[3].to_i)
        elsif (m = str.match(DATE_DDMMYYYY))
          Date.new(m[3].to_i, m[2].to_i, m[1].to_i)
        elsif (m = str.match(DATE_DDMM))
          Date.new(record.year.to_i, m[2].to_i, m[1].to_i)
        else
          Date.new(record.year.to_i, record.month.to_i, 1)
        end
      rescue Date::Error
        Date.new(record.year.to_i, record.month.to_i, 1)
      end

      # La hora, solo si el registro la trae (metadata time u hora con formato HH:MM).
      def time_of(record)
        meta = record.metadata.is_a?(Hash) ? record.metadata : {}
        value = (meta["time"] || meta["hora"]).to_s.strip
        value.match?(TIME) ? value : nil
      end
    end
  end
end
