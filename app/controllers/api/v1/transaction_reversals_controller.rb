module Api
  module V1
    # ASC-8: "Compra Reversada" de una tarjeta. Anula la compra y baja el pasivo; no borra nada.
    class TransactionReversalsController < Api::V1::BaseController
      skip_after_action :verify_authorized
      skip_after_action :verify_policy_scoped

      rescue_from Finanzas::Errors::CurrencyError do |e|
        status = e.code == "purchase_not_found" ? :not_found : :unprocessable_entity
        render json: { errors: [ { status: Rack::Utils.status_code(status).to_s, code: e.code, detail: e.message } ] }, status: status
      end

      def create
        return unless require_scope!("transactions:create")

        p = params.permit(:card_last4, :amount, :date, :client_key, :source).to_h.symbolize_keys
        result = Finanzas::Interactors::ReverseCardPurchase.new.call(account_id: current_account.id, **p)
        render json: { data: { id: result[:transaction_id].to_s, type: "transaction_reversals", attributes: result.except(:transaction_id).merge(transaction_id: result[:transaction_id]) } },
               status: result[:created] ? :created : :ok
      end
    end
  end
end
