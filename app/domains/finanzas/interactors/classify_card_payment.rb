module Finanzas
  module Interactors
    # ASC-10: "Descuento Pago Tarjeta de Credito" llega con el mismo texto para dos patrones y sin decir la tarjeta.
    # Solo lee: decide a qué tarjeta y a qué patrón corresponde un pago, sin escribir nada.
    #
    #   Patrón A "abono_suelto": Daniel abona una compra (o la suma de varias) de la tarjeta días después de comprar.
    #     El monto es igual a una compra de los últimos 7 días que ningún pago ha cubierto, o a la suma de varias.
    #   Patrón B "pago_corte": desde el día del corte (o el siguiente, o el día en que suele pagar) paga el mínimo =
    #     compras del corte que no abonó + cuota de las deudas a cuotas ligadas + intereses y cargos. Las compras del
    #     corte son las posteriores al corte anterior y hasta este corte. El residuo (intereses y cargos) debe ser
    #     pequeño: hasta el 10% del pago o $50.000, lo que sea mayor.
    #   Tarjeta sin día de corte (sin fechas cargadas): cae al comportamiento de ASC-8: el monto coincide con el saldo
    #     del pasivo (más la cuota de las deudas ligadas), y se trata como pago del corte.
    #
    # Una única tarjeta con un único patrón claro se aplica. Si el pago encaja en varias tarjetas, en las dos formas
    # a la vez en una misma tarjeta con efectos distintos, o en ninguna, queda por revisar con la sugerencia más
    # probable. Si A y B producen exactamente el mismo movimiento (sin cuota ni intereses), se toma el pago del corte.
    #
    # @return [Hash] { decision: :apply, pattern:, card:, purchase_ids:, liability_part:, installments:, residual: } o
    #   { decision: :review, reason:, suggested_pattern:, candidate_card_ids: }
    class ClassifyCardPayment
      ABONO_LOOKBACK_DAYS = 7
      CONSUMED_LOOKBACK_DAYS = 70
      MAX_SUBSET_POOL = 12
      INTEREST_FLOOR = 50_000
      INTEREST_RATIO = BigDecimal("0.1")
      ABONO = "abono_suelto".freeze
      CORTE = "pago_corte".freeze

      def initialize(accounts: Finanzas::Repositories::FinancialAccountRepository.new,
                     transactions: Finanzas::Repositories::TransactionRepository.new,
                     transfers: Finanzas::Repositories::AccountTransferRepository.new)
        @accounts = accounts
        @transactions = transactions
        @transfers = transfers
      end

      # consumed_ids: compras que una simulación ya dio por cubiertas (no están en la base de datos).
      def call(account_id:, amount:, date:, consumed_ids: Set.new)
        cards = @accounts.cards_for(account_id: account_id).select { |c| c[:currency] == FinancialAccount::MAIN_CURRENCY }
        balances = cards.any? { |c| cut_day(c).nil? } ? @accounts.native_balances(account_id: account_id) : {}
        found = cards.filter_map { |card| candidate_for(account_id, card, amount, date, balances, consumed_ids) }
        decide(found)
      end

      private

      def candidate_for(account_id, card, amount, date, balances, consumed_ids)
        used = consumed(account_id, card, date, consumed_ids)
        abono = abono_option(account_id, card, amount, date, used)
        corte = corte_option(account_id, card, amount, date, used, balances)
        return nil unless abono || corte
        return { card: card, option: corte, ambiguous: false } unless abono
        return { card: card, option: abono, ambiguous: false } unless corte

        { card: card, option: corte, ambiguous: !same_effect?(abono, corte) }
      end

      def same_effect?(abono, corte)
        corte[:installments].empty? && corte[:residual].zero? && corte[:liability_part] == abono[:liability_part]
      end

      def decide(found)
        return review("no_card_match", nil, []) if found.empty?

        ids = found.map { |f| f[:card][:id] }
        if found.size > 1 || found.first[:ambiguous]
          return review("ambiguous_card_payment", found.first[:option][:pattern], ids)
        end

        found.first[:option].merge(decision: :apply, card: found.first[:card])
      end

      def review(reason, suggested_pattern, card_ids)
        { decision: :review, reason: reason, suggested_pattern: suggested_pattern, candidate_card_ids: card_ids }
      end

      # Compras que ya cubrió un pago aplicado (o la simulación en curso).
      def consumed(account_id, card, date, extra)
        stored = @transfers.matched_purchase_ids(account_id: account_id, to_account_id: card[:id],
                                                 since: date - CONSUMED_LOOKBACK_DAYS)
        Set.new(stored) | extra
      end

      def abono_option(account_id, card, amount, date, used)
        pool = @transactions.card_purchases(account_id: account_id, financial_account_id: card[:id],
                                            from: date - ABONO_LOOKBACK_DAYS, to: date).reject { |p| used.include?(p[:id]) }
        subset = matching_subset(pool, amount)
        return nil unless subset

        { pattern: ABONO, purchase_ids: subset.map { |p| p[:id] }, liability_part: amount, installments: [], residual: 0 }
      end

      def matching_subset(pool, amount)
        single = pool.find { |p| p[:amount] == amount }
        return [ single ] if single

        # Con más candidatas que el tope no se prueban combinaciones (2^n): queda por revisar.
        return nil if pool.size > MAX_SUBSET_POOL

        items = pool
        (2..items.size).each do |size|
          hit = items.combination(size).find { |combo| combo.sum { |p| p[:amount] } == amount }
          return hit if hit
        end
        nil
      end

      def corte_option(account_id, card, amount, date, used, balances)
        cut = cut_day(card)
        return legacy_option(account_id, card, amount, balances) if cut.nil?

        cut_date = last_day_on_or_before(date, cut)
        return nil unless in_window?(card, date, cut_date)

        previous_cut = last_day_on_or_before(cut_date - 1, cut)
        pool = @transactions.card_purchases(account_id: account_id, financial_account_id: card[:id],
                                            from: previous_cut + 1, to: cut_date).reject { |p| used.include?(p[:id]) }
        purchases_total = pool.sum { |p| p[:amount] }
        return nil unless purchases_total.positive?

        installments = installments_for(account_id, card)
        base = purchases_total + installments.sum { |i| i[:amount] }
        residual = amount - base
        return nil if residual.negative? || residual > tolerance(base)

        { pattern: CORTE, purchase_ids: pool.map { |p| p[:id] }, liability_part: purchases_total,
          installments: installments, residual: residual }
      end

      # ASC-8: sin fechas de la tarjeta, el pago cuadra con el saldo del pasivo (más la cuota de las deudas ligadas).
      def legacy_option(account_id, card, amount, balances)
        balance = balances[card[:id]].to_d.round.to_i
        return nil unless balance.positive?

        installments = installments_for(account_id, card)
        installment_total = installments.sum { |i| i[:amount] }
        if amount == balance + installment_total
          { pattern: CORTE, purchase_ids: [], liability_part: balance, installments: installments, residual: 0 }
        elsif amount == balance
          { pattern: CORTE, purchase_ids: [], liability_part: balance, installments: [], residual: 0 }
        end
      end

      def tolerance(base)
        [ INTEREST_FLOOR, (base * INTEREST_RATIO).round ].max
      end

      def installments_for(account_id, card)
        ids = Array(card[:metadata]["installment_debt_ids"]).map(&:to_i)
        return [] if ids.empty?

        ::Debt.where(account_id: account_id, id: ids).order(:id).filter_map do |debt|
          quota = [ debt.monthly_payment.to_i, debt.current_balance.to_i ].min
          { debt: debt, amount: quota } if quota.positive?
        end
      end

      def cut_day(card)
        day = card[:metadata]["card_cut_day"].to_i
        day.positive? ? day : nil
      end

      def usual_day(card)
        day = (card[:metadata]["card_usual_pay_day"] || card[:metadata]["debit_day"]).to_i
        day.positive? ? day : nil
      end

      # El pago del corte cae el día del corte, el siguiente, o el día en que suele pagar (y el siguiente).
      def in_window?(card, date, cut_date)
        return true if (date - cut_date).to_i.between?(0, 1)

        usual = usual_day(card)
        usual.present? && (date - last_day_on_or_before(date, usual)).to_i.between?(0, 1)
      end

      def last_day_on_or_before(date, day)
        this_month = clamp(date.year, date.month, day)
        return this_month if this_month <= date

        previous = date.prev_month
        clamp(previous.year, previous.month, day)
      end

      def clamp(year, month, day)
        Date.new(year, month, [ day, Date.new(year, month, -1).day ].min)
      end
    end
  end
end
