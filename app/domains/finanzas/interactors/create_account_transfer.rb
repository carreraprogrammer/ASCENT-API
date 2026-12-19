module Finanzas
  module Interactors
    # ASC-6: traslado entre cuentas propias. Guarda los dos montos reales (lo que salió y lo que
    # entró); no es ingreso ni gasto. Si hay pérdida contra la TRM del día (o una comisión explícita
    # en COP), se registra como gasto confirmado en "Costos financieros", ligado al lado en COP del
    # traslado. Para no descontarla dos veces, ese lado del traslado se mueve por el monto bruto
    # (monto real + comisión) y el gasto resta la comisión: el saldo final es el monto real.
    # Idempotente por client_key.
    class CreateAccountTransfer
      FEE_CATEGORY = {
        code: "costos_financieros", name: "Costos financieros", category_type: "necessary",
        color: "#8E5A9B", icon: "swapHorizontalOutline"
      }.freeze

      def initialize(accounts: Finanzas::Repositories::FinancialAccountRepository.new,
                     transfers: Finanzas::Repositories::AccountTransferRepository.new,
                     rates: Finanzas::Interactors::ResolveExchangeRate.new,
                     create_transaction: Finanzas::Interactors::CreateTransaction.new)
        @accounts  = accounts
        @transfers = transfers
        @rates     = rates
        @create_transaction = create_transaction
      end

      # @return [Hash] traslado + created: true|false
      def call(user_id:, account_id:, from_amount:, client_key: nil, from_account_id: nil, from_currency: nil,
               to_account_id: nil, to_currency: nil, to_amount: nil, fee_amount: nil, date: nil, description: nil,
               metadata: {})
        client_key = client_key.presence || SecureRandom.uuid
        existing = @transfers.find_by_client_key(account_id: account_id, client_key: client_key)
        return existing.merge(created: false) if existing

        @accounts.ensure_default!(account_id: account_id)
        from = resolve_account(account_id, from_account_id, from_currency, fallback_default: false)
        to   = resolve_account(account_id, to_account_id, to_currency, fallback_default: true)
        raise Finanzas::Errors::CurrencyError.new("Origen y destino son la misma cuenta", code: "same_account") if from[:id] == to[:id]

        date = parse_date(date)
        from_amount = positive_decimal(from_amount, "from_amount")
        to_amount = if to_amount.blank? && from[:currency] == to[:currency]
          from_amount
        else
          positive_decimal(to_amount, "to_amount")
        end

        validate_plausible_conversion!(from, to, from_amount, to_amount)

        reference = reference_rate(from, to, date)
        fee_cop, fee_side, fx_gain = compute_fee(from, to, from_amount, to_amount, reference, fee_amount)

        result = nil
        ActiveRecord::Base.transaction do
          transfer = @transfers.create(
            account_id: account_id, from_financial_account_id: from[:id], to_financial_account_id: to[:id],
            from_amount: from_amount, to_amount: to_amount, date: date, year: date.year, month: date.month,
            description: description.presence || default_description(from, to),
            reference_rate: reference&.dig(:rate), fee_amount_cop: fee_cop, fee_side: fee_side, client_key: client_key,
            metadata: transfer_metadata(reference, fx_gain, metadata)
          )
          if fee_cop.positive?
            fee_txn = create_fee_transaction(user_id, account_id, transfer, fee_cop, fee_side == "to" ? to : from, date)
            transfer = @transfers.attach_fee!(transfer[:id], transaction_id: fee_txn.id)
          end
          result = transfer
        end
        result.merge(created: true)
      rescue ActiveRecord::RecordNotUnique
        existing = @transfers.find_by_client_key(account_id: account_id, client_key: client_key)
        raise unless existing

        existing.merge(created: false)
      end

      private

      # ASC-10: metadata extra del llamador (por ejemplo el patrón del pago de tarjeta y las compras que cubrió).
      def transfer_metadata(reference, fx_gain, extra)
        { "reference_rate" => reference&.stringify_keys, "fx_gain_cop" => fx_gain }.compact.merge((extra || {}).to_h.stringify_keys)
      end

      def resolve_account(account_id, id, currency, fallback_default:)
        return @accounts.find(id, account_id: account_id) if id.present?
        return @accounts.find_unique_by_currency(account_id: account_id, currency: currency) if currency.present?
        return @accounts.ensure_default!(account_id: account_id) if fallback_default

        raise Finanzas::Errors::CurrencyError.new("Falta la cuenta de origen (from_account_id o from_currency)")
      rescue Finanzas::Errors::FinancialAccountNotFound => e
        raise Finanzas::Errors::CurrencyError.new(e.message, code: "account_not_found")
      end

      # ASC-14: una moneda extranjera vale más que un peso, así que en una conversión el monto en esa moneda tiene que
      # ser menor que el monto en pesos. Si no (p. ej. 500 USD -> 450 COP, o los montos cruzados de lado), no hay una
      # conversión posible: se rechaza en vez de registrar un "costo de conversión" gigante.
      def validate_plausible_conversion!(from, to, from_amount, to_amount)
        main = FinancialAccount::MAIN_CURRENCY
        return if from[:currency] == to[:currency]

        foreign_amount, cop_amount =
          if to[:currency] == main && from[:currency] != main then [ from_amount, to_amount ]
          elsif from[:currency] == main && to[:currency] != main then [ to_amount, from_amount ]
          end
        return if foreign_amount.nil? || foreign_amount < cop_amount

        raise Finanzas::Errors::CurrencyError.new(
          "El monto en #{from[:currency] == main ? to[:currency] : from[:currency]} no puede ser mayor o igual al monto en COP",
          code: "implausible_conversion"
        )
      end

      # TRM del día para la moneda extranjera del traslado (nil si ambas cuentas comparten moneda).
      def reference_rate(from, to, date)
        return nil if from[:currency] == to[:currency]

        foreign = [ from[:currency], to[:currency] ].find { |c| c != FinancialAccount::MAIN_CURRENCY }
        @rates.call(currency: foreign, date: date)
      rescue Finanzas::Errors::ExchangeRateUnavailable
        nil
      end

      # Devuelve [comisión en COP, lado en COP al que se carga, ganancia cambiaria (solo se anota)].
      def compute_fee(from, to, from_amount, to_amount, reference, explicit_fee)
        cop_side = if from[:currency] == FinancialAccount::MAIN_CURRENCY then "from"
        elsif to[:currency] == FinancialAccount::MAIN_CURRENCY then "to"
        end

        if explicit_fee.present?
          fee = BigDecimal(explicit_fee.to_s).round.to_i
          raise Finanzas::Errors::CurrencyError.new("fee_amount no puede ser negativo") if fee.negative?
          raise Finanzas::Errors::CurrencyError.new("La comisión se registra en COP: el traslado necesita un lado en COP") if fee.positive? && cop_side.nil?

          return [ fee, fee.positive? ? cop_side : nil, nil ]
        end

        # Misma moneda COP: lo que no llegó es comisión.
        if from[:currency] == to[:currency]
          diff = cop_side ? (from_amount - to_amount).round.to_i : 0
          return diff.positive? ? [ diff, "from", nil ] : [ 0, nil, nil ]
        end
        return [ 0, nil, nil ] if reference.nil? || cop_side.nil?

        rate = reference[:rate].to_d
        diff = if cop_side == "to"
          (from_amount * rate - to_amount).round.to_i   # vendí USD: debí recibir from×TRM
        else
          (from_amount - to_amount * rate).round.to_i   # compré USD: debí pagar to×TRM
        end
        diff.positive? ? [ diff, cop_side, nil ] : [ 0, nil, (-diff if diff.negative?) ]
      end

      def create_fee_transaction(user_id, account_id, transfer, fee_cop, cop_account, date)
        category = fee_category(user_id, account_id)
        @create_transaction.call(
          user_id: user_id, account_id: account_id, date: date.iso8601,
          concept: "Costo de conversión: #{transfer[:description]}", amount: fee_cop, transaction_type: "expense",
          category_id: category.id, source: "manual", status: "confirmed",
          financial_account_id: cop_account[:id],
          metadata: { "account_transfer_id" => transfer[:id], "kind" => "fx_fee", "transfer_client_key" => transfer[:client_key] }
        )
      end

      def fee_category(user_id, account_id)
        ::Category.find_by(account_id: account_id, code: FEE_CATEGORY[:code]) ||
          ::Category.create!(FEE_CATEGORY.merge(account_id: account_id, user_id: user_id, is_system: false))
      end

      def default_description(from, to)
        from[:currency] == to[:currency] ? "Traslado #{from[:name]} → #{to[:name]}" : "Conversión #{from[:currency]} → #{to[:currency]}"
      end

      def positive_decimal(value, field)
        number = BigDecimal(value.to_s)
        raise Finanzas::Errors::CurrencyError.new("#{field} debe ser positivo") unless number.positive?

        number
      rescue ArgumentError, TypeError
        raise Finanzas::Errors::CurrencyError.new("#{field} debe ser un número positivo")
      end

      def parse_date(value)
        return (Time.now.utc - 5 * 3600).to_date if value.blank?

        Date.iso8601(value.to_s)
      rescue Date::Error
        raise Finanzas::Errors::CurrencyError.new("date debe ser YYYY-MM-DD")
      end
    end
  end
end
