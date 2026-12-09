module Finanzas
  module Repositories
    class RecurringObligationRepository
      SORT_FIELDS = {
        "name" => :name,
        "amount" => :amount,
        "due_day" => :due_day,
        "active" => :active,
        "created_at" => :created_at
      }.freeze

      def for_account(account_id, filters: {}, sort_by: "due_day", sort_dir: "asc")
        records = ::RecurringObligation.includes(:category, :subcategory).where(account_id: account_id)
        records = apply_filters(records, filters)
        records = apply_sort(records, sort_by, sort_dir)
        records.map { |r| map_to_entity(r) }
      end

      def active_for_account(account_id)
        ::RecurringObligation
          .includes(:category, :subcategory)
          .where(account_id: account_id)
          .active
          .map { |r| map_to_entity(r) }
      end

      def create(attrs)
        record = ::RecurringObligation.create!(attrs)
        map_to_entity(record)
      rescue ActiveRecord::RecordInvalid => e
        raise Finanzas::Errors::InvalidTransaction, e.message
      end

      def update(id, attrs, account_id: nil)
        scope = ::RecurringObligation.where(id: id)
        scope = scope.where(account_id: account_id) if account_id.present?
        record = scope.first
        raise ActiveRecord::RecordNotFound, "RecurringObligation #{id} not found" unless record
        record.update!(payment_method_attrs(attrs))
        map_to_entity(record)
      rescue ActiveRecord::RecordInvalid => e
        raise Finanzas::Errors::InvalidTransaction, e.message
      end

      # ASC-10: obligaciones vigentes cuyo medio de pago aún no se ha fijado (ni a mano ni por la propuesta inicial).
      def pending_payment_method(account_id)
        ::RecurringObligation.active.where(account_id: account_id, payment_method_reviewed_at: nil)
                             .map { |r| { id: r.id, name: r.name, source_type: r.source_type, source_id: r.source_id } }
      end

      # ASC-10: con qué se pagaron las últimas veces (transacciones de gasto confirmadas ligadas a la obligación).
      def recent_payments(obligation_id, limit:)
        ::Transaction.where(recurring_obligation_id: obligation_id, transaction_type: "expense", status: "confirmed")
                     .order(date: :desc, id: :desc).limit(limit)
                     .map { |t| { payment_source: t.payment_source, financial_account_id: t.financial_account_id } }
      end

      def set_payment_method(id, attrs)
        record = ::RecurringObligation.find(id)
        record.update!(attrs)
        map_to_entity(record)
      end

      def destroy(id, account_id: nil)
        scope = ::RecurringObligation.where(id: id)
        scope = scope.where(account_id: account_id) if account_id.present?
        record = scope.first
        raise ActiveRecord::RecordNotFound, "RecurringObligation #{id} not found" unless record
        record.update!(active: false)
      end

      private

      # ASC-10: elegir el medio de pago a mano lo da por revisado; en pesos no lleva tarjeta.
      def payment_method_attrs(attrs)
        return attrs unless attrs.key?(:payment_method)

        attrs = attrs.merge(payment_method_needs_review: false)
        attrs[:payment_card_id] = nil if attrs[:payment_method].to_s == "cash"
        attrs
      end

      def apply_filters(scope, filters)
        filtered = scope

        if filters[:q].present?
          query = "%#{filters[:q].strip.downcase}%"
          filtered = filtered.where("LOWER(name) LIKE ?", query)
        end

        filtered = filtered.where(active: ActiveModel::Type::Boolean.new.cast(filters[:active])) if filters.key?(:active) && !filters[:active].nil?
        filtered = filtered.where(category_id: filters[:category_id]) if filters[:category_id].present?
        filtered
      end

      def apply_sort(scope, sort_by, sort_dir)
        field = SORT_FIELDS[sort_by.to_s] || :due_day
        direction = sort_dir.to_s.downcase == "desc" ? :desc : :asc
        scope.order(field => direction, created_at: :desc)
      end

      def map_to_entity(record)
        {
          id:               record.id,
          user_id:          record.user_id,
          category_id:      record.category_id,
          category_code:    record.category&.code,
          category_color:   record.category&.color,
          category_name:    record.category&.name,
          subcategory_id:   record.subcategory_id,
          subcategory_code: record.subcategory&.code,
          subcategory_name: record.subcategory&.name,
          subcategory_icon: record.subcategory&.icon,
          budget_category:  record.budget_category,
          name:             record.name,
          amount:           record.amount,
          due_day:          record.due_day,
          active:           record.active,
          notes:            record.notes,
          ai_analysis:      record.ai_analysis || [],
          source_type:      record.source_type,
          source_id:        record.source_id,
          end_date:         record.end_date,
          payment_method:   record.payment_method,
          payment_card_id:  record.payment_card_id,
          payment_method_needs_review: record.payment_method_needs_review,
          temporary:        record.temporary?,
          created_at:       record.created_at,
          updated_at:       record.updated_at
        }
      end
    end
  end
end
