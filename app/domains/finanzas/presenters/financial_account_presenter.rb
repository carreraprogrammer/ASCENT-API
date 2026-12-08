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
        { id: account[:id]&.to_s, type: "financial_accounts", attributes: account.slice(*ATTRS) }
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
