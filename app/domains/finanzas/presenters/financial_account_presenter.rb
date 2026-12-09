module Finanzas
  module Presenters
    # ASC-6: cuentas de dinero con su saldo en su moneda y el equivalente en COP.
    class FinancialAccountPresenter
      ATTRS = %i[name currency kind institution is_default archived balance balance_cop exchange_rate].freeze

      def self.collection(result)
        {
          data: result[:accounts].map { |acc| resource(acc) },
          meta: result.slice(:main_currency, :total_cop, :assets_cop, :liabilities_cop, :note)
        }
      end

      def self.single(account)
        { data: resource(account) }
      end

      def self.resource(account)
        { id: account[:id]&.to_s, type: "financial_accounts", attributes: account.slice(*ATTRS).merge(card_attributes(account)) }
      end

      # ASC-10: terminación y las tres fechas de la tarjeta (nil en las cuentas que no son tarjeta).
      def self.card_attributes(account)
        metadata = account[:metadata] || {}
        card = account[:kind] == "liability" && metadata["card_last4"].present?
        {
          terminacion: card ? metadata["card_last4"].to_s : nil,
          dia_corte: card ? metadata["card_cut_day"]&.to_i : nil,
          dia_limite_pago: card ? metadata["card_payment_due_day"]&.to_i : nil,
          dia_habitual_pago: card ? (metadata["card_usual_pay_day"] || metadata["debit_day"])&.to_i : nil,
          fechas_supuestas: card ? metadata["card_dates_assumed"] == true : nil
        }
      end

      def self.adjustment(adj)
        { data: { id: adj[:id].to_s, type: "balance_adjustments", attributes: adj.except(:id) } }
      end

      def self.transfer(transfer)
        { data: transfer_resource(transfer) }
      end

      def self.transfer_resource(transfer)
        { id: transfer[:id].to_s, type: "account_transfers", attributes: transfer.except(:id) }
      end
    end
  end
end
