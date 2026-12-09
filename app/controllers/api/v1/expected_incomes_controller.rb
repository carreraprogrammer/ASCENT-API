module Api
  module V1
    # ASC-10: ingresos extraordinarios esperados (la prima de diciembre). Entran a la proyección del flujo de caja y
    # salen cuando llega el ingreso real (se cumplen al leerlos).
    class ExpectedIncomesController < Api::V1::BaseController
      skip_after_action :verify_authorized
      skip_after_action :verify_policy_scoped

      def index
        return unless require_scope!("income_sources:read")

        # Lectura pura: el cumplimiento se calcula en memoria y no se persiste.
        rows = Finanzas::Interactors::ReconcileExpectedIncomes.new.preview(account_id: current_account.id)
        render json: Finanzas::Presenters::ExpectedIncomePresenter.collection(rows)
      end

      # Persiste el cumplimiento de los esperados que ya tienen su ingreso real.
      def reconcile
        return unless require_scope!("income_sources:update")

        count = Finanzas::Interactors::ReconcileExpectedIncomes.new.call(account_id: current_account.id)
        render json: { meta: { fulfilled: count } }
      end

      def create
        return unless require_scope!("income_sources:update")

        attrs = create_params.merge(user_id: current_owner_user_id, account_id: current_account.id)
        render json: Finanzas::Presenters::ExpectedIncomePresenter.single(repo.create(attrs)), status: :created
      rescue Finanzas::Errors::InvalidTransaction => e
        render_unprocessable(e.message)
      end

      def destroy
        return unless require_scope!("income_sources:update")

        repo.destroy(params[:id], account_id: current_account.id)
        head :no_content
      rescue ActiveRecord::RecordNotFound => e
        render json: { errors: [ { status: "404", detail: e.message } ] }, status: :not_found
      end

      private

      def create_params
        params.permit(:name, :date, :amount, :currency).to_h.symbolize_keys.reject { |_, v| v.blank? }
      end

      def repo
        @repo ||= Finanzas::Repositories::ExpectedIncomeRepository.new
      end
    end
  end
end
