module Api
  module V1
    # ASC-6: cuentas de dinero con moneda (COP/USD) y tipo (activo/pasivo).
    class FinancialAccountsController < Api::V1::BaseController
      skip_after_action :verify_authorized
      skip_after_action :verify_policy_scoped

      rescue_from Finanzas::Errors::CurrencyError, with: :render_currency_error
      rescue_from Finanzas::Errors::FinancialAccountNotFound do |e|
        render json: { errors: [ { status: "404", code: "not_found", detail: e.message } ] }, status: :not_found
      end

      def index
        return unless require_scope!("summary:read")
        result = interactor.list(account_id: current_account.id,
                                 include_archived: ActiveModel::Type::Boolean.new.cast(params[:include_archived]))
        render json: Finanzas::Presenters::FinancialAccountPresenter.collection(result)
      end

      def create
        return unless require_scope!("transactions:create")
        account = interactor.create(account_id: current_account.id, **create_params)
        render json: Finanzas::Presenters::FinancialAccountPresenter.single(account), status: :created
      end

      def update
        return unless require_scope!("transactions:create")
        # ASC-10: terminación y fechas de la tarjeta (corte, límite de pago, día en que suele pagar).
        attrs = params.permit(:name, :kind, :institution, :archived, :currency, :terminacion, :dia_corte, :dia_limite_pago,
                              :dia_habitual_pago).to_h.symbolize_keys
        account = interactor.update(account_id: current_account.id, id: params[:id], attrs: attrs)
        render json: Finanzas::Presenters::FinancialAccountPresenter.single(account)
      end

      def initial_balance
        return unless require_scope!("transactions:create")
        p = params.permit(:amount, :date, :description, :client_key).to_h.symbolize_keys
        adj = interactor.record_initial_balance(account_id: current_account.id, financial_account_id: params[:id], **p)
        render json: Finanzas::Presenters::FinancialAccountPresenter.adjustment(adj.except(:created)),
               status: adj[:created] ? :created : :ok
      end

      private

      def create_params
        params.permit(:name, :currency, :kind, :institution, :initial_balance, :initial_balance_date,
                      :terminacion, :dia_corte, :dia_limite_pago, :dia_habitual_pago).to_h.symbolize_keys
      end

      def interactor
        @interactor ||= Finanzas::Interactors::ManageFinancialAccounts.new
      end

      def render_currency_error(e)
        render json: { errors: [ { status: "422", code: e.code, detail: e.message } ] }, status: :unprocessable_entity
      end
    end
  end
end
