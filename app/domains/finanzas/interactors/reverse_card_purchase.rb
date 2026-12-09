module Finanzas
  module Interactors
    # ASC-8: "Compra Reversada" del banco. Busca la compra confirmada de esa tarjeta (terminación) con el mismo
    # monto, la más reciente hasta la fecha del reverso, y la anula: deja de ser gasto del mes y deja de
    # sumar al pasivo de la tarjeta. La transacción no se borra: pasa a status "transfer" (fuera de gastos
    # y de saldos, como las conversiones a traslado) con metadata.reversal. Idempotente por client_key.
    class ReverseCardPurchase
      def initialize(accounts: Finanzas::Repositories::FinancialAccountRepository.new,
                     transactions: Finanzas::Repositories::TransactionRepository.new)
        @accounts = accounts
        @transactions = transactions
      end

      # @return [Hash] { status: "reversed", transaction_id:, card_financial_account_id:, created: }
      def call(account_id:, card_last4:, amount:, date: nil, client_key: nil, source: nil)
        amount = BigDecimal(amount.to_s).round.to_i
        raise Finanzas::Errors::CurrencyError.new("amount debe ser positivo") unless amount.positive?

        if client_key.present?
          done = ::Transaction.where(account_id: account_id).where("metadata->'reversal'->>'client_key' = ?", client_key.to_s).first
          return result(done, created: false) if done
        end

        last4 = card_last4.to_s.gsub(/\D/, "").last(4)
        card = @accounts.cards_for(account_id: account_id).find { |c| c[:metadata]["card_last4"].to_s == last4 }
        raise Finanzas::Errors::CurrencyError.new("No hay una tarjeta terminada en #{last4.presence || '?'}", code: "unknown_card") unless card

        day = parse_date(date)
        purchase = ::Transaction.where(account_id: account_id, financial_account_id: card[:id], transaction_type: "expense",
                                       status: "confirmed", amount: amount)
                                .where("date <= ?", day.iso8601).order(date: :desc, id: :desc).first
        raise Finanzas::Errors::CurrencyError.new("No hay una compra de #{amount} en la tarjeta #{last4} para reversar", code: "purchase_not_found") unless purchase

        metadata = purchase.metadata.to_h.merge(
          "reversal" => { "client_key" => client_key.presence, "date" => day.iso8601, "source" => source.presence,
                          "previous_status" => purchase.status }.compact
        )
        @transactions.update(purchase.id, { status: Transaction::TRANSFER_STATUS, metadata: metadata }, account_id: account_id)
        result(purchase.reload, created: true)
      end

      private

      def result(txn, created:)
        { status: "reversed", transaction_id: txn.id, card_financial_account_id: txn.financial_account_id, created: created }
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
