module Api
  module V1
    # ASC-6: TRM del día (datos.gov.co, cacheada por día).
    class ExchangeRatesController < Api::V1::BaseController
      skip_after_action :verify_authorized
      skip_after_action :verify_policy_scoped

      def show
        return unless require_scope!("summary:read")
        date = params[:date].present? ? Date.iso8601(params[:date]) : nil
        rate = Finanzas::Interactors::ResolveExchangeRate.new.call(currency: params[:currency].presence || "USD", date: date)
        render json: { data: rate }
      rescue Date::Error
        render json: { errors: [ { status: "422", code: "validation_error", detail: "date debe ser YYYY-MM-DD" } ] }, status: :unprocessable_entity
      rescue Finanzas::Errors::CurrencyError => e
        render json: { errors: [ { status: "422", code: e.code, detail: e.message } ] }, status: :unprocessable_entity
      rescue Finanzas::Errors::ExchangeRateUnavailable => e
        render json: { errors: [ { status: "502", code: "exchange_rate_unavailable", detail: e.message } ] }, status: :bad_gateway
      end
    end
  end
end
