module Finanzas
  module Interactors
    # "Descuento Pago Tarjeta de Credito" es un traslado de la Principal al pasivo de la tarjeta, nunca un gasto
    # (las compras ya contaron como gasto al hacerse). El correo no dice a cuál tarjeta va ni de qué patrón es;
    # ClassifyCardPayment lo decide (ASC-10, sustituye la heurística de ASC-8 de monto y día de débito):
    #   abono_suelto  Daniel abona una compra (o la suma de varias) de la tarjeta días después de comprar. Traslado de
    #                 Principal al pasivo por ese monto. No toca la deuda a cuotas.
    #   pago_corte    paga el mínimo del corte: la cuota de cada deuda ligada (metadata.installment_debt_ids) va a esa
    #                 deuda (gasto de la deuda), las compras del corte bajan el pasivo (traslado) y el residuo de
    #                 intereses y cargos se registra como gasto en "Costos financieros", lo único del pago que es gasto.
    # Ante duda (varias tarjetas, ninguna, o dos lecturas distintas) queda por revisar: una transacción pendiente sin
    # cuenta, con la sugerencia más probable, y no se mueve ningún saldo.
    # Los pagos anteriores a CUTOVER_DATE ya están dentro de los ajustes de saldo 8 y 9: no se reaplican.
    # Idempotente por client_key.
    class RegisterCardPayment
      # Los saldos de hoy ya incluyen todo pago anterior a esta fecha (ajustes de saldo 8 y 9).
      CUTOVER_DATE = Date.new(2026, 12, 9)
      INTEREST_CONCEPT = "Intereses y cargos".freeze

      def initialize(accounts: Finanzas::Repositories::FinancialAccountRepository.new,
                     transfers: Finanzas::Repositories::AccountTransferRepository.new,
                     transactions: Finanzas::Repositories::TransactionRepository.new,
                     create_transfer: Finanzas::Interactors::CreateAccountTransfer.new,
                     create_transaction: Finanzas::Interactors::CreateTransaction.new,
                     pay_debt: Finanzas::Interactors::RegisterDebtPayment.new,
                     classifier: Finanzas::Interactors::ClassifyCardPayment.new)
        @accounts = accounts
        @transfers = transfers
        @transactions = transactions
        @create_transfer = create_transfer
        @create_transaction = create_transaction
        @pay_debt = pay_debt
        @classifier = classifier
      end

      # @return [Hash] { status: "applied"|"needs_review"|"skipped", pattern:, card_financial_account_id:,
      #   transfer_id:, transaction_id:, review_reason:, skip_reason:, created: }
      def call(user_id:, account_id:, amount:, date:, concept: nil, client_key: nil)
        client_key = client_key.presence || SecureRandom.uuid
        total = positive_integer(amount)
        concept = concept.presence || "Descuento Pago Tarjeta de Credito"
        day = parse_date(date)

        existing = @transfers.find_by_client_key(account_id: account_id, client_key: client_key)
        if existing
          return { status: "applied", pattern: existing[:pattern], card_financial_account_id: existing[:to_account_id],
                   transfer_id: existing[:id], created: false }
        end

        review = @transactions.find_by_source_event_id(account_id: account_id, source: "gmail", source_event_id: client_key)
        return { status: "needs_review", transaction_id: review.id, review_reason: review.metadata["review_reason"], created: false } if review

        if day < CUTOVER_DATE
          return { status: "skipped", skip_reason: "before_cutover", card_financial_account_id: nil, created: false }
        end

        principal = @accounts.ensure_default!(account_id: account_id)
        decision = @classifier.call(account_id: account_id, amount: total, date: day)
        return needs_review(user_id, account_id, total, day, concept, client_key, decision) if decision[:decision] == :review

        apply(user_id, account_id, principal, decision, total, day, client_key)
      end

      private

      def apply(user_id, account_id, principal, decision, total, day, client_key)
        card = decision[:card]
        pattern = decision[:pattern]
        result = nil
        ActiveRecord::Base.transaction do
          transfer = @create_transfer.call(
            user_id: user_id, account_id: account_id, from_account_id: principal[:id], to_account_id: card[:id],
            from_amount: decision[:liability_part], to_amount: decision[:liability_part], date: day.iso8601,
            description: "#{pattern == Finanzas::Interactors::ClassifyCardPayment::ABONO ? 'Abono' : 'Pago'} tarjeta #{card[:name]}",
            client_key: client_key,
            metadata: { "pattern" => pattern, "matched_purchase_ids" => decision[:purchase_ids], "payment_total" => total }
          )
          decision[:installments].each do |installment|
            debt = installment[:debt]
            @pay_debt.call(
              user_id: user_id, account_id: account_id, debt_id: debt.id, date: day.iso8601, amount: installment[:amount],
              concept: "Cuota #{debt.name} (pago #{card[:name]})", source: "gmail",
              metadata: { "card_payment_client_key" => client_key, "card_financial_account_id" => card[:id],
                          "source_event_id" => "#{client_key}:debt-#{debt.id}" }
            )
          end
          register_interest(user_id, account_id, card, decision[:residual], day, client_key) if decision[:residual].positive?
          result = { status: "applied", pattern: pattern, card_financial_account_id: card[:id], transfer_id: transfer[:id],
                     created: transfer[:created], debit_total: total }
        end
        result
      end

      # Intereses y otros cargos del pago del corte: lo único de este movimiento que cuenta como gasto.
      def register_interest(user_id, account_id, card, residual, day, client_key)
        category = fee_category(user_id, account_id)
        @create_transaction.call(
          user_id: user_id, account_id: account_id, date: day.iso8601, concept: "#{INTEREST_CONCEPT} #{card[:name]}",
          amount: residual, transaction_type: "expense", category_id: category.id, source: "gmail", status: "confirmed",
          payment_source: "debit",
          metadata: { "kind" => "card_interest_fee", "card_payment_client_key" => client_key,
                      "card_financial_account_id" => card[:id], "source_event_id" => "#{client_key}:fee" }
        )
      end

      def fee_category(user_id, account_id)
        fee = Finanzas::Interactors::CreateAccountTransfer::FEE_CATEGORY
        ::Category.find_by(account_id: account_id, code: fee[:code]) ||
          ::Category.create!(fee.merge(account_id: account_id, user_id: user_id, is_system: false))
      end

      def needs_review(user_id, account_id, total, day, concept, client_key, decision)
        metadata = { "source_event_id" => client_key, "review_reason" => decision[:reason], "kind" => "credit_card_payment",
                     "suggested_pattern" => decision[:suggested_pattern],
                     "candidate_card_ids" => decision[:candidate_card_ids] }.compact
        txn = @create_transaction.call(
          user_id: user_id, account_id: account_id, date: day.iso8601, concept: concept, amount: total,
          transaction_type: "expense", source: "gmail", status: "pending", payment_source: "debit", metadata: metadata
        )
        { status: "needs_review", card_financial_account_id: nil, transaction_id: txn.id, review_reason: decision[:reason],
          suggested_pattern: decision[:suggested_pattern], created: true }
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
