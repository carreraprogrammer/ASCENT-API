module Finanzas
  module Interactors
    # ASC-10: las tres fechas de cada tarjeta (día de corte, día límite de pago y día en que Daniel suele pagar)
    # sustituyen al "día de débito". Carga de datos aditiva e idempotente, sin tocar saldos ni transacciones:
    #   - carga las fechas que dio Daniel de las tarjetas conocidas, solo donde falta el campo (no pisa lo editado);
    #   - mueve debit_day a card_usual_pay_day donde todavía no hay día habitual de pago, sin inventar corte ni límite;
    #   - debit_day se conserva (compatibilidad un ciclo).
    #   7248: corte 24, límite de pago 10 del mes siguiente, suele pagar el 24 (dato de Daniel).
    #   1322: corte 25, límite de pago 8 del mes siguiente, suele pagar el 25. SUPUESTO sin verificar contra los
    #         extractos: se marca card_dates_assumed = true hasta que Daniel edite una fecha.
    # Con apply: false cuenta lo que haría sin escribir.
    class MigrateCardDates
      KNOWN_CARDS = {
        "7248" => { "card_cut_day" => 24, "card_payment_due_day" => 10, "card_usual_pay_day" => 24 },
        "1322" => { "card_cut_day" => 25, "card_payment_due_day" => 8, "card_usual_pay_day" => 25, "card_dates_assumed" => true }
      }.freeze

      def initialize(accounts: Finanzas::Repositories::FinancialAccountRepository.new)
        @accounts = accounts
      end

      # @return [Hash] { migrated: tarjetas cuyo día habitual salió de debit_day, seeded: tarjetas con fechas cargadas }
      def call(account_id:, apply: true)
        migrated = 0
        seeded = 0
        @accounts.cards_for(account_id: account_id).each do |card|
          original = card[:metadata] || {}
          metadata = original.dup

          KNOWN_CARDS[metadata["card_last4"].to_s]&.each { |key, value| metadata[key] = value unless metadata.key?(key) }
          seeded += 1 if metadata != original

          if metadata["card_usual_pay_day"].blank? && metadata["debit_day"].to_i.positive?
            metadata["card_usual_pay_day"] = metadata["debit_day"].to_i
            migrated += 1
          end

          @accounts.update_metadata(card[:id], account_id: account_id, metadata: metadata) if apply && metadata != original
        end
        { migrated: migrated, seeded: seeded }
      end
    end
  end
end
