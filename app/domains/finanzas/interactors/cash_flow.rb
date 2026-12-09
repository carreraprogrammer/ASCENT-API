module Finanzas
  module Interactors
    # ASC-8: el flujo de caja siempre visible. Responde cuánto hay en pesos hoy, cuánto se debe de las tarjetas,
    # el neto, y la proyección día por día hasta el próximo ingreso y hasta fin de mes. Las fórmulas están
    # documentadas en specs/finanzas/glosario-calculos.md.
    #
    #   pesos_disponibles = activos en COP (los dólares NO entran: se muestran en su moneda con su equivalente)
    #   neto_hoy          = pesos_disponibles - tarjeta_por_pagar.total
    #   proyección        = saldo en pesos hoy + ingresos esperados (por fecha de su fuente) - obligaciones
    #                       (por due_day) - débito de la tarjeta (su saldo, en su día de débito)
    # Lo que ocurre hoy se da por incluido en el saldo de hoy: los eventos se proyectan desde mañana.
    # Los pagos de las deudas a cuotas ligadas a una tarjeta salen en el débito, no como obligación aparte.
    class CashFlow
      def initialize(balances: Finanzas::Interactors::AccountBalances.new)
        @balances = balances
      end

      def call(account_id:)
        today = (Time.now.utc - 5 * 3600).to_date
        summary = @balances.call(account_id: account_id)
        rows = summary[:accounts]
        cop = ->(r) { r[:currency] == FinancialAccount::MAIN_CURRENCY }

        pesos = rows.select { |r| r[:kind] == "asset" && cop.call(r) }.sum { |r| r[:balance_cop].to_i }
        cards = rows.select { |r| r[:kind] == "liability" && cop.call(r) }.map { |r| card_row(r, today) }
        card_total = cards.sum { |c| c[:saldo] }

        incomes = income_entries(account_id)
        obligations = obligation_entries(account_id, rows)
        eom = today.end_of_month
        next_income = next_income_date(incomes, today)

        to_next = projection(today, next_income || eom, pesos, cards, incomes, obligations)
        to_eom = projection(today, eom, pesos, cards, incomes, obligations)

        {
          fecha: today.iso8601,
          pesos_disponibles: pesos,
          dolares: dollars(rows),
          tarjeta_por_pagar: {
            total: card_total,
            proximo_debito: cards.filter_map { |c| c[:proximo_debito] }.min,
            por_tarjeta: cards
          },
          neto_hoy: pesos - card_total,
          proyeccion: to_next[:rows],
          proximo_ingreso: next_income && { fecha: next_income.iso8601, fuente: income_names(incomes, next_income) },
          punto_mas_bajo: to_next[:lowest],
          faltante: to_next[:shortfall],
          hasta_fin_de_mes: {
            proyeccion: to_eom[:rows],
            punto_mas_bajo: to_eom[:lowest],
            faltante: to_eom[:shortfall],
            margen_libre: free_margin(pesos, to_eom)
          }
        }
      end

      private

      def card_row(row, today)
        metadata = row[:metadata] || {}
        saldo = row[:balance_cop].to_i
        {
          financial_account_id: row[:id],
          nombre: row[:name],
          terminacion: metadata["card_last4"],
          saldo: saldo,
          dia_debito: metadata["debit_day"]&.to_i,
          proximo_debito: next_debit(metadata["debit_day"].to_i, today)&.iso8601
        }
      end

      def next_debit(day, today)
        return nil unless day.positive?

        this_month = clamp(today.year, today.month, day)
        return this_month if this_month > today

        following = today.next_month
        clamp(following.year, following.month, day)
      end

      def dollars(rows)
        usd = rows.select { |r| r[:kind] == "asset" && r[:currency] == "USD" }
        amount = usd.sum { |r| r[:balance].to_d }
        rate = usd.filter_map { |r| r[:exchange_rate] }.first
        {
          monto_usd: amount.to_f,
          equivalente_cop: rate ? (amount * rate[:rate].to_d).round.to_i : nil,
          trm: rate&.dig(:rate)&.to_f,
          fecha_trm: rate&.dig(:source_date)
        }
      end

      # [{ day:, amount:, name: }]: un renglón por cada fecha esperada de cada fuente de ingreso en COP.
      def income_entries(account_id)
        ::IncomeSource.active.where(account_id: account_id, currency: FinancialAccount::MAIN_CURRENCY).includes(:schedules).flat_map do |source|
          parts = source.schedules.to_a
          if parts.any?
            parts.map { |s| { day: s.expected_day_to, amount: s.expected_amount.to_i, name: source.name } }
          else
            [ { day: source.expected_day_to, amount: source.expected_amount.to_i, name: source.name } ]
          end
        end
      end

      def obligation_entries(account_id, account_rows)
        linked = account_rows.flat_map { |r| Array(r[:metadata]&.dig("installment_debt_ids")).map(&:to_i) }
        ::RecurringObligation.active.where(account_id: account_id).where.not(due_day: nil).reject do |o|
          o.source_type == "Debt" && linked.include?(o.source_id.to_i)
        end.map { |o| { day: o.due_day, amount: o.amount.to_i, name: o.name, end_date: o.end_date } }
      end

      def occurrences(entries, from, to)
        months = (from.beginning_of_month..to).select { |d| d.day == 1 }.presence || [ from.beginning_of_month ]
        entries.flat_map do |entry|
          months.filter_map do |m|
            date = clamp(m.year, m.month, entry[:day])
            next unless date >= from && date <= to
            next if entry[:end_date] && date > entry[:end_date]

            entry.merge(date: date)
          end
        end
      end

      def next_income_date(incomes, today)
        occurrences(incomes, today + 1, today + 62).map { |o| o[:date] }.min
      end

      def income_names(incomes, date)
        occurrences(incomes, date, date).map { |o| o[:name] }.uniq.join(", ")
      end

      def projection(today, finish, pesos, cards, incomes, obligations)
        from = today + 1
        in_range = from <= finish
        inc = in_range ? occurrences(incomes, from, finish).group_by { |o| o[:date] } : {}
        obl = in_range ? occurrences(obligations, from, finish).group_by { |o| o[:date] } : {}
        debits = cards.each_with_object(Hash.new(0)) do |card, acc|
          date = card[:proximo_debito] && Date.iso8601(card[:proximo_debito])
          acc[date] += card[:saldo] if date && date <= finish && card[:saldo].positive?
        end

        balance = pesos
        rows = (today..finish).map do |date|
          i = date == today ? 0 : (inc[date] || []).sum { |o| o[:amount] }
          o = date == today ? 0 : (obl[date] || []).sum { |e| e[:amount] }
          d = date == today ? 0 : debits[date]
          balance += i - o - d
          { fecha: date.iso8601, ingresos: i, obligaciones: o, debito_tarjeta: d, saldo_cop: balance }
        end

        low = rows.min_by { |r| r[:saldo_cop] }
        {
          rows: rows,
          lowest: { fecha: low[:fecha], saldo: low[:saldo_cop] },
          shortfall: low[:saldo_cop].negative? ? { monto: -low[:saldo_cop], fecha: low[:fecha] } : nil
        }
      end

      # Margen libre hasta fin de mes: se incluye el ingreso esperado por llegar y la fórmula se muestra.
      def free_margin(pesos, projection)
        rows = projection[:rows]
        incomes = rows.sum { |r| r[:ingresos] }
        obligations = rows.sum { |r| r[:obligaciones] }
        debit = rows.sum { |r| r[:debito_tarjeta] }
        {
          valor: pesos + incomes - obligations - debit,
          formula: "ingresos esperados por llegar + pesos disponibles - obligaciones pendientes - débito de tarjeta",
          ingresos_esperados: incomes,
          pesos_disponibles: pesos,
          obligaciones_pendientes: obligations,
          debito_tarjeta: debit
        }
      end

      def clamp(year, month, day)
        Date.new(year, month, [ day, Date.new(year, month, -1).day ].min)
      end
    end
  end
end
