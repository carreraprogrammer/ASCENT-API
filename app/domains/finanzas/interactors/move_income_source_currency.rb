module Finanzas
  module Interactors
    # ASC-6: pasa una fuente de ingreso a otra moneda sin perder ni duplicar su historia
    # (mismo registro, mismas transacciones vinculadas). expected_amount sigue en COP (planeación);
    # la moneda y el monto nativo quedan en currency / expected_amount_native. Para revertir se
    # llama con currency: "COP". Idempotente. Nunca toca la cuenta demo ni transacciones.
    class MoveIncomeSourceCurrency
      def call(account_id:, name:, currency:, native_amount: nil, apply: false)
        account = ::Account.find(account_id)
        raise ArgumentError, "La cuenta #{account_id} es la demo: no se mueven datos" if account.owner_user&.demo?

        currency = currency.to_s.upcase
        raise ArgumentError, "Moneda no soportada: #{currency}" unless FinancialAccount::CURRENCIES.include?(currency)

        source = ::IncomeSource.where(account_id: account_id).where("LOWER(name) = ?", name.to_s.downcase).first
        return { found: false, applied: false } unless source

        linked = ::Transaction.where(account_id: account_id, income_source_id: source.id).count
        result = { found: true, id: source.id, from: source.currency, to: currency, linked_transactions: linked }
        return result.merge(applied: false, already: true) if source.currency == currency && (currency == "COP" || source.expected_amount_native.present?)
        return result.merge(applied: false) unless apply

        if currency == FinancialAccount::MAIN_CURRENCY
          source.update!(currency: currency, expected_amount_native: nil)
        else
          raise ArgumentError, "native_amount es obligatorio para #{currency}" if native_amount.blank?

          note = "ASC-6: movida de COP a #{currency} el #{Date.current.iso8601}; expected_amount sigue en COP " \
                 "como valor de planeación. Revertir: bin/rails ascent:revertir_fuente_ingreso_a_cop."
          notes = source.notes.to_s.include?("ASC-6") ? source.notes : [ source.notes.presence, note ].compact.join("\n")
          source.update!(currency: currency, expected_amount_native: BigDecimal(native_amount.to_s), notes: notes)
        end
        result.merge(applied: true)
      end
    end
  end
end
