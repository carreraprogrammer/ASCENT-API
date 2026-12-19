module Finanzas
  module Interactors
    module Cromo
      # ASC-7 (reclasificar_transaccion): cambia tipo, categoría (gaveta), subcategoría y la deuda, obligación o fuente
      # de ingreso ligada. Una llave presente con null desvincula. Solo toca lo que se pide.
      #
      # ASC-14: ligar una deuda aplica el movimiento como pago (payment_type cuota por defecto o abono_capital, interest
      # opcional; ver ApplyDebtPayment) sin restar otra vez si ya estaba aplicado. Ligar una obligación fija también el
      # período que cubre (period, o el vencimiento más cercano sin cubrir); desligarla lo quita.
      class ReclassifyTransaction
        FIELDS = %i[transaction_type category_id subcategory_id debt_id recurring_obligation_id income_source_id].freeze
        EXTRAS = %i[payment_type interest period].freeze

        def initialize(audit_repo: Finanzas::Repositories::AuditEventRepository.new,
                       query_repo: Finanzas::Repositories::CromoQueryRepository.new,
                       category_repo: Finanzas::Repositories::CategoryRepository.new,
                       transaction_repo: Finanzas::Repositories::TransactionRepository.new,
                       update: Finanzas::Interactors::UpdateTransaction.new,
                       debt_payment: Finanzas::Interactors::Cromo::ApplyDebtPayment.new)
          @audit_repo = audit_repo
          @query_repo = query_repo
          @category_repo = category_repo
          @transaction_repo = transaction_repo
          @update = update
          @debt_payment = debt_payment
        end

        def call(account_id:, id:, changes:)
          before = @audit_repo.transaction_view(id, account_id: account_id)
          raise Finanzas::CromoErrors::NotFound, "movimiento no encontrado" unless before

          attrs = resolve(changes, account_id)
          validate!(attrs, account_id)
          extras = changes.to_h.symbolize_keys.slice(*EXTRAS)
          period = validated_period(extras[:period])
          wanted = attrs.reject { |field, value| before[field.to_s].to_s == value.to_s }

          if wanted.key?(:transaction_type)
            @transaction_repo.update(id, { transaction_type: wanted.delete(:transaction_type) }, account_id: account_id)
          end
          if attrs.key?(:debt_id) && attrs[:debt_id].nil? && before["debt_id"].present?
            @debt_payment.unapply(account_id: account_id, transaction_id: id)
          end
          if wanted[:debt_id].present?
            @debt_payment.apply(account_id: account_id, transaction_id: id, debt_id: wanted.delete(:debt_id), before: before,
                                payment_type: extras[:payment_type], interest: extras[:interest])
          end
          obligation_id = attrs[:recurring_obligation_id]
          wanted.delete(:recurring_obligation_id) if obligation_id.present?
          wanted[:obligation_period] = nil if wanted.key?(:recurring_obligation_id)   # desligada: sin período
          @update.call(id: id, account_id: account_id, **wanted) if wanted.any?
          if obligation_id.present?
            Finanzas::Interactors::Cromo::ApplyObligationPayment.assign(
              account_id: account_id, transaction_id: id, obligation_id: obligation_id, period: period, before: before,
              query_repo: @query_repo, update: @update
            )
          end

          { record_type: "Transaction", record_id: id, before: before,
            after: @audit_repo.transaction_view(id, account_id: account_id) }
        rescue Finanzas::Errors::InvalidTransaction => e
          raise Finanzas::CromoErrors::Invalid, e.message
        end

        private

        def resolve(changes, account_id)
          changes = changes.to_h.symbolize_keys
          if changes[:category_code].present?
            changes[:category_id] = @category_repo.resolve_codes({ category_code: changes[:category_code] },
                                                                 account_id: account_id)[:category_id] ||
                                    raise(Finanzas::CromoErrors::Invalid, "categoría no encontrada")
          end
          if changes[:subcategory_code].present?
            changes[:subcategory_id] = @category_repo.resolve_codes(
              { subcategory_code: changes[:subcategory_code], category_id: changes[:category_id] }, account_id: account_id
            )[:subcategory_id] || raise(Finanzas::CromoErrors::Invalid, "subcategoría no encontrada")
          end
          attrs = changes.slice(*FIELDS).transform_values(&:presence)
          raise Finanzas::CromoErrors::Invalid, "no hay nada que reclasificar" if attrs.empty?

          attrs
        end

        def validated_period(value)
          return nil if value.blank?
          return value.to_s if Finanzas::Interactors::ObligationSchedule.valid_period?(value.to_s)

          raise Finanzas::CromoErrors::Invalid, "period debe tener formato YYYY-MM"
        end

        def validate!(attrs, account_id)
          if attrs.key?(:transaction_type) && !::Transaction::TYPES.include?(attrs[:transaction_type].to_s)
            raise Finanzas::CromoErrors::Invalid, "tipo inválido (expense o income)"
          end
          if attrs[:category_id] && !@query_repo.category_visible?(attrs[:category_id], account_id: account_id)
            raise Finanzas::CromoErrors::Invalid, "categoría no encontrada"
          end
          if attrs[:subcategory_id] && !@query_repo.subcategory_exists?(attrs[:subcategory_id])
            raise Finanzas::CromoErrors::Invalid, "subcategoría no encontrada"
          end
          if attrs[:debt_id] && !@query_repo.debt_in_account?(attrs[:debt_id], account_id: account_id)
            raise Finanzas::CromoErrors::Invalid, "deuda no encontrada"
          end
          if attrs[:recurring_obligation_id] && !@query_repo.obligation_in_account?(attrs[:recurring_obligation_id], account_id: account_id)
            raise Finanzas::CromoErrors::Invalid, "obligación no encontrada"
          end
        end
      end
    end
  end
end
