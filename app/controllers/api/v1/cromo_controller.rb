module Api
  module V1
    # ASC-7: los endpoints de las herramientas del cromo (el MCP del servicio de agentes).
    #
    # Solo el service account del agente, con X-Account-Id y los scopes de su delegación. Todo lo que entra va dentro
    # de `cromo` (en el query o en el cuerpo), que está filtrado de los logs: nada financiero llega a un log.
    # Escrituras: auditadas e idempotentes (Finanzas::Interactors::Cromo::RunAuditedWrite). Quién: X-Cromo-Actor
    # (sub del token del cerebro) y X-Cromo-Client (client_id); llave: Idempotency-Key. No hay borrados.
    # La cuenta demo es de solo lectura (ApplicationController#enforce_demo_read_only! responde 403 antes de llegar aquí).
    class CromoController < Api::V1::BaseController
      skip_after_action :verify_authorized
      skip_after_action :verify_policy_scoped
      before_action :require_service_account!

      INPUT_KEYS = %i[
        from to page per_page q transaction_type status category_id category_code subcategory_id subcategory_code
        payment_source month year id date concept amount income_source_id debt_id recurring_obligation_id
        name debt_type original_amount current_balance monthly_payment interest_rate payoff_date notes
        due_day active source_type source_id end_date amount_limit
        currency kind institution description from_account_id from_currency to_account_id to_currency from_amount
        to_amount fee_amount
        transaction_id obligation_id period days payment_type interest pause_until cadence classification
        expected_day_from expected_day_to day_of_week
      ].freeze

      rescue_from Finanzas::CromoErrors::Invalid do |e|
        render json: { errors: [ { status: "422", code: "validation_error", detail: e.message } ] }, status: :unprocessable_entity
      end
      rescue_from Finanzas::CromoErrors::NotFound do |e|
        render json: { errors: [ { status: "404", code: "not_found", detail: e.message } ] }, status: :not_found
      end
      # ASC-6: errores de cuentas y monedas (no_account_for_currency, same_account, ...), con su código.
      rescue_from Finanzas::Errors::CurrencyError do |e|
        render json: { errors: [ { status: "422", code: e.code, detail: e.message } ] }, status: :unprocessable_entity
      end
      rescue_from Finanzas::Errors::ExchangeRateUnavailable do
        render json: { errors: [ { status: "502", code: "exchange_rate_unavailable", detail: "No hay TRM disponible" } ] },
               status: :bad_gateway
      end
      rescue_from Finanzas::CromoErrors::IdempotencyConflict do |e|
        render json: { errors: [ { status: "409", code: "idempotency_conflict", detail: e.message } ] }, status: :conflict
      end

      # GET /api/v1/cromo/transactions — listar_transacciones
      def transactions
        return unless require_scope!("transactions:read")

        result = Finanzas::Interactors::Cromo::ListTransactionsInRange.new.call(
          account_id: current_account.id, from: input[:from], to: input[:to],
          filters: input.slice(:transaction_type, :status, :category_id, :category_code, :subcategory_id,
                               :subcategory_code, :payment_source, :q).to_h.symbolize_keys.compact_blank,
          page: input[:page], per_page: input[:per_page]
        )
        render json: result
      end

      # GET /api/v1/cromo/transactions/:id — una transacción para explicar su clasificación (ASC-14). Sin la metadata
      # completa (puede traer el texto del correo).
      def show_transaction
        return unless require_scope!("transactions:read")

        render json: { data: Finanzas::Interactors::Cromo::GetTransaction.new.call(account_id: current_account.id,
                                                                                    id: params[:id]) }
      end

      # GET /api/v1/cromo/period_summary — resumen_periodo
      def period_summary
        return unless require_scope!("transactions:read")

        render json: { data: Finanzas::Interactors::Cromo::SummarizePeriod.new.call(
          account_id: current_account.id, from: input[:from], to: input[:to]
        ) }
      end

      # GET /api/v1/cromo/budget — presupuesto
      def budget
        return unless require_scope!("budgets:read")

        today = Time.current.in_time_zone("America/Bogota").to_date
        render json: { data: Finanzas::Interactors::Cromo::CompareBudgetWithSpending.new.call(
          account_id: current_account.id, month: input[:month].presence || today.month, year: input[:year].presence || today.year
        ) }
      end

      # POST /api/v1/cromo/transactions/:id/confirm — confirmar_transaccion
      def confirm_transaction
        return unless require_scope!("transactions:update")

        audited("confirmar_transaccion", request_input: { id: params[:id] }) do
          Finanzas::Interactors::Cromo::ConfirmTransaction.new.call(account_id: current_account.id, id: params[:id])
        end
      end

      # POST /api/v1/cromo/transactions/:id/reclassify — reclasificar_transaccion
      def reclassify_transaction
        return unless require_scope!("transactions:update")

        changes = input.slice(*Finanzas::Interactors::Cromo::ReclassifyTransaction::FIELDS,
                              *Finanzas::Interactors::Cromo::ReclassifyTransaction::EXTRAS, :category_code, :subcategory_code)
        # ASC-14: ligar una deuda o una obligación además exige el scope de esa escritura.
        # Desligar (llave presente con null) exige lo mismo.
        return if changes.key?(:debt_id) && !require_scope!("debts:update")
        return if changes.key?(:recurring_obligation_id) && !require_scope!("recurring_obligations:update")

        audited("reclasificar_transaccion", request_input: changes.merge(id: params[:id])) do
          Finanzas::Interactors::Cromo::ReclassifyTransaction.new.call(account_id: current_account.id, id: params[:id],
                                                                        changes: changes)
        end
      end

      # POST /api/v1/cromo/expenses — registrar_gasto
      def create_expense
        register("expense", "registrar_gasto")
      end

      # POST /api/v1/cromo/incomes — registrar_ingreso
      def create_income
        register("income", "registrar_ingreso")
      end

      # POST /api/v1/cromo/debts — crear_o_editar_deuda
      def upsert_debt
        return unless require_scope!("debts:update")

        audited("crear_o_editar_deuda") do
          Finanzas::Interactors::Cromo::UpsertDebt.new.call(account_id: current_account.id, user_id: current_owner_user_id,
                                                            attrs: input)
        end
      end

      # POST /api/v1/cromo/recurring_obligations — crear_o_editar_obligacion
      def upsert_obligation
        return unless require_scope!("recurring_obligations:update")

        audited("crear_o_editar_obligacion") do
          Finanzas::Interactors::Cromo::UpsertObligation.new.call(account_id: current_account.id,
                                                                  user_id: current_owner_user_id, attrs: input)
        end
      end

      # GET /api/v1/cromo/upcoming_obligations — obligaciones_proximas (ASC-14)
      def upcoming_obligations
        return unless require_scope!("recurring_obligations:read")

        render json: { data: Finanzas::Interactors::Cromo::ListUpcomingObligations.new.call(
          account_id: current_account.id, from: input[:from], days: input[:days]
        ) }
      end

      # POST /api/v1/cromo/obligation_payments — aplicar_pago_a_obligacion (ASC-14)
      def apply_obligation_payment
        return unless require_scope!("recurring_obligations:update")

        audited("aplicar_pago_a_obligacion") do
          Finanzas::Interactors::Cromo::ApplyObligationPayment.new.apply(
            account_id: current_account.id, transaction_id: input[:transaction_id], obligation_id: input[:obligation_id],
            period: input[:period]
          )
        end
      end

      # POST /api/v1/cromo/obligation_payments/unapply — desaplicar_pago_a_obligacion (ASC-14)
      def unapply_obligation_payment
        return unless require_scope!("recurring_obligations:update")

        audited("desaplicar_pago_a_obligacion") do
          Finanzas::Interactors::Cromo::ApplyObligationPayment.new.unapply(account_id: current_account.id,
                                                                           transaction_id: input[:transaction_id])
        end
      end

      # POST /api/v1/cromo/debt_payments — registrar_pago_deuda (ASC-14)
      def debt_payment
        return unless require_scope!("debts:update")

        audited("registrar_pago_deuda") do
          Finanzas::Interactors::Cromo::ApplyDebtPayment.new.call(
            account_id: current_account.id, transaction_id: input[:transaction_id], debt_id: input[:debt_id],
            payment_type: input[:payment_type], interest: input[:interest]
          )
        end
      end

      # POST /api/v1/cromo/income_sources — crear_o_editar_fuente_de_ingreso (ASC-14)
      def upsert_income_source
        return unless require_scope!("income_sources:update")

        audited("crear_o_editar_fuente_de_ingreso") do
          Finanzas::Interactors::Cromo::UpsertIncomeSource.new.call(account_id: current_account.id,
                                                                    user_id: current_owner_user_id, attrs: input)
        end
      end

      # POST /api/v1/cromo/budgets — fijar_presupuesto
      def set_budget
        return unless require_scope!("budgets:create")

        audited("fijar_presupuesto") do
          Finanzas::Interactors::Cromo::SetBudget.new.call(account_id: current_account.id, user_id: current_owner_user_id,
                                                           attrs: input)
        end
      end

      # POST /api/v1/cromo/financial_accounts — crear_cuenta (ASC-6)
      def create_financial_account
        return unless require_scope!("transactions:create")

        audited("crear_cuenta") do
          Finanzas::Interactors::Cromo::CreateFinancialAccount.new.call(account_id: current_account.id, attrs: input)
        end
      end

      # POST /api/v1/cromo/financial_accounts/:id/initial_balance — registrar_saldo_inicial (ASC-6)
      def initial_balance
        return unless require_scope!("transactions:create")

        audited("registrar_saldo_inicial", request_input: input.merge(id: params[:id])) do
          Finanzas::Interactors::Cromo::RecordInitialBalance.new.call(
            account_id: current_account.id, financial_account_id: params[:id], attrs: input,
            idempotency_key: idempotency_key
          )
        end
      end

      # POST /api/v1/cromo/account_transfers — convertir_en_traslado, traslado nuevo (ASC-6)
      def create_transfer
        return unless require_scope!("transactions:create")

        audited("convertir_en_traslado") do
          Finanzas::Interactors::Cromo::CreateTransfer.new.call(account_id: current_account.id,
                                                                user_id: current_owner_user_id, attrs: input,
                                                                idempotency_key: idempotency_key)
        end
      end

      # POST /api/v1/cromo/transactions/convert_to_transfer — convertir_en_traslado de movimientos (ASC-6)
      def convert_to_transfer
        return unless require_scope!("transactions:create")
        return unless require_scope!("transactions:update")

        audited("convertir_en_traslado") do
          Finanzas::Interactors::Cromo::ConvertTransactionsToTransfer.new.call(account_id: current_account.id,
                                                                               user_id: current_owner_user_id,
                                                                               attrs: input)
        end
      end

      private

      def register(transaction_type, tool)
        return unless require_scope!("transactions:create")

        audited(tool) do
          Finanzas::Interactors::Cromo::RegisterTransaction.new.call(
            account_id: current_account.id, user_id: current_owner_user_id, transaction_type: transaction_type,
            attrs: input, idempotency_key: idempotency_key
          )
        end
      end

      def audited(tool, request_input: input, &operation)
        result = Finanzas::Interactors::Cromo::RunAuditedWrite.new.call(
          account_id: current_account.id, tool: tool, actor: request.headers["X-Cromo-Actor"],
          client_id: request.headers["X-Cromo-Client"], service_account_id: current_service_account.id,
          idempotency_key: idempotency_key, request: request_input.to_h, &operation
        )
        render json: { data: result }, status: result[:created] ? :created : :ok
      end

      def idempotency_key
        request.headers["Idempotency-Key"].presence
      end

      # Los argumentos de la herramienta. Escalares y nulos (un null explícito desvincula en reclasificar).
      def input
        @input ||= begin
          raw = params[:cromo]
          raw.respond_to?(:permit) ? raw.permit(*INPUT_KEYS, transaction_ids: [], omit_periods: [], payment_days: []).to_h.symbolize_keys : {}
        end
      end

      def require_service_account!
        return if service_account_request?

        render json: { errors: [ { status: "403", code: "forbidden", detail: "Solo para el agente del cromo" } ] },
               status: :forbidden
      end
    end
  end
end
