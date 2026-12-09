module Finanzas
  module Interactors
    # ASC-10: simula el clasificador de pagos de tarjeta sobre una lista de pagos sin escribir nada (ni transacciones,
    # ni traslados, ni ajustes, ni deudas) y reporta solo conteos por patrón: ni montos, ni conceptos, ni ids.
    # Cada pago cubre compras de la tarjeta; la simulación las da por cubiertas para los pagos siguientes, en orden
    # cronológico. No aplica la fecha de corte de saldos (9 dic 2026) porque solo simula. "gasto" siempre es 0: el
    # clasificador nunca deja un pago como gasto (lo que no encaja queda por revisar).
    #
    #   payments: [{ date: "YYYY-MM-DD", amount: Integer, client_key: String }]
    #   => { simulated: true, counts: { abono_suelto: n, pago_corte: n, por_revisar: n, gasto: 0 } }
    class SimulateCardPaymentClassification
      def initialize(classifier: Finanzas::Interactors::ClassifyCardPayment.new)
        @classifier = classifier
      end

      def call(account_id:, payments:)
        counts = { abono_suelto: 0, pago_corte: 0, por_revisar: 0, gasto: 0 }
        consumed = Set.new
        ordered = Array(payments).sort_by { |payment| [ payment[:date].to_s, payment[:client_key].to_s ] }
        ordered.each do |payment|
          decision = @classifier.call(account_id: account_id, amount: payment[:amount].to_i, date: Date.iso8601(payment[:date].to_s),
                                      consumed_ids: consumed)
          if decision[:decision] == :review
            counts[:por_revisar] += 1
          else
            counts[decision[:pattern].to_sym] += 1
            consumed.merge(decision[:purchase_ids])
          end
        end
        { simulated: true, counts: counts }
      end
    end
  end
end
