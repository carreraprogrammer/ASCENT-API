module Finanzas
  module Repositories
    # ASC-6: traslados entre cuentas propias.
    class AccountTransferRepository
      def find_by_client_key(account_id:, client_key:)
        record = ::AccountTransfer.find_by(account_id: account_id, client_key: client_key)
        record && to_h(record)
      end

      def for_month(account_id:, month:, year:)
        ::AccountTransfer.includes(:from_financial_account, :to_financial_account)
                         .where(account_id: account_id, month: month.to_i, year: year.to_i)
                         .order(date: :desc, id: :desc)
                         .map { |r| to_h(r) }
      end

      # ASC-10: ids de las compras que ya cubrió un pago de tarjeta (metadata.matched_purchase_ids) desde una fecha.
      def matched_purchase_ids(account_id:, to_account_id:, since:)
        ::AccountTransfer.where(account_id: account_id, to_financial_account_id: to_account_id)
                         .where("account_transfers.date >= ?", since)
                         .pluck(:metadata)
                         .flat_map { |m| Array(m["matched_purchase_ids"]).map(&:to_i) }
      end

      def create(attrs)
        to_h(::AccountTransfer.create!(attrs))
      rescue ActiveRecord::RecordInvalid => e
        raise Finanzas::Errors::CurrencyError.new(e.record.errors.full_messages.join(", "))
      end

      def attach_fee!(id, transaction_id:)
        ::AccountTransfer.where(id: id).update_all(fee_transaction_id: transaction_id, updated_at: Time.current)
        to_h(::AccountTransfer.find(id))
      end

      private

      def to_h(record)
        from_amount = record.from_amount.to_d
        to_amount   = record.to_amount.to_d
        {
          id: record.id,
          from_account_id: record.from_financial_account_id,
          to_account_id: record.to_financial_account_id,
          from_currency: record.from_financial_account.currency,
          to_currency: record.to_financial_account.currency,
          from_amount: from_amount.to_f,
          to_amount: to_amount.to_f,
          implied_rate: implied_rate(record, from_amount, to_amount),
          reference_rate: record.metadata["reference_rate"],
          fee_amount_cop: record.fee_amount_cop,
          fee_side: record.fee_side,
          fee_transaction_id: record.fee_transaction_id,
          date: record.date.iso8601,
          description: record.description,
          pattern: record.metadata["pattern"],
          client_key: record.client_key
        }
      end

      # Tasa implícita en COP por unidad de la moneda extranjera (nil si ambas monedas coinciden).
      def implied_rate(record, from_amount, to_amount)
        from_cur = record.from_financial_account.currency
        to_cur   = record.to_financial_account.currency
        return nil if from_cur == to_cur

        cop, foreign = from_cur == FinancialAccount::MAIN_CURRENCY ? [ from_amount, to_amount ] : [ to_amount, from_amount ]
        (cop / foreign).round(2).to_f
      end
    end
  end
end
