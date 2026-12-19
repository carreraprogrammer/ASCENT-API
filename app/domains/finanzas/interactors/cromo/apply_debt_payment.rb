module Finanzas
  module Interactors
    module Cromo
      # ASC-14 (registrar_pago_deuda y reclasificar_transaccion con deuda): aplica una transacción como pago a una deuda.
      #
      #   cuota          intereses (los indicados, o saldo antes x tasa mensual, redondeado) + capital (el resto)
      #   abono_capital  todo a capital, intereses 0
      #
      # El saldo baja por el capital. La aplicación queda en metadata.debt_application de la transacción
      # (payment_type, interest, principal, balance_before, balance_after, note), y repetir no resta otra vez. Notas:
      #   no_interest_rate          la deuda no tiene tasa: todo a capital
      #   manual_balance_adjustment hay un ajuste manual del saldo de ese día o posterior: el saldo ya refleja el pago
      #                             y no se mueve
      class ApplyDebtPayment
        PAYMENT_TYPES = %w[cuota abono_capital].freeze

        def initialize(audit_repo: Finanzas::Repositories::AuditEventRepository.new,
                       query_repo: Finanzas::Repositories::CromoQueryRepository.new,
                       repo: Finanzas::Repositories::DebtApplicationRepository.new)
          @audit_repo, @query_repo, @repo = audit_repo, query_repo, repo
        end

        def call(account_id:, transaction_id:, debt_id:, payment_type: nil, interest: nil)
          before = @audit_repo.transaction_view(transaction_id, account_id: account_id)
          raise Finanzas::CromoErrors::NotFound, "movimiento no encontrado" unless before
          raise Finanzas::CromoErrors::NotFound, "deuda no encontrada" unless debt_id.present? &&
                                                                               @query_repo.debt_in_account?(debt_id, account_id: account_id)

          apply(account_id: account_id, transaction_id: transaction_id, debt_id: debt_id, payment_type: payment_type,
                interest: interest, before: before)
          { record_type: "Transaction", record_id: transaction_id,
            before: before, after: @audit_repo.transaction_view(transaction_id, account_id: account_id) }
        end

        # before: la foto de la transacción (para su fecha). No escribe si la transacción ya está aplicada.
        def apply(account_id:, transaction_id:, debt_id:, before:, payment_type: nil, interest: nil)
          type = (payment_type.presence || "cuota").to_s
          raise Finanzas::CromoErrors::Invalid, "payment_type debe ser cuota o abono_capital" unless PAYMENT_TYPES.include?(type)

          given = parse_interest(interest, type)
          transaction = @repo.lock_transaction(transaction_id, account_id: account_id)
          raise Finanzas::CromoErrors::NotFound, "movimiento no encontrado" unless transaction

          linked = transaction[:debt_id]
          # La aplicación solo está vigente con la deuda ligada.
          application = linked ? transaction[:application] : nil
          if linked && linked.to_s != debt_id.to_s
            raise Finanzas::CromoErrors::Invalid, "el movimiento ya está ligado a otra deuda; desvincúlalo antes"
          end
          # Ya aplicado, o ya ligado a esta deuda antes de existir la aplicación: no se resta otra vez.
          return if application || linked.to_s == debt_id.to_s

          debt = @repo.lock_debt(debt_id, account_id: account_id)
          raise Finanzas::CromoErrors::NotFound, "deuda no encontrada" unless debt

          application, new_balance = build(type, given, transaction[:amount], debt, account_id, @query_repo.date_of(before))
          @repo.apply!(transaction_id: transaction[:id], debt_id: debt[:id], application: application, new_balance: new_balance)
        rescue Finanzas::Errors::InvalidTransaction => e
          raise Finanzas::CromoErrors::Invalid, e.message
        end

        # Desliga: quita la aplicación de la metadata y devuelve el capital que restó al saldo. Sin aplicación (ligado a
        # mano o por RegisterDebtPayment) no toca nada; con ajuste manual del saldo tampoco se mueve el saldo.
        def unapply(account_id:, transaction_id:)
          transaction = @repo.lock_transaction(transaction_id, account_id: account_id)
          return unless transaction && transaction[:application]

          application = transaction[:application]
          new_balance = nil
          debt = transaction[:debt_id] && @repo.lock_debt(transaction[:debt_id], account_id: account_id)
          if debt && application["note"] != "manual_balance_adjustment"
            new_balance = debt[:balance] + application["principal"].to_i
          end
          @repo.unapply!(transaction_id: transaction[:id], debt_id: debt && debt[:id], new_balance: new_balance)
        rescue Finanzas::Errors::InvalidTransaction => e
          raise Finanzas::CromoErrors::Invalid, e.message
        end

        private

        def build(type, given, amount, debt, account_id, transaction_date)
          balance_before = debt[:balance]
          note = nil
          if type == "abono_capital"
            interest = 0
          elsif given
            interest = given
          elsif debt[:rate].positive?
            # Calculados (no indicados): nunca superan el pago, que entonces no baja el capital.
            interest = [ (balance_before.to_d * debt[:rate] / 100).round.to_i, amount ].min
          else
            interest = 0
            note = "no_interest_rate"
          end
          raise Finanzas::CromoErrors::Invalid, "los intereses no pueden superar el monto del pago" if interest > amount

          principal = amount - interest
          adjusted_on = @repo.last_manual_adjustment_on(debt_id: debt[:id], account_id: account_id)
          manual = adjusted_on && adjusted_on >= transaction_date
          note = "manual_balance_adjustment" if manual
          balance_after = manual ? balance_before : [ balance_before - principal, 0 ].max
          application = { "payment_type" => type, "interest" => interest, "principal" => principal,
                          "balance_before" => balance_before, "balance_after" => balance_after, "note" => note }
          [ application, manual ? nil : balance_after ]
        end

        def parse_interest(value, type)
          return nil if value.blank?
          raise Finanzas::CromoErrors::Invalid, "interest solo aplica a una cuota" if type == "abono_capital"

          number = Integer(value.to_s, 10)
          raise ArgumentError if number.negative?

          number
        rescue ArgumentError, TypeError
          raise Finanzas::CromoErrors::Invalid, "interest debe ser un entero en COP, cero o mayor"
        end
      end
    end
  end
end
