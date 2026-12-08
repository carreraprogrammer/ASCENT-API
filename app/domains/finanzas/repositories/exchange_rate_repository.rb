module Finanzas
  module Repositories
    # ASC-6: caché diaria de tasas de cambio (tabla exchange_rates).
    class ExchangeRateRepository
      def find(currency:, date:)
        record = ::ExchangeRate.find_by(currency: currency, date: date)
        record && to_h(record)
      end

      def latest_on_or_before(currency:, date:)
        record = ::ExchangeRate.where(currency: currency).where("date <= ?", date).order(date: :desc).first
        record && to_h(record)
      end

      def store(currency:, date:, rate:, source_date:, fallback:, source: "trm")
        record = ::ExchangeRate.find_or_initialize_by(currency: currency, date: date)
        record.update!(rate: rate, source_date: source_date, fallback: fallback, source: source)
        to_h(record)
      rescue ActiveRecord::RecordNotUnique
        find(currency: currency, date: date)
      end

      private

      def to_h(record)
        {
          currency: record.currency,
          rate: record.rate.to_f,
          rate_date: record.date.iso8601,
          source_date: record.source_date.iso8601,
          fallback: record.fallback,
          source: record.source
        }
      end
    end
  end
end
