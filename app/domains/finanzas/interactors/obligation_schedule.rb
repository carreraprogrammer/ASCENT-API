require "set"

module Finanzas
  module Interactors
    # ASC-14: cobertura de las obligaciones por período (mes de vencimiento, YYYY-MM). Un pago ligado a una
    # obligación cubre un período: el guardado en obligation_period o, si no lo trae, el vencimiento más cercano a la
    # fecha del pago que otro pago no cubra ya (el próximo o, hacia atrás, el anterior). Un período queda fuera
    # (excluded?) cuando está cubierto, omitido (omit_periods) o pausado (pause_until, inclusive). Lectura pura.
    #
    # payments: [{ id:, obligation_id:, date: Date, period: "YYYY-MM" | nil }]
    class ObligationSchedule
      PERIOD_FORMAT = /\A\d{4}-(0[1-9]|1[0-2])\z/

      def self.valid_period?(value)
        value.is_a?(String) && value.match?(PERIOD_FORMAT)
      end

      def self.period_of(date)
        date.strftime("%Y-%m")
      end

      def self.clamp(year, month, day)
        Date.new(year, month, [ day, Date.new(year, month, -1).day ].min)
      end

      def initialize(payments: [])
        @payments = payments.group_by { |p| p[:obligation_id] }
        @covered = {}
      end

      def covered_periods(obligation)
        @covered[obligation.id] ||= compute(obligation)
      end

      def excluded?(obligation, date)
        period = self.class.period_of(date)
        return true if Array(obligation.omit_periods).include?(period)
        return true if obligation.pause_until && date <= obligation.pause_until

        covered_periods(obligation).include?(period)
      end

      # El período que cubriría un pago hecho en esa fecha sin período explícito (ignorando el pago except_id).
      def suggest_period(obligation, date, except_id: nil)
        default_period(obligation, date, compute(obligation, except_id: except_id))
      end

      # Vencimientos pendientes entre from y to (inclusive): [{ date:, period: }].
      def pending(obligation, from, to)
        return [] unless obligation.due_day

        (from.beginning_of_month..to).select { |d| d.day == 1 }.filter_map do |month|
          date = self.class.clamp(month.year, month.month, obligation.due_day)
          next if date < from || date > to
          next if obligation.end_date && date > obligation.end_date
          next if excluded?(obligation, date)

          { date: date, period: self.class.period_of(date) }
        end
      end

      private

      def compute(obligation, except_id: nil)
        rows = (@payments[obligation.id] || []).reject { |p| except_id && p[:id] == except_id }
                                               .sort_by { |p| [ p[:date], p[:id].to_i ] }
        covered = Set.new(rows.filter_map { |p| p[:period] if self.class.valid_period?(p[:period]) })
        rows.reject { |p| self.class.valid_period?(p[:period]) }.each do |p|
          covered << default_period(obligation, p[:date], covered)
        end
        covered
      end

      def default_period(obligation, date, covered)
        day = obligation.due_day
        return self.class.period_of(date) unless day

        this_month = self.class.clamp(date.year, date.month, day)
        upcoming = this_month >= date ? this_month : next_due(date, day)
        previous = prev_due(upcoming, day)
        candidates = [ upcoming, previous ].sort_by { |d| [ (d - date).abs, d == upcoming ? 0 : 1 ] }
        chosen = candidates.find { |d| !covered.include?(self.class.period_of(d)) } || candidates.first
        self.class.period_of(chosen)
      end

      def next_due(date, day)
        following = date.next_month
        self.class.clamp(following.year, following.month, day)
      end

      def prev_due(date, day)
        before = date.prev_month
        self.class.clamp(before.year, before.month, day)
      end
    end
  end
end
