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
        return create_card_payment if params[:kind] == "credit_card_payment"

        p = params.permit(:from_account_id, :from_currency, :to_account_id, :to_currency, :from_amount, :to_amount,
                          :fee_amount, :date, :description, :client_key).to_h.symbolize_keys
        transfer = Finanzas::Interactors::CreateAccountTransfer.new.call(
          user_id: current_owner_user_id, account_id: current_account.id, **p
        )
        render json: Finanzas::Presenters::FinancialAccountPresenter.transfer(transfer),
               status: transfer[:created] ? :created : :ok
      end

      private

      # ASC-8/ASC-10: pago de tarjeta (abono suelto o pago del corte). La tarjeta y el patrón no se indican: se deciden
      # por monto, compras recientes, saldo y ventana del corte. Aplicado o pendiente nuevo (needs_review, sin mover
      # saldos): 201. Repetición o pago anterior al 9 dic 2026 (skipped): 200.
      def create_card_payment
        p = params.permit(:from_amount, :date, :description, :client_key).to_h.symbolize_keys
        result = Finanzas::Interactors::RegisterCardPayment.new.call(
          user_id: current_owner_user_id, account_id: current_account.id, amount: p[:from_amount], date: p[:date],
          concept: p[:description], client_key: p[:client_key]
        )
        render json: { data: { id: (result[:transfer_id] || result[:transaction_id]).to_s, type: "account_transfers",
                               attributes: result.except(:transfer_id, :created).merge(kind: "credit_card_payment") } },
               status: result[:created] ? :created : :ok
      end
    end
  end
end
