module Finanzas
  module Interactors
    # ASC-8/ASC-10: el flujo de caja siempre visible. Responde cuánto hay en pesos hoy, cuántos dólares, cuánto se debe
    # de las tarjetas, el neto, y la proyección día por día hasta el próximo ingreso y hasta fin de mes. Las fórmulas
    # están documentadas en specs/finanzas/glosario-calculos.md.
    #
    #   pesos_disponibles = activos en COP (los dólares se muestran aparte, en su moneda y con su equivalente a TRM)
    #   neto_total        = pesos_disponibles + dólares a TRM del día - tarjeta_por_pagar.total
    #   neto_solo_pesos   = pesos_disponibles - tarjeta_por_pagar.total (neto_hoy es el mismo valor, un ciclo más)
    #   proyección        = saldo en pesos hoy + ingresos esperados en pesos (por fecha de su fuente, más los
    #                       extraordinarios esperados) - obligaciones en pesos (por due_day) - pago de cada tarjeta
    #                       (todo lo que lleva por pagar, en el día en que Daniel suele pagarla)
    #   Las obligaciones que se pagan con tarjeta no bajan los pesos: suben la tarjeta por pagar en su fecha.
    #   Los ingresos en USD (fuente semanal con su día de la semana: GEM los jueves) se muestran en USD con su
    #   equivalente en COP y no se suman al saldo en pesos. El monto mensual se reparte entre los pagos del mes.
    #   titular           = convertir_usd cuando faltan pesos pero alcanzan los dólares; faltante cuando no alcanza ni
    #                       con dólares; alcanza si no falta nada.
    # Lo que ocurre hoy se da por incluido en el saldo de hoy: los eventos se proyectan desde mañana.
    # Los pagos de las deudas a cuotas ligadas a una tarjeta salen en el pago de la tarjeta, no como obligación aparte.
    # La tarjeta se paga en card_usual_pay_day; si falta, cae a debit_day (compatibilidad un ciclo).
    class CashFlow
      MONTHS_ES = %w[enero febrero marzo abril mayo junio julio agosto septiembre octubre noviembre diciembre].freeze
      MONTHS_EN = %w[January February March April May June July August September October November December].freeze
      RECEIVED_LOOKBACK_DAYS = 45
      RECEIVED_TOLERANCE_DAYS = 10
      MARGIN_FORMULA = "pesos + dólares a TRM + ingresos esperados (pesos y USD) - obligaciones pendientes - tarjeta por pagar".freeze

      def initialize(balances: Finanzas::Interactors::AccountBalances.new,
                     rates: Finanzas::Interactors::ResolveExchangeRate.new,
                     reconcile: Finanzas::Interactors::ReconcileExpectedIncomes.new,
                     expected: Finanzas::Repositories::ExpectedIncomeRepository.new,
                     query: Finanzas::Repositories::CromoQueryRepository.new)
        @balances = balances
        @query = query
        @rates = rates
        @reconcile = reconcile
        @expected = expected
      end

      def call(account_id:)
        today = (Time.now.utc - 5 * 3600).to_date
        summary = @balances.call(account_id: account_id)
        rows = summary[:accounts]
        cop = ->(r) { r[:currency] == FinancialAccount::MAIN_CURRENCY }

        pesos = rows.select { |r| r[:kind] == "asset" && cop.call(r) }.sum { |r| r[:balance_cop].to_i }
        cards = rows.select { |r| r[:kind] == "liability" && cop.call(r) }.map { |r| card_row(r, today) }
        card_total = cards.sum { |c| c[:saldo] }
        usd = dollars(rows)
        usd_cop = usd[:equivalente_cop] || 0

        weekly = weekly_entries(account_id)
        extras = extra_entries(account_id, today)
        obligations = obligation_entries(account_id, rows, cards)
        schedule = Finanzas::Interactors::ObligationSchedule.new(
          payments: @query.obligation_payments(account_id: account_id, obligation_ids: obligations.map { |o| o[:record].id })
        )
        ctx = {
          pesos: pesos, cards: cards, incomes: income_entries(account_id, today), obligations: obligations, schedule: schedule,
          weekly: weekly, extras: extras.group_by { |e| e[:date] }, rate: usd_rate(usd, weekly, extras), dollars_cop: usd_cop
        }
        eom = today.end_of_month
        next_income = next_income_date(ctx[:incomes], today)

        to_next = projection(ctx, today, next_income || eom)
        to_eom = projection(ctx, today, eom)

        {
          fecha: today.iso8601,
          pesos_disponibles: pesos,
          dolares: usd,
          tarjeta_por_pagar: {
            total: card_total,
            proximo_pago_habitual: cards.filter_map { |c| c[:proximo_pago_habitual] }.min,
            proximo_debito: cards.filter_map { |c| c[:proximo_pago_habitual] }.min,
            por_tarjeta: cards
          },
          neto_total: pesos + usd_cop - card_total,
          neto_solo_pesos: pesos - card_total,
          neto_hoy: pesos - card_total,
          titular: headline(to_next[:shortfall], usd, next_income),
          proyeccion: to_next[:rows],
          proximo_ingreso: next_income && { fecha: next_income.iso8601, fuente: income_names(ctx[:incomes], next_income) },
          punto_mas_bajo: to_next[:lowest],
          faltante: to_next[:shortfall],
          hasta_fin_de_mes: {
            proyeccion: to_eom[:rows],
            punto_mas_bajo: to_eom[:lowest],
            faltante: to_eom[:shortfall],
            margen_libre: free_margin(pesos, usd_cop, to_eom)
          }
        }
      end

      private

      # ---- tarjetas -------------------------------------------------------------------------------------------

      def card_row(row, today)
        metadata = row[:metadata] || {}
        saldo = row[:balance_cop].to_i
        cut = positive(metadata["card_cut_day"])
        due = positive(metadata["card_payment_due_day"])
        usual = positive(metadata["card_usual_pay_day"]) || positive(metadata["debit_day"])
        next_pay = usual && next_day(usual, today)
        {
          financial_account_id: row[:id],
          nombre: row[:name],
          terminacion: metadata["card_last4"],
          saldo: saldo,
          dia_corte: cut,
          dia_limite_pago: due,
          dia_habitual_pago: usual,
          proximo_pago_habitual: next_pay&.iso8601,
          limite_sin_intereses: interest_free_limit(cut, due, today)&.iso8601,
          pago_esperado_corte: [ saldo, 0 ].max,
          fechas_supuestas: metadata["card_dates_assumed"] == true,
          dia_debito: usual,
          proximo_debito: next_pay&.iso8601
        }
      end

      def positive(value)
        number = value.to_i
        number.positive? ? number : nil
      end

      # Próxima fecha, después de hoy, con ese día del mes.
      def next_day(day, today)
        this_month = clamp(today.year, today.month, day)
        return this_month if this_month > today

        following = today.next_month
        clamp(following.year, following.month, day)
      end

      # Hasta cuándo puede pagar sin intereses lo que se compre hasta el próximo corte: el primer día límite de pago
      # posterior a ese corte.
      def interest_free_limit(cut, due, today)
        return nil unless cut && due

        # El último corte <= hoy cierra el extracto que se paga ahora; su límite sigue vigente hasta el día anterior
        # a ese límite (el día del límite ya cuenta como vencido y pasa al del corte siguiente).
        this_month = clamp(today.year, today.month, cut)
        previous = today.prev_month
        last_cut = this_month <= today ? this_month : clamp(previous.year, previous.month, cut)
        limit = payment_limit(last_cut, due)
        return limit if limit > today

        following = last_cut.next_month
        payment_limit(clamp(following.year, following.month, cut), due)
      end

      # Primer día límite de pago posterior a ese corte.
      def payment_limit(cut_date, due)
        limit = clamp(cut_date.year, cut_date.month, due)
        return limit if limit > cut_date

        following = cut_date.next_month
        clamp(following.year, following.month, due)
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

      # TRM para los ingresos en USD: la de las cuentas en dólares, o la del día si no hay ninguna (nil sin TRM).
      def usd_rate(usd, weekly, extras)
        return BigDecimal(usd[:trm].to_s) if usd[:trm]

        needs_usd = weekly.any? { |w| w[:currency] != FinancialAccount::MAIN_CURRENCY } ||
                    extras.any? { |e| e[:currency] != FinancialAccount::MAIN_CURRENCY }
        return nil unless needs_usd

        @rates.call(currency: "USD")[:rate].to_d
      rescue Finanzas::Errors::ExchangeRateUnavailable
        nil
      end

      # ---- ingresos y obligaciones ---------------------------------------------------------------------------

      # [{ day:, amount:, name: }]: un renglón por cada fecha esperada de cada fuente de ingreso en COP.
      # Las fuentes semanales con día de la semana van aparte (weekly_entries).
      def income_entries(account_id, today)
        sources = ::IncomeSource.active.where(account_id: account_id, currency: FinancialAccount::MAIN_CURRENCY).includes(:schedules)
        entries = sources.reject { |source| weekly_with_day?(source) }.flat_map do |source|
          parts = source.schedules.to_a
          if parts.any?
            parts.each_with_index.map do |s, i|
              { source_id: source.id, key: "#{source.id}:#{i}", day: s.expected_day_to, amount: s.expected_amount.to_i, name: source.name }
            end
          else
            [ { source_id: source.id, key: "#{source.id}:0", day: source.expected_day_to, amount: source.expected_amount.to_i,
                name: source.name } ]
          end
        end
        mark_received(entries, account_id, today)
      end

      # ASC-14: un ingreso real ya recibido de la fuente cumple su fecha esperada más cercana (a RECEIVED_TOLERANCE_DAYS
      # o menos): esa fecha no se proyecta otra vez. Cada ingreso cumple una sola fecha y cada fecha un solo ingreso.
      def mark_received(entries, account_id, today)
        return entries if entries.empty?

        receipts = @query.income_receipts(account_id: account_id, source_ids: entries.map { |e| e[:source_id] }.uniq,
                                          from: today - RECEIVED_LOOKBACK_DAYS, to: today)
        return entries if receipts.empty?

        dates = occurrences(entries, today - RECEIVED_LOOKBACK_DAYS - RECEIVED_TOLERANCE_DAYS, today + RECEIVED_TOLERANCE_DAYS)
        pairs = []
        receipts.each_with_index do |receipt, index|
          dates.each do |occurrence|
            next unless occurrence[:source_id] == receipt[:source_id]

            distance = (occurrence[:date] - receipt[:date]).abs.to_i
            pairs << [ distance, occurrence[:date], index, occurrence[:key] ] if distance <= RECEIVED_TOLERANCE_DAYS
          end
        end

        used = Set.new
        skipped = Hash.new { |hash, key| hash[key] = Set.new }
        pairs.sort_by { |distance, date, index, _key| [ distance, date, index ] }.each do |_distance, date, index, key|
          next if used.include?(index) || skipped[key].include?(date)

          used << index
          skipped[key] << date
        end
        entries.map { |entry| entry.merge(skip_dates: skipped[entry[:key]]) }
      end

      def weekly_with_day?(source)
        source.cadence == "weekly" && !source.day_of_week.nil?
      end

      # ASC-10: fuentes semanales con su día de la semana: [{ name:, wday:, monthly:, currency: }] con el monto mensual
      # en su moneda (en USD, expected_amount_native). Sin día de la semana, o sin monto en su moneda, no se proyectan.
      def weekly_entries(account_id)
        ::IncomeSource.active.where(account_id: account_id, cadence: "weekly").where.not(day_of_week: nil).filter_map do |source|
          monthly = if source.currency == FinancialAccount::MAIN_CURRENCY
            source.expected_amount.to_d
          else
            source.expected_amount_native.to_d
          end
          next unless monthly.positive?

          { name: source.name, wday: source.day_of_week, monthly: monthly, currency: source.currency }
        end
      end

      # ASC-10: ingresos extraordinarios esperados que todavía no llegan.
      def extra_entries(account_id, today)
        # El cumplimiento se calcula en memoria (lectura pura): un esperado con su ingreso real ya llegado sale.
        fulfilled = @reconcile.matches(account_id: account_id).map { |income, _tx| income[:id] }
        @expected.pending_for(account_id: account_id).reject { |e| fulfilled.include?(e[:id]) }
                 .select { |e| e[:date] > today }.map do |e|
          { date: e[:date], amount: e[:amount].to_d, currency: e[:currency], name: e[:name] }
        end
      end

      def obligation_entries(account_id, account_rows, cards)
        linked = account_rows.flat_map { |r| Array(r[:metadata]&.dig("installment_debt_ids")).map(&:to_i) }
        card_ids = cards.map { |c| c[:financial_account_id] }
        ::RecurringObligation.active.where(account_id: account_id).where.not(due_day: nil).reject do |o|
          o.source_type == "Debt" && linked.include?(o.source_id.to_i)
        end.map do |o|
          card_id = o.payment_method == "card" && card_ids.include?(o.payment_card_id) ? o.payment_card_id : nil
          { day: o.due_day, amount: o.amount.to_i, name: o.name, end_date: o.end_date, card_id: card_id, record: o }
        end
      end

      def occurrences(entries, from, to)
        months = (from.beginning_of_month..to).select { |d| d.day == 1 }.presence || [ from.beginning_of_month ]
        entries.flat_map do |entry|
          months.filter_map do |m|
            date = clamp(m.year, m.month, entry[:day])
            next unless date >= from && date <= to
            next if entry[:end_date] && date > entry[:end_date]
            next if entry[:skip_dates]&.include?(date)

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

      # ---- proyección ---------------------------------------------------------------------------------------

      def projection(ctx, today, finish)
        from = today + 1
        in_range = from <= finish
        inc = in_range ? occurrences(ctx[:incomes], from, finish).group_by { |o| o[:date] } : {}
        # ASC-14: no se suma un vencimiento cubierto por un pago, omitido ni pausado.
        obl = in_range ? occurrences(ctx[:obligations], from, finish)
                          .reject { |o| ctx[:schedule].excluded?(o[:record], o[:date]) }.group_by { |o| o[:date] } : {}
        pay_days = in_range ? card_payment_days(ctx[:cards], from, finish) : {}
        owed = ctx[:cards].to_h { |c| [ c[:financial_account_id], [ c[:saldo], 0 ].max ] }

        balance = ctx[:pesos]
        rows = (today..finish).map do |date|
          future = date > today
          regular = future ? (inc[date] || []).sum { |o| o[:amount] } : 0
          weekly_cop, weekly_usd = future ? weekly_amounts(ctx[:weekly], date) : [ 0, BigDecimal("0") ]
          extra_cop, extra_usd = future ? extra_amounts(ctx[:extras][date] || []) : [ 0, BigDecimal("0") ]
          due = future ? (obl[date] || []) : []
          cash_out = due.select { |o| o[:card_id].nil? }.sum { |o| o[:amount] }
          card_out = due.reject { |o| o[:card_id].nil? }
          card_out.each { |o| owed[o[:card_id]] += o[:amount] }
          paid = (pay_days[date] || []).sum { |id| owed[id].tap { owed[id] = 0 } }

          income_cop = regular + weekly_cop + extra_cop
          usd_in = weekly_usd + extra_usd
          balance += income_cop - cash_out - paid
          {
            fecha: date.iso8601,
            ingresos: income_cop,
            ingresos_extraordinarios: extra_cop,
            ingresos_usd: usd_in.to_f,
            ingresos_usd_cop: ctx[:rate] ? (usd_in * ctx[:rate]).round.to_i : 0,
            obligaciones: cash_out,
            obligaciones_tarjeta: card_out.sum { |o| o[:amount] },
            debito_tarjeta: paid,
            tarjeta_por_pagar: owed.values.sum,
            saldo_cop: balance
          }
        end

        low = rows.min_by { |r| r[:saldo_cop] }
        {
          rows: rows,
          lowest: { fecha: low[:fecha], saldo: low[:saldo_cop] },
          shortfall: low[:saldo_cop].negative? ? { monto: -low[:saldo_cop], fecha: low[:fecha] } : nil
        }
      end

      # { fecha => [ids de las tarjetas que se pagan ese día] }: cada tarjeta, en el día en que suele pagarse.
      def card_payment_days(cards, from, finish)
        entries = cards.filter_map do |c|
          { day: c[:dia_habitual_pago], card_id: c[:financial_account_id] } if c[:dia_habitual_pago]
        end
        occurrences(entries, from, finish).group_by { |o| o[:date] }.transform_values { |list| list.map { |o| o[:card_id] } }
      end

      # [COP, USD] de las fuentes semanales ese día: el monto mensual repartido entre los días de la semana del mes.
      def weekly_amounts(weekly, date)
        cop = 0
        usd = BigDecimal("0")
        weekly.each do |entry|
          next unless date.wday == entry[:wday]

          share = entry[:monthly] / weekday_count(date, entry[:wday])
          if entry[:currency] == FinancialAccount::MAIN_CURRENCY
            cop += share.round.to_i
          else
            usd += share.round(2)
          end
        end
        [ cop, usd ]
      end

      def weekday_count(date, wday)
        (date.beginning_of_month..date.end_of_month).count { |d| d.wday == wday }
      end

      def extra_amounts(entries)
        cop = entries.select { |e| e[:currency] == FinancialAccount::MAIN_CURRENCY }.sum { |e| e[:amount].round.to_i }
        usd = entries.reject { |e| e[:currency] == FinancialAccount::MAIN_CURRENCY }.sum(BigDecimal("0")) { |e| e[:amount] }
        [ cop, usd ]
      end

      # Margen libre hasta fin de mes: pesos + dólares a TRM + todo lo que se espera recibir (pesos, extraordinarios y
      # USD) - obligaciones en pesos pendientes - lo que se pagará de las tarjetas. La fórmula se muestra.
      def free_margin(pesos, usd_cop, projection)
        rows = projection[:rows]
        extra = rows.sum { |r| r[:ingresos_extraordinarios] }
        incomes = rows.sum { |r| r[:ingresos] } - extra
        usd_incomes = rows.sum { |r| r[:ingresos_usd] }.round(2)
        usd_incomes_cop = rows.sum { |r| r[:ingresos_usd_cop] }
        obligations = rows.sum { |r| r[:obligaciones] }
        debit = rows.sum { |r| r[:debito_tarjeta] }
        {
          valor: pesos + usd_cop + incomes + extra + usd_incomes_cop - obligations - debit,
          formula: MARGIN_FORMULA,
          pesos_disponibles: pesos,
          dolares_cop: usd_cop,
          ingresos_esperados: incomes,
          ingresos_extraordinarios: extra,
          ingresos_esperados_usd: usd_incomes,
          ingresos_esperados_usd_cop: usd_incomes_cop,
          obligaciones_pendientes: obligations,
          debito_tarjeta: debit
        }
      end

      # ---- titular -----------------------------------------------------------------------------------------

      def headline(shortfall, usd, next_income)
        available = BigDecimal(usd[:monto_usd].to_s)
        return enough_headline(available, next_income) if shortfall.nil?

        missing = shortfall[:monto]
        date = Date.iso8601(shortfall[:fecha])
        if usd[:equivalente_cop] && usd[:trm] && usd[:equivalente_cop] >= missing
          to_convert = [ (BigDecimal(missing.to_s) / BigDecimal(usd[:trm].to_s)).ceil(2), available ].min
          {
            tipo: "convertir_usd", faltante_cop: missing, fecha: shortfall[:fecha], usd_a_convertir: to_convert.to_f,
            usd_disponibles: available.to_f,
            texto: "Convierte #{usd_text(to_convert, ',')} USD (~#{cop_es(missing)} COP) el #{date_es(date)} para cubrir lo que falta en pesos",
            texto_en: "Convert #{usd_text(to_convert, '.')} USD (~COP #{delimited(missing, ',')}) on #{date_en(date)} to cover the peso shortfall"
          }
        else
          {
            tipo: "faltante", faltante_cop: missing, fecha: shortfall[:fecha], usd_a_convertir: 0.0, usd_disponibles: available.to_f,
            texto: "Te faltan #{cop_es(missing)} el #{date_es(date)}",
            texto_en: "Short COP #{delimited(missing, ',')} on #{date_en(date)}"
          }
        end
      end

      def enough_headline(available, next_income)
        until_es = next_income ? "tu próximo ingreso, el #{date_es(next_income)}" : "fin de mes"
        until_en = next_income ? "your next income on #{date_en(next_income)}" : "the end of the month"
        {
          tipo: "alcanza", faltante_cop: 0, fecha: nil, usd_a_convertir: 0.0, usd_disponibles: available.to_f,
          texto: "Te alcanza hasta #{until_es}",
          texto_en: "You're covered until #{until_en}"
        }
      end

      def cop_es(amount)
        "$#{delimited(amount, '.')}"
      end

      def delimited(amount, delimiter)
        ActiveSupport::NumberHelper.number_to_delimited(amount, delimiter: delimiter)
      end

      # 500 -> "500"; 500.25 -> "500,25" (o "500.25" en inglés).
      def usd_text(amount, separator)
        whole = amount.frac.zero?
        return amount.to_i.to_s if whole

        ActiveSupport::NumberHelper.number_to_rounded(amount, precision: 2, separator: separator, delimiter: "")
      end

      def date_es(date)
        "#{date.day} de #{MONTHS_ES[date.month - 1]}"
      end

      def date_en(date)
        "#{MONTHS_EN[date.month - 1]} #{date.day}"
      end

      def clamp(year, month, day)
        Date.new(year, month, [ day, Date.new(year, month, -1).day ].min)
      end
    end
  end
end
