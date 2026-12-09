module Finanzas
  module Presenters
    # ASC-10: ingresos extraordinarios esperados.
    class ExpectedIncomePresenter
      def self.collection(rows)
        { data: rows.map { |row| resource(row) } }
      end

      def self.single(row)
        { data: resource(row) }
      end

      def self.resource(row)
        {
          id: row[:id].to_s,
          type: "expected_incomes",
          attributes: row.except(:id).merge(date: row[:date].iso8601)
        }
      end
    end
  end
end
