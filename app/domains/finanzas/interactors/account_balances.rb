module Finanzas
  module Interactors
    # ASC-6: saldos por cuenta en su moneda y consolidado en COP (moneda principal).
    # Las cuentas en otra moneda se convierten con la TRM de hoy y el resultado lo indica
    # ("Incluye 1.700,00 USD a TRM de hoy (3.476,00)"). Los pasivos restan del total.
    class AccountBalances
      def initialize(repo: Finanzas::Repositories::FinancialAccountRepository.new,
                     rates: Finanzas::Interactors::ResolveExchangeRate.new)
        @repo  = repo
        @rates = rates
      end

      def call(account_id:, include_archived: false)
        balances = @repo.native_balances(account_id: account_id)
        accounts = @repo.all_for(account_id: account_id, include_archived: include_archived)
        if accounts.none? { |a| a[:is_default] }
          # Sin cuentas creadas todavía: la Principal es virtual (todo lo de antes del ticket).
          accounts.unshift(id: nil, name: Finanzas::Repositories::FinancialAccountRepository::DEFAULT_NAME,
                           currency: FinancialAccount::MAIN_CURRENCY, kind: "asset", institution: nil,
                           is_default: true, archived: false)
        end

        rows = accounts.map { |acc| with_balance(acc, balances[acc[:id] || :default]) }
        # Las archivadas no se listan por defecto, pero su saldo sigue contando en el total.
        hidden = balances.keys - rows.map { |r| r[:id] || :default }
        hidden_rows = hidden.filter_map do |fa_id|
          record = ::FinancialAccount.find_by(id: fa_id)
          record && with_balance({ id: record.id, currency: record.currency, kind: record.kind }, balances[fa_id])
        end

        all_rows = rows + hidden_rows
        assets      = all_rows.select { |r| r[:kind] == "asset" }.sum { |r| r[:balance_cop].to_i }
        liabilities = all_rows.select { |r| r[:kind] == "liability" }.sum { |r| r[:balance_cop].to_i }
        foreign     = all_rows.reject { |r| r[:currency] == FinancialAccount::MAIN_CURRENCY }

        {
          accounts: rows,
          main_currency: FinancialAccount::MAIN_CURRENCY,
          total_cop: assets - liabilities,
          assets_cop: assets,
          liabilities_cop: liabilities,
          foreign: rows.reject { |r| r[:currency] == FinancialAccount::MAIN_CURRENCY },
          note: note_for(foreign)
        }
      end

      private

      def with_balance(acc, native)
        native = (native || 0).to_d
        if acc[:currency] == FinancialAccount::MAIN_CURRENCY
          return acc.merge(balance: native.to_f, balance_cop: native.round.to_i, exchange_rate: nil)
        end

        rate = @rates.call(currency: acc[:currency])
        acc.merge(balance: native.round(2).to_f, balance_cop: (native * rate[:rate].to_d).round.to_i, exchange_rate: rate)
      rescue Finanzas::Errors::ExchangeRateUnavailable
        acc.merge(balance: native.round(2).to_f, balance_cop: nil, exchange_rate: nil)
      end

      def note_for(foreign)
        return nil if foreign.empty?

        parts = foreign.group_by { |r| r[:currency] }.map do |currency, rows|
          total = rows.sum { |r| r[:balance].to_d }
          rate  = rows.map { |r| r[:exchange_rate] }.compact.first
          next "#{fmt(total)} #{currency} sin TRM disponible (no suma al total)" unless rate

          suffix = rate[:fallback] ? ", del último día hábil #{rate[:source_date]}" : ""
          "#{fmt(total)} #{currency} a TRM de hoy (#{fmt(rate[:rate])}#{suffix})"
        end
        "Incluye #{parts.join('; ')}"
      end

      def fmt(value)
        ActiveSupport::NumberHelper.number_to_rounded(value, precision: 2, delimiter: ".", separator: ",")
      end
    end
  end
end
