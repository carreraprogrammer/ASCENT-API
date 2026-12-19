module Finanzas
  module Interactors
    module Cromo
      # ASC-14 (crear_o_editar_fuente_de_ingreso): con id edita esa fuente; sin id edita la fuente de la cuenta con el
      # mismo nombre (sin distinguir mayúsculas) o, si no hay, la crea. payment_days ([7, 22]) crea una agenda por día
      # con el monto repartido en partes iguales. Valores inválidos (cadencia, clasificación, moneda, monto) son 422.
      class UpsertIncomeSource
        def initialize(audit_repo: Finanzas::Repositories::AuditEventRepository.new,
                       query_repo: Finanzas::Repositories::CromoQueryRepository.new,
                       source_repo: Finanzas::Repositories::IncomeSourceRepository.new)
          @audit_repo, @query_repo, @source_repo = audit_repo, query_repo, source_repo
        end

        def call(account_id:, user_id:, attrs:)
          attrs = attrs.to_h.symbolize_keys
          values = values_from(attrs)
          days = payment_days(attrs[:payment_days])
          id = attrs[:id].presence || (attrs[:name].present? && @query_repo.income_source_id_by_name(attrs[:name], account_id: account_id))

          if id
            before = @audit_repo.snapshot("IncomeSource", id, account_id: account_id)
            raise Finanzas::CromoErrors::NotFound, "fuente de ingreso no encontrada" unless before

            changes = values.reject { |k, v| before[k.to_s].to_s == v.to_s }
            changes.delete(:name) if changes[:name].to_s.casecmp?(before["name"].to_s)
            # Si cambia el monto de una fuente con varias agendas, se reparte entre las que ya tiene.
            days ||= current_days(id, account_id) if changes.key?(:expected_amount)
            changes = changes.merge(schedules: schedules_for(days, changes[:expected_amount] || before["expected_amount"])) if days
            @source_repo.update(id, changes, account_id: account_id) if changes.any?
            created = false
          else
            raise Finanzas::CromoErrors::Invalid, "para crear una fuente de ingreso hacen falta nombre y monto" if attrs[:name].blank? || values[:expected_amount].blank?

            before = nil
            create_attrs = values.compact.merge(user_id: user_id, account_id: account_id)
            create_attrs[:schedules] = schedules_for(days, values[:expected_amount]) if days
            id = @source_repo.create(create_attrs)[:id]
            created = true
          end
          { record_type: "IncomeSource", record_id: id, before: before, created: created,
            after: @audit_repo.snapshot("IncomeSource", id, account_id: account_id) }
        rescue Finanzas::Errors::InvalidTransaction, ActiveRecord::RecordInvalid, ArgumentError => e
          raise Finanzas::CromoErrors::Invalid, e.message
        end

        private

        # Los valores de la fuente que llegaron, con el nombre de columna y validados (solo los presentes).
        def values_from(attrs)
          values = {}
          values[:name] = attrs[:name].to_s.strip if attrs[:name].present?
          values[:expected_amount] = amount_from(attrs[:amount]) if attrs.key?(:amount) && !attrs[:amount].nil?
          values[:currency] = one_of(attrs[:currency].to_s.upcase, FinancialAccount::CURRENCIES, "currency") if attrs[:currency].present?
          values[:cadence] = one_of(attrs[:cadence].to_s, IncomeSource::CADENCES, "cadence") if attrs[:cadence].present?
          if attrs[:classification].present?
            values[:classification] = one_of(attrs[:classification].to_s, IncomeSource::CLASSIFICATIONS, "classification")
          end
          %i[expected_day_from expected_day_to day_of_week].each do |key|
            values[key] = day_from(attrs[key], key) if attrs[key].present?
          end
          values[:active] = ActiveModel::Type::Boolean.new.cast(attrs[:active]) unless attrs[:active].nil?
          values
        end

        def amount_from(value)
          number = Integer(value.to_s, 10)
          raise ArgumentError unless number.positive?

          number
        rescue ArgumentError, TypeError
          raise Finanzas::CromoErrors::Invalid, "amount debe ser un entero positivo"
        end

        def day_from(value, key)
          Integer(value.to_s, 10)
        rescue ArgumentError, TypeError
          raise Finanzas::CromoErrors::Invalid, "#{key} debe ser un entero"
        end

        def one_of(value, allowed, field)
          return value if allowed.include?(value)

          raise Finanzas::CromoErrors::Invalid, "#{field} inválido (#{allowed.join(', ')})"
        end

        def payment_days(raw)
          return nil if raw.blank?

          days = Array(raw).map { |d| day_from(d, :payment_days) }
          raise Finanzas::CromoErrors::Invalid, "payment_days: días entre 1 y 31" unless days.all? { |d| d.between?(1, 31) }

          days.uniq.sort
        end

        def current_days(id, account_id)
          days = @query_repo.income_source_payment_days(id, account_id: account_id)
          days.size > 1 ? days : nil
        end

        # Una agenda por día, con el monto repartido en partes iguales (el resto, en la última).
        def schedules_for(days, amount)
          total = amount.to_i
          share = total / days.size
          days.each_with_index.map do |day, index|
            part = index == days.size - 1 ? total - share * (days.size - 1) : share
            { ordinal: index + 1, label: "pago #{index + 1}", expected_day_from: day, expected_day_to: day,
              expected_amount: part }
          end
        end
      end
    end
  end
end
