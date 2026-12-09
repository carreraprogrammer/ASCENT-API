# ASC-10: una fuente de ingreso semanal necesita su día de la semana (0 domingo .. 6 sábado; GEM paga los jueves = 4).
# Aditiva: las fuentes existentes quedan en nil.
class AddDayOfWeekToIncomeSources < ActiveRecord::Migration[8.0]
  def change
    add_column :income_sources, :day_of_week, :integer
  end
end
