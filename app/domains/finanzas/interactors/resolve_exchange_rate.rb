module Finanzas
  module Interactors
    # ASC-6: tasa COP por unidad de `currency` para una fecha. Fuente: TRM de datos.gov.co,
    # cacheada por día. Si ese día no tiene TRM publicada se usa la del último día hábil y
    # queda anotado (fallback: true, source_date). Si la fuente no responde se usa la última
    # TRM en caché (también fallback). Sin fuente ni caché: ExchangeRateUnavailable.
    class ResolveExchangeRate
      COLOMBIA_OFFSET = -5 * 3600

      def initialize(client: Finanzas::Gateways::TrmClient.new, repo: Finanzas::Repositories::ExchangeRateRepository.new)
        @client = client
        @repo   = repo
      end

      def call(currency:, date: nil)
        currency = currency.to_s.upcase
        date = (date.presence || today).to_date
        return main_currency_rate(date) if currency == FinancialAccount::MAIN_CURRENCY
        unless currency == "USD"
          raise Finanzas::Errors::CurrencyError.new("Moneda no soportada: #{currency}", code: "unsupported_currency")
        end

        cached = @repo.find(currency: currency, date: date)
        return cached if cached

        row = @client.latest_on_or_before(date)
        return from_cache_fallback(currency, date) unless row

        fallback = row[:valid_to] < date
        result = {
          currency: currency, rate: row[:rate].to_f, rate_date: date.iso8601,
          source_date: row[:valid_from].iso8601, fallback: fallback, source: "trm"
        }
        # Un fallback de hoy o del futuro puede corregirse cuando se publique la TRM: no se cachea.
        return result if fallback && date >= today

        @repo.store(currency: currency, date: date, rate: row[:rate], source_date: row[:valid_from], fallback: fallback)
      end

      private

      def main_currency_rate(date)
        { currency: FinancialAccount::MAIN_CURRENCY, rate: 1.0, rate_date: date.iso8601,
          source_date: date.iso8601, fallback: false, source: "main_currency" }
      end

      def from_cache_fallback(currency, date)
        cached = @repo.latest_on_or_before(currency: currency, date: date)
        raise Finanzas::Errors::ExchangeRateUnavailable, "No hay TRM disponible para #{currency} en #{date}" unless cached

        cached.merge(rate_date: date.iso8601, fallback: true)
      end

      def today
        (Time.now.utc + COLOMBIA_OFFSET).to_date
      end
    end
  end
end
