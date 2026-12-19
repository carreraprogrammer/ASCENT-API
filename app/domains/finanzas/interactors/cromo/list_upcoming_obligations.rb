module Finanzas
  module Interactors
    module Cromo
      # ASC-14 (obligaciones_proximas): los vencimientos de las obligaciones vigentes entre from y from + days, sin los
      # períodos ya cubiertos por un pago, omitidos ni pausados. [{ id, name, amount, due_date, period }] por fecha.
      class ListUpcomingObligations
        DEFAULT_DAYS = 15
        MAX_DAYS = 366

        def initialize(query_repo: Finanzas::Repositories::CromoQueryRepository.new)
          @query_repo = query_repo
        end

        def call(account_id:, from: nil, days: nil)
          start = parse_from(from)
          span = parse_days(days)
          obligations = ::RecurringObligation.active.where(account_id: account_id).where.not(due_day: nil).to_a
          schedule = Finanzas::Interactors::ObligationSchedule.new(
            payments: @query_repo.obligation_payments(account_id: account_id, obligation_ids: obligations.map(&:id))
          )

          rows = obligations.flat_map do |obligation|
            schedule.pending(obligation, start, start + span).map do |due|
              { id: obligation.id, name: obligation.name, amount: obligation.amount.to_i, due_date: due[:date].iso8601,
                period: due[:period] }
            end
          end
          rows.sort_by { |r| [ r[:due_date], r[:id] ] }
        end

        private

        def parse_from(value)
          return (Time.now.utc - 5 * 3600).to_date if value.blank?

          Date.iso8601(value.to_s)
        rescue Date::Error
          raise Finanzas::CromoErrors::Invalid, "from debe ser YYYY-MM-DD"
        end

        def parse_days(value)
          return DEFAULT_DAYS if value.blank?

          number = Integer(value.to_s, 10)
          raise ArgumentError unless number.between?(0, MAX_DAYS)

          number
        rescue ArgumentError, TypeError
          raise Finanzas::CromoErrors::Invalid, "days debe ser un entero entre 0 y #{MAX_DAYS}"
        end
      end
    end
  end
end
