module Api
  module V1
    class IncomeSourcesController < Api::V1::BaseController
      skip_after_action :verify_authorized
      skip_after_action :verify_policy_scoped

      def index
        return unless require_scope!("income_sources:read")
        sources = repo.for_account(
          current_account.id,
          filters: income_source_filters,
          sort_by: params[:sort_by],
          sort_dir: normalized_sort_dir(params[:sort_dir], default: "asc")
        )
        render json: { data: with_cop_equivalent(sources) }
      end

      def create
        return unless require_scope!("income_sources:update")
        source = repo.create(allowed_params.merge(user_id: current_owner_user_id, account_id: current_account.id))
        render json: { data: with_cop_equivalent([ source ]).first }, status: :created
      rescue => e
        render_unprocessable(e.message)
      end

      def update
        return unless require_scope!("income_sources:update")
        source = repo.update(params[:id], allowed_params, account_id: current_account.id)
        render json: { data: with_cop_equivalent([ source ]).first }
      rescue ActiveRecord::RecordNotFound => e
        render json: { errors: [ { status: "404", detail: e.message } ] }, status: :not_found
      rescue => e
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

      # ASC-8: expected_amount_cop se calcula al responder (TRM del día) y no se almacena.
      # En COP es expected_amount; en USD, expected_amount_native por la TRM (nil si no hay TRM).
      def with_cop_equivalent(sources)
        rate = nil
        sources.map do |source|
          cop = if source[:currency].to_s.upcase == "USD" && source[:expected_amount_native]
            rate = usd_rate if rate.nil?
            rate ? (source[:expected_amount_native].to_d * rate.to_d).round.to_i : nil
          else
            source[:expected_amount]
          end
          source.merge(expected_amount_cop: cop)
        end
      end

      def usd_rate
        Finanzas::Interactors::ResolveExchangeRate.new.call(currency: "USD")[:rate] || false
      rescue Finanzas::Errors::ExchangeRateUnavailable
        false
      end

      def repo
        @repo ||= Finanzas::Repositories::IncomeSourceRepository.new
      end

      def allowed_params
        params.permit(
          :name,
          :expected_day_from,
          :expected_day_to,
          :expected_amount,
          :classification,
          :cadence,
          :reliability_score,
          :last_confirmed_at,
          :evidence_source,
          :notes,
          :is_variable,
          :active,
          :currency,               # ASC-6
          :expected_amount_native, # ASC-6: monto en la moneda de la fuente; expected_amount sigue en COP
          :day_of_week,            # ASC-10: día de la semana de una fuente semanal (0 domingo .. 6 sábado; jueves = 4)
          schedules: [ :ordinal, :label, :expected_day_from, :expected_day_to, :expected_amount ]
        ).to_h.symbolize_keys
      end

      def income_source_filters
        active_filter = params.key?(:active) ? normalized_boolean_filter(params[:active]) : true
        {
          q: normalized_presence(params[:q]),
          active: active_filter,
          is_variable: normalized_boolean_filter(params[:is_variable])
        }.compact
      end
    end
  end
end
