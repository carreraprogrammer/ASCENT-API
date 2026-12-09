namespace :ascent do
  # ASC-8. Pasa al pasivo de su tarjeta las compras con tarjeta desde el corte y corrige los ajustes de saldo
  # en la misma transacción (el saldo de cada cuenta no cambia). Por defecto es prueba (no escribe): APPLY=1.
  # Imprime solo conteos y totales.
  #   bin/rails "ascent:migrar_compras_de_tarjeta[correo]" SINCE=2026-11-23 PRINCIPAL_ADJUSTMENT_ID=8 CARD_ADJUSTMENTS=7248:9 APPLY=1
  desc "ASC-8: reasigna las compras con tarjeta al pasivo de su tarjeta sin cambiar saldos. APPLY=1 para escribir"
  task :migrar_compras_de_tarjeta, [ :email ] => :environment do |_task, args|
    email = args[:email].presence || ENV.fetch("OWNER_EMAIL")
    user = ::User.find_by!(email: email)
    card_adjustments = ENV.fetch("CARD_ADJUSTMENTS").split(",").to_h { |pair| pair.split(":", 2) }
    result = Finanzas::Interactors::MigrateCardPurchasesToLiability.new.call(
      account_id: user.default_account.id, since: Date.iso8601(ENV.fetch("SINCE")),
      principal_adjustment_id: ENV.fetch("PRINCIPAL_ADJUSTMENT_ID").to_i,
      card_adjustment_ids: card_adjustments.transform_values(&:to_i), apply: ENV["APPLY"] == "1"
    )
    puts result.slice(:applied, :already, :reassigned, :total_reassigned).map { |k, v| "#{k}=#{v}" }.join(" ")
  end

  # ASC-10. Carga las fechas de cada tarjeta (corte, límite de pago, día en que suele pagar) y mueve debit_day a
  # card_usual_pay_day. Aditiva e idempotente, sin tocar saldos ni transacciones. Por defecto es prueba (no escribe):
  # APPLY=1. Imprime solo conteos. La 1322 se carga como supuesto (card_dates_assumed).
  #   bin/rails "ascent:cargar_fechas_de_tarjetas[correo]" APPLY=1
  desc "ASC-10: carga las fechas de las tarjetas (corte, límite, día habitual de pago). APPLY=1 para escribir"
  task :cargar_fechas_de_tarjetas, [ :email ] => :environment do |_task, args|
    email = args[:email].presence || ENV.fetch("OWNER_EMAIL")
    user = ::User.find_by!(email: email)
    raise "La cuenta demo solo recibe el esquema" if user.demo

    result = Finanzas::Interactors::MigrateCardDates.new.call(account_id: user.default_account.id, apply: ENV["APPLY"] == "1")
    puts result.map { |k, v| "#{k}=#{v}" }.join(" ")
  end

  # ASC-10. Propone el medio de pago (pesos o tarjeta) de cada obligación recurrente según con qué se pagaron las
  # últimas 3 veces; las que no son claras quedan por revisar. Por defecto es prueba (no escribe): APPLY=1.
  #   bin/rails "ascent:proponer_medios_de_pago[correo]" APPLY=1
  desc "ASC-10: propone el medio de pago de las obligaciones recurrentes. APPLY=1 para escribir"
  task :proponer_medios_de_pago, [ :email ] => :environment do |_task, args|
    email = args[:email].presence || ENV.fetch("OWNER_EMAIL")
    user = ::User.find_by!(email: email)
    raise "La cuenta demo solo recibe el esquema" if user.demo

    result = Finanzas::Interactors::ProposeObligationPaymentMethods.new.call(account_id: user.default_account.id,
                                                                             apply: ENV["APPLY"] == "1")
    puts result.map { |k, v| "#{k}=#{v}" }.join(" ")
  end

  # ASC-8. Crea (si no existe) la cuenta de pasivo de una tarjeta. Aditivo e idempotente. APPLY=1 para escribir.
  #   bin/rails "ascent:crear_tarjeta[correo]" LAST4=1322 NAME=Suscripciones DEBIT_DAY=25 INSTALLMENT_DEBT_IDS=9 APPLY=1
  desc "ASC-8: crea la cuenta de pasivo de una tarjeta de crédito. APPLY=1 para escribir"
  task :crear_tarjeta, [ :email ] => :environment do |_task, args|
    email = args[:email].presence || ENV.fetch("OWNER_EMAIL")
    user = ::User.find_by!(email: email)
    raise "La cuenta demo solo recibe el esquema" if user.demo

    account_id = user.default_account.id
    last4 = ENV.fetch("LAST4")
    existing = Finanzas::Repositories::FinancialAccountRepository.new.cards_for(account_id: account_id)
                                                                  .find { |c| c[:metadata]["card_last4"] == last4 }
    if existing
      puts "already=true"
    elsif ENV["APPLY"] == "1"
      ::FinancialAccount.create!(
        account_id: account_id, name: ENV.fetch("NAME"), currency: "COP", kind: "liability", institution: ENV["INSTITUTION"],
        metadata: { "card_last4" => last4, "debit_day" => ENV.fetch("DEBIT_DAY", "25").to_i,
                    "installment_debt_ids" => ENV.fetch("INSTALLMENT_DEBT_IDS", "").split(",").map(&:to_i) }
      )
      puts "created=true"
    else
      puts "created=false (prueba; APPLY=1 para escribir)"
    end
  end
end
