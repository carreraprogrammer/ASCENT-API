module Finanzas
  module Interactors
    # ASC-8: "Descuento Pago Tarjeta de Credito" es un traslado de la Principal al pasivo de la tarjeta,
    # nunca un gasto (las compras ya contaron como gasto al hacerse). El correo no dice a cuál tarjeta va:
    #   1. Candidatas por monto: el pago coincide con saldo + cuota de las deudas a cuotas ligadas
    #      (débito completo), o solo con el saldo del pasivo.
    #   2. Si hay varias, se desempata por fecha: día del débito de la tarjeta (metadata.debit_day) +- 3 días.
    #   3. Una única candidata se aplica. Varias empatadas, o ninguna, dejan el movimiento por revisar
    #      (transacción pendiente sin cuenta) y no se mueve ningún saldo.
    # Del débito aplicado, la cuota de cada deuda ligada (metadata.installment_debt_ids, su monthly_payment)
    # se registra como abono a esa deuda (gasto de la deuda) y el resto es el traslado al pasivo de gastos.
    # Idempotente por client_key.
    class RegisterCardPayment
      DATE_TOLERANCE_DAYS = 3

      def initialize(accounts: Finanzas::Repositories::FinancialAccountRepository.new,
                     transfers: Finanzas::Repositories::AccountTransferRepository.new,
                     transactions: Finanzas::Repositories::TransactionRepository.new,
                     create_transfer: Finanzas::Interactors::CreateAccountTransfer.new,
                     create_transaction: Finanzas::Interactors::CreateTransaction.new,
                     pay_debt: Finanzas::Interactors::RegisterDebtPayment.new)
        @accounts = accounts
        @transfers = transfers
        @transactions = transactions
        @create_transfer = create_transfer
        @create_transaction = create_transaction
        @pay_debt = pay_debt
      end

      # @return [Hash] { status: "applied"|"needs_review", card_financial_account_id:, transaction_id:, created: }
      def call(user_id:, account_id:, amount:, date:, concept: nil, client_key: nil)
        client_key = client_key.presence || SecureRandom.uuid
        total = positive_integer(amount)
        concept = concept.presence || "Descuento Pago Tarjeta de Credito"
        day = parse_date(date)

        existing = @transfers.find_by_client_key(account_id: account_id, client_key: client_key)
        return { status: "applied", card_financial_account_id: existing[:to_account_id], created: false } if existing

        review = @transactions.find_by_source_event_id(account_id: account_id, source: "gmail", source_event_id: client_key)
        return { status: "needs_review", transaction_id: review.id, review_reason: review.metadata["review_reason"], created: false } if review

        principal = @accounts.ensure_default!(account_id: account_id)
        balances = @accounts.native_balances(account_id: account_id)
        candidates = amount_candidates(account_id, total, balances)
        candidates = narrow_by_date(candidates, day) if candidates.size > 1

        return needs_review(user_id, account_id, total, day, concept, client_key, "no_card_match") if candidates.empty?
        return needs_review(user_id, account_id, total, day, concept, client_key, "ambiguous_card_payment") if candidates.size > 1

        apply(user_id, account_id, principal, candidates.first, total, day, concept, client_key)
      end

      private

      # Cada candidata: { card:, installments: [{ debt:, amount: }], liability_part: }
      def amount_candidates(account_id, total, balances)
        @accounts.cards_for(account_id: account_id).filter_map do |card|
          next unless card[:currency] == FinancialAccount::MAIN_CURRENCY

          balance = balances[card[:id]].to_d.round.to_i
          installments = installments_for(account_id, card)
          installment_total = installments.sum { |i| i[:amount] }
          if balance.positive? && total == balance + installment_total
            { card: card, installments: installments, liability_part: balance }
          elsif balance.positive? && total == balance
            { card: card, installments: [], liability_part: balance }
          end
        end
      end

      def installments_for(account_id, card)
        ids = Array(card[:metadata]["installment_debt_ids"]).map(&:to_i)
        return [] if ids.empty?

        ::Debt.where(account_id: account_id, id: ids).order(:id).filter_map do |debt|
          quota = [ debt.monthly_payment.to_i, debt.current_balance.to_i ].min
          { debt: debt, amount: quota } if quota.positive?
        end
      end

      def narrow_by_date(candidates, day)
        close = candidates.select do |c|
          debit_day = c[:card][:metadata]["debit_day"].to_i
          debit_day.positive? && (day.day - debit_day).abs <= DATE_TOLERANCE_DAYS
        end
        close.empty? ? candidates : close
      end

      def apply(user_id, account_id, principal, candidate, total, day, concept, client_key)
        card = candidate[:card]
        result = nil
        ActiveRecord::Base.transaction do
          transfer = @create_transfer.call(
            user_id: user_id, account_id: account_id, from_account_id: principal[:id], to_account_id: card[:id],
            from_amount: candidate[:liability_part], to_amount: candidate[:liability_part], date: day.iso8601,
            description: "Pago tarjeta #{card[:name]}", client_key: client_key
          )
          candidate[:installments].each do |installment|
            debt = installment[:debt]
            @pay_debt.call(
              user_id: user_id, account_id: account_id, debt_id: debt.id, date: day.iso8601, amount: installment[:amount],
              concept: "Cuota #{debt.name} (débito #{card[:name]})", source: "gmail",
              metadata: { "card_payment_client_key" => client_key, "card_financial_account_id" => card[:id],
                          "source_event_id" => "#{client_key}:debt-#{debt.id}" }
            )
          end
          result = { status: "applied", card_financial_account_id: card[:id], transfer_id: transfer[:id],
                     created: transfer[:created], debit_total: total }
        end
        result
      end

      def needs_review(user_id, account_id, total, day, concept, client_key, reason)
        txn = @create_transaction.call(
          user_id: user_id, account_id: account_id, date: day.iso8601, concept: concept, amount: total,
          transaction_type: "expense", source: "gmail", status: "pending", payment_source: "debit",
          metadata: { "source_event_id" => client_key, "review_reason" => reason, "kind" => "credit_card_payment" }
        )
        { status: "needs_review", card_financial_account_id: nil, transaction_id: txn.id, review_reason: reason, created: true }
      end

      def positive_integer(value)
        number = BigDecimal(value.to_s).round.to_i
        raise Finanzas::Errors::CurrencyError.new("amount debe ser positivo") unless number.positive?

        number
      rescue ArgumentError, TypeError
        raise Finanzas::Errors::CurrencyError.new("amount debe ser un número positivo")
      end

      def parse_date(value)
        return (Time.now.utc - 5 * 3600).to_date if value.blank?

        Date.iso8601(value.to_s)
      rescue Date::Error
        raise Finanzas::Errors::CurrencyError.new("date debe ser YYYY-MM-DD")
      end
    end
  end
end
