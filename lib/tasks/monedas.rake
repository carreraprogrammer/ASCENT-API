namespace :ascent do
  # ASC-6. Pasa la fuente de ingreso provisional de GEM (cargada en COP) a USD, conservando su id y
  # sus transacciones. Por defecto es prueba (no escribe): APPLY=1 para aplicar. Imprime solo conteos.
  #   bin/rails "ascent:mover_fuente_ingreso_a_usd[correo]" SOURCE_NAME="GEM Fire & Security" USD_AMOUNT=1700 APPLY=1
  desc "ASC-6: mueve una fuente de ingreso a USD (por defecto GEM Fire & Security, 1700 USD). APPLY=1 para escribir"
  task :mover_fuente_ingreso_a_usd, [ :email ] => :environment do |_task, args|
    run_currency_move(args, "USD", ENV.fetch("USD_AMOUNT", "1700"))
  end

  desc "ASC-6: revierte la fuente de ingreso a COP (deshace mover_fuente_ingreso_a_usd). APPLY=1 para escribir"
  task :revertir_fuente_ingreso_a_cop, [ :email ] => :environment do |_task, args|
    run_currency_move(args, "COP", nil)
  end

  def run_currency_move(args, currency, native_amount)
    email = args[:email].presence || ENV.fetch("OWNER_EMAIL")
    user = ::User.find_by!(email: email)
    result = Finanzas::Interactors::MoveIncomeSourceCurrency.new.call(
      account_id: user.default_account.id, name: ENV.fetch("SOURCE_NAME", "GEM Fire & Security"),
      currency: currency, native_amount: native_amount, apply: ENV["APPLY"] == "1"
    )
    puts result.slice(:found, :id, :from, :to, :linked_transactions, :applied, :already).map { |k, v| "#{k}=#{v}" }.join(" ")
  end
end
