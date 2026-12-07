module Api
  module V1
    # ASC-6: traslados entre cuentas propias (con dos montos cuando las monedas difieren).
    class AccountTransfersController < Api::V1::BaseController
      skip_after_action :verify_authorized
      skip_after_action :verify_policy_scoped

      rescue_from Finanzas::Errors::CurrencyError do |e|
        render json: { errors: [ { status: "422", code: e.code, detail: e.message } ] }, status: :unprocessable_entity
      end

      def index
        return unless require_scope!("summary:read")
        now = Time.now.utc - 5 * 3600
        transfers = Finanzas::Repositories::AccountTransferRepository.new.for_month(
          account_id: current_account.id, month: params[:month] || now.month, year: params[:year] || now.year
        )
        render json: { data: transfers.map { |t| Finanzas::Presenters::FinancialAccountPresenter.transfer_resource(t) } }
      end

      def create
        return unless require_scope!("transactions:create")
        p = params.permit(:from_account_id, :from_currency, :to_account_id, :to_currency, :from_amount, :to_amount,
                          :fee_amount, :date, :description, :client_key).to_h.symbolize_keys
        transfer = Finanzas::Interactors::CreateAccountTransfer.new.call(
          user_id: current_owner_user_id, account_id: current_account.id, **p
        )
        render json: Finanzas::Presenters::FinancialAccountPresenter.transfer(transfer),
               status: transfer[:created] ? :created : :ok
      end
    end
  end
end
