module Finanzas
  module Interactors
    # ASC-6: alta, edición y saldo inicial de cuentas de dinero. El saldo inicial es un
    # balance_adjustment (PR #10), nunca una transacción: no toca ingresos, gastos ni presupuestos.
    class ManageFinancialAccounts
      def initialize(repo: Finanzas::Repositories::FinancialAccountRepository.new,
                     rates: Finanzas::Interactors::ResolveExchangeRate.new,
                     balances: nil)
        @repo     = repo
        @rates    = rates
        @balances = balances || Finanzas::Interactors::AccountBalances.new(repo: repo, rates: rates)
      end

      # Solo lectura: si el tenant aún no tiene cuentas, la Principal sale virtual (id nil) y no se
      # crea nada (así un GET sobre la cuenta demo no escribe).
      def list(account_id:, include_archived: false)
        @balances.call(account_id: account_id, include_archived: include_archived)
      end

      def create(account_id:, name:, currency: nil, kind: nil, institution: nil, initial_balance: nil, initial_balance_date: nil,
                     terminacion: nil, dia_corte: nil, dia_limite_pago: nil, dia_habitual_pago: nil)
        @repo.ensure_default!(account_id: account_id)
        account = nil
        ActiveRecord::Base.transaction do
          account = @repo.create(account_id: account_id, name: name, currency: currency.presence || FinancialAccount::MAIN_CURRENCY,
                                 kind: kind.presence || "asset", institution: institution)
          card = { terminacion: terminacion, dia_corte: dia_corte, dia_limite_pago: dia_limite_pago,
                   dia_habitual_pago: dia_habitual_pago }.reject { |_, v| v.to_s.strip.empty? }
          @repo.update(account[:id], account_id: account_id, attrs: card) if card.any?
          if initial_balance.present? && BigDecimal(initial_balance.to_s).nonzero?
            record_initial_balance(account_id: account_id, financial_account_id: account[:id], amount: initial_balance,
                                   date: initial_balance_date)
          end
        end
        with_balance(account_id, account[:id])
      end

      def update(account_id:, id:, attrs:)
        @repo.update(id, account_id: account_id, attrs: attrs)
        with_balance(account_id, id.to_i)
      end

      # @return [Hash] ajuste + created: true|false (idempotente por client_key)
      def record_initial_balance(account_id:, financial_account_id:, amount:, date: nil, description: nil, client_key: nil)
        account = @repo.find(financial_account_id, account_id: account_id)
        if client_key.present?
          existing = ::BalanceAdjustment.find_by(account_id: account_id, client_key: client_key)
          return adjustment_h(existing).merge(created: false) if existing
        end

        date = date.present? ? Date.iso8601(date.to_s) : (Time.now.utc - 5 * 3600).to_date
        native = BigDecimal(amount.to_s).round(2)
        raise Finanzas::Errors::CurrencyError.new("amount no puede ser 0") if native.zero?

        rate = account[:currency] == FinancialAccount::MAIN_CURRENCY ? nil : @rates.call(currency: account[:currency], date: date)
        amount_cop = rate ? (native * rate[:rate].to_d).round.to_i : native.round.to_i
        amount_cop = native.positive? ? 1 : -1 if amount_cop.zero? # balance_adjustments.amount no admite 0
        record = ::BalanceAdjustment.create!(
          account_id: account_id, financial_account_id: account[:id], date: date,
          amount: amount_cop,
          description: description.presence || "Saldo inicial", currency: account[:currency],
          original_amount: rate ? native : nil, client_key: client_key.presence,
          metadata: { "kind" => "initial_balance", "fx" => rate&.stringify_keys }.compact
        )
        adjustment_h(record).merge(created: true)
      rescue Date::Error, ArgumentError
        raise Finanzas::Errors::CurrencyError.new("Monto o fecha inválidos")
      rescue Finanzas::Errors::ExchangeRateUnavailable => e
        raise Finanzas::Errors::CurrencyError.new(e.message, code: "exchange_rate_unavailable")
      rescue ActiveRecord::RecordNotUnique
        adjustment_h(::BalanceAdjustment.find_by!(account_id: account_id, client_key: client_key)).merge(created: false)
      end

      private

      def with_balance(account_id, id)
        @balances.call(account_id: account_id, include_archived: true)[:accounts].find { |a| a[:id] == id }
      end

      def adjustment_h(record)
        {
          id: record.id, financial_account_id: record.financial_account_id, date: record.date.iso8601,
          description: record.description, currency: record.currency,
          amount_native: (record.original_amount || record.amount).to_f, amount_cop: record.amount,
          client_key: record.client_key
        }
      end
    end
  end
end
