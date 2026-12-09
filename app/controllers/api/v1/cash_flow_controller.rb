module Api
  module V1
    # ASC-8: flujo de caja siempre visible (pesos, dólares, tarjeta por pagar, neto y proyección).
    class CashFlowController < Api::V1::BaseController
      skip_after_action :verify_authorized
      skip_after_action :verify_policy_scoped

      def show
        return unless require_scope!("summary:read")

        result = Finanzas::Interactors::CashFlow.new.call(account_id: current_account.id)
        render json: Finanzas::Presenters::CashFlowPresenter.single(result)
      end
    end
  end
end
