# ASC-14: cobertura de obligaciones por período. transactions.obligation_period guarda el mes de vencimiento (YYYY-MM)
# que cubre un pago ligado a una obligación; recurring_obligations.omit_periods lista meses que no se cuentan y
# pause_until pausa la obligación hasta esa fecha (inclusive). Aditiva: lo existente queda sin período guardado
# (el período se calcula al leer), sin omisiones y sin pausa.
class AddPeriodCoverageToObligations < ActiveRecord::Migration[8.0]
  def change
    add_column :transactions, :obligation_period, :string
    add_column :recurring_obligations, :omit_periods, :jsonb, null: false, default: []
    add_column :recurring_obligations, :pause_until, :date
  end
end
