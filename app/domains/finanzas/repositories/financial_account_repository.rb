module Finanzas
  module Repositories
    # ASC-6: cuentas de dinero (financial_accounts) y sus saldos en su propia moneda.
    class FinancialAccountRepository
      DEFAULT_NAME = "Principal".freeze

      def all_for(account_id:, include_archived: false)
        scope = ::FinancialAccount.where(account_id: account_id)
        scope = scope.active unless include_archived
        scope.order(is_default: :desc, created_at: :asc).map { |r| to_h(r) }
      end

      def find(id, account_id:)
        record = ::FinancialAccount.find_by(id: id, account_id: account_id)
        raise Finanzas::Errors::FinancialAccountNotFound, "Cuenta #{id} no encontrada" unless record

        to_h(record)
      end

      def default_for(account_id:)
        record = ::FinancialAccount.find_by(account_id: account_id, is_default: true)
        record && to_h(record)
      end

      # La cuenta Principal (COP, activo) existe siempre que se usan cuentas: es la dueña de todas
      # las transacciones sin financial_account_id. Se crea al vuelo, nunca en una migración.
      def ensure_default!(account_id:)
        existing = default_for(account_id: account_id)
        return existing if existing

        name = ::FinancialAccount.where(account_id: account_id).where("LOWER(name) = ?", DEFAULT_NAME.downcase).exists? ? "#{DEFAULT_NAME} COP" : DEFAULT_NAME
        to_h(::FinancialAccount.create!(account_id: account_id, name: name, currency: FinancialAccount::MAIN_CURRENCY,
                                        kind: "asset", is_default: true))
      rescue ActiveRecord::RecordNotUnique
        default_for(account_id: account_id)
      end

      # Única cuenta activa en esa moneda (para agentes que solo saben "USD").
      def find_unique_by_currency(account_id:, currency:)
        records = ::FinancialAccount.active.where(account_id: account_id, currency: currency.to_s.upcase).to_a
        if records.empty?
          raise Finanzas::Errors::CurrencyError.new("No hay una cuenta activa en #{currency}; créala primero", code: "no_account_for_currency")
        end
        if records.size > 1
          raise Finanzas::Errors::CurrencyError.new("Hay varias cuentas en #{currency}; indica cuál", code: "ambiguous_account_for_currency")
        end

        to_h(records.first)
      end

      def create(account_id:, name:, currency:, kind:, institution: nil)
        to_h(::FinancialAccount.create!(account_id: account_id, name: name, currency: currency.to_s.upcase,
                                        kind: kind, institution: institution))
      rescue ActiveRecord::RecordInvalid => e
        raise Finanzas::Errors::CurrencyError.new(e.record.errors.full_messages.join(", "))
      rescue ActiveRecord::RecordNotUnique
        raise Finanzas::Errors::CurrencyError.new("Ya existe una cuenta con ese nombre")
      end

      def update(id, account_id:, attrs:)
        record = ::FinancialAccount.find_by(id: id, account_id: account_id)
        raise Finanzas::Errors::FinancialAccountNotFound, "Cuenta #{id} no encontrada" unless record

        attrs = attrs.dup
        card_attrs = attrs.extract!(*CARD_FIELDS.keys)
        attrs[:currency] = attrs[:currency].to_s.upcase if attrs.key?(:currency)
        if attrs.key?(:archived)
          archived = ActiveModel::Type::Boolean.new.cast(attrs.delete(:archived))
          attrs[:archived_at] = archived ? (record.archived_at || Time.current) : nil
        end
        if attrs[:currency].present? && attrs[:currency] != record.currency && movements?(record)
          raise Finanzas::Errors::CurrencyError.new("No se puede cambiar la moneda de una cuenta con movimientos", code: "currency_locked")
        end
        if record.is_default && (attrs[:currency].present? && attrs[:currency] != FinancialAccount::MAIN_CURRENCY)
          raise Finanzas::Errors::CurrencyError.new("La cuenta Principal siempre está en COP", code: "currency_locked")
        end

        attrs[:metadata] = card_metadata(record, card_attrs) if card_attrs.any?
        record.update!(attrs)
        to_h(record)
      rescue ActiveRecord::RecordInvalid => e
        raise Finanzas::Errors::CurrencyError.new(e.record.errors.full_messages.join(", "))
      end

      # ASC-10: reemplaza la configuración (metadata) de una cuenta. La usan las cargas de datos idempotentes.
      def update_metadata(id, account_id:, metadata:)
        record = ::FinancialAccount.find_by(id: id, account_id: account_id)
        raise Finanzas::Errors::FinancialAccountNotFound, "Cuenta #{id} no encontrada" unless record

        record.update!(metadata: metadata)
        to_h(record)
      end

      # Saldos en la moneda de cada cuenta: { financial_account_id => BigDecimal }.
      # La Principal conserva la definición histórica del saldo (TransactionRepository: solo meses
      # con gasto confirmado) sobre las transacciones COP sin cuenta o suyas, para que el saldo de
      # hoy no cambie. Las demás suman sus transacciones confirmadas en su moneda. Todas suman sus
      # ajustes y traslados. Si la Principal aún no existe, su saldo va en la llave :default.
      def native_balances(account_id:)
        records = ::FinancialAccount.where(account_id: account_id).to_a
        default = records.find(&:is_default)
        default_key = default&.id || :default
        liabilities = records.select { |r| r.kind == "liability" }.map(&:id).to_set
        balances = Hash.new { |h, k| h[k] = BigDecimal("0") }
        balances[default_key] += legacy_default_balance(account_id, default&.id, records)

        others = records.reject(&:is_default).map(&:id)
        if others.any?
          # ASC-8: en un pasivo (tarjeta) el saldo es deuda positiva: un gasto la sube y un ingreso la baja.
          ::Transaction.where(account_id: account_id, status: "confirmed", financial_account_id: others)
                       .group(:financial_account_id, :transaction_type)
                       .sum(Arel.sql("COALESCE(original_amount, amount)"))
                       .each do |(fa_id, type), sum|
            signed = type == "income" ? sum.to_d : -sum.to_d
            balances[fa_id] += liabilities.include?(fa_id) ? -signed : signed
          end
          ::BalanceAdjustment.where(account_id: account_id, financial_account_id: others)
                             .group(:financial_account_id)
                             .sum(Arel.sql("COALESCE(original_amount, amount)"))
                             .each { |fa_id, sum| balances[fa_id] += sum.to_d }
        end

        ::AccountTransfer.where(account_id: account_id).find_each do |t|
          fee = t.fee_amount_cop.to_d
          into = t.to_amount + (t.fee_side == "to" ? fee : 0)
          out  = t.from_amount - (t.fee_side == "from" ? fee : 0)
          # Un traslado hacia un pasivo lo paga (baja la deuda); uno desde un pasivo la sube.
          balances[t.to_financial_account_id]   += liabilities.include?(t.to_financial_account_id) ? -into : into
          balances[t.from_financial_account_id] -= liabilities.include?(t.from_financial_account_id) ? -out : out
        end

        records.each { |r| balances[r.id] } # cuentas sin movimientos quedan en 0
        balances
      end

      # ASC-8: pasivos que son tarjetas de crédito (metadata.card_last4), con su configuración.
      def cards_for(account_id:)
        ::FinancialAccount.active.where(account_id: account_id, kind: "liability")
                          .where("COALESCE(metadata->>'card_last4', '') <> ''")
                          .order(:id).map { |r| to_h(r) }
      end

      def movements?(record)
        ::Transaction.where(financial_account_id: record.id).exists? ||
          ::BalanceAdjustment.where(financial_account_id: record.id).exists? ||
          ::AccountTransfer.where(from_financial_account_id: record.id).or(::AccountTransfer.where(to_financial_account_id: record.id)).exists?
      end

      private

      # ASC-10: campos de la API que se guardan en la configuración (metadata) de la tarjeta.
      CARD_FIELDS = {
        terminacion: "card_last4", dia_corte: "card_cut_day", dia_limite_pago: "card_payment_due_day",
        dia_habitual_pago: "card_usual_pay_day"
      }.freeze
      CARD_DATE_FIELDS = %i[dia_corte dia_limite_pago dia_habitual_pago].freeze

      # Devuelve la metadata nueva de la tarjeta con los campos editados. Editar una fecha ya no es un supuesto.
      # Un valor vacío borra el campo. Valida antes de escribir: nada se guarda si algo es inválido.
      def card_metadata(record, card_attrs)
        unless record.kind == "liability"
          raise Finanzas::Errors::CurrencyError.new("La terminación y las fechas solo aplican a tarjetas (cuentas de pasivo)",
                                                    code: "not_a_card")
        end

        metadata = (record.metadata || {}).dup
        before = metadata.dup
        card_attrs.each do |field, value|
          key = CARD_FIELDS.fetch(field)
          if value.to_s.strip.empty?
            metadata.delete(key)
          elsif field == :terminacion
            metadata[key] = valid_last4(value)
          else
            metadata[key] = valid_day(field, value)
          end
        end
        # Solo se apaga el marcador si algún valor de fecha cambió: reenviar las mismas fechas no las verifica.
        date_keys = CARD_DATE_FIELDS.map { |f| CARD_FIELDS.fetch(f) }
        metadata["card_dates_assumed"] = false if date_keys.any? { |k| before[k].to_s != metadata[k].to_s }
        metadata
      end

      def valid_last4(value)
        last4 = value.to_s.strip
        return last4 if last4.match?(/\A\d{4}\z/)

        raise Finanzas::Errors::CurrencyError.new("terminacion debe tener 4 dígitos", code: "invalid_card_last4")
      end

      def valid_day(field, value)
        day = Integer(value.to_s.strip, 10)
        return day if (1..31).cover?(day)

        raise ArgumentError
      rescue ArgumentError
        raise Finanzas::Errors::CurrencyError.new("#{field} debe ser un día entre 1 y 31", code: "invalid_card_day")
      end

      def legacy_default_balance(account_id, default_id, records = [])
        rows = ::Transaction
          .where(account_id: account_id, status: "confirmed", currency: FinancialAccount::MAIN_CURRENCY,
                 financial_account_id: [ nil, default_id ].uniq)
          .group(:year, :month, :transaction_type)
          .sum(:amount)

        months_with_expense = rows.each_with_object(Set.new) do |((year, month, type), _amount), set|
          set << [ year, month ] if type == "expense"
        end
        # ASC-8: los gastos con tarjeta ya no son de la Principal, pero siguen marcando el mes como
        # "con gasto"; así reasignarlos al pasivo no hace desaparecer los ingresos de ese mes.
        liability_ids = records.select { |r| r.kind == "liability" && r.currency == FinancialAccount::MAIN_CURRENCY }.map(&:id)
        if liability_ids.any?
          ::Transaction.where(account_id: account_id, status: "confirmed", transaction_type: "expense",
                              currency: FinancialAccount::MAIN_CURRENCY, financial_account_id: liability_ids)
                       .distinct.pluck(:year, :month).each { |ym| months_with_expense << ym }
        end

        from_transactions = rows.sum do |(year, month, type), amount|
          next 0 unless months_with_expense.include?([ year, month ])

          type == "income" ? amount.to_i : -amount.to_i
        end

        adjustments = ::BalanceAdjustment
          .where(account_id: account_id, currency: FinancialAccount::MAIN_CURRENCY, financial_account_id: [ nil, default_id ].uniq)
          .sum(:amount).to_i

        BigDecimal(from_transactions + adjustments)
      end

      def to_h(record)
        {
          id: record.id,
          account_id: record.account_id,
          name: record.name,
          currency: record.currency,
          kind: record.kind,
          institution: record.institution,
          metadata: record.metadata,
          is_default: record.is_default,
          archived: record.archived_at.present?,
          created_at: record.created_at
        }
      end
    end
  end
end
