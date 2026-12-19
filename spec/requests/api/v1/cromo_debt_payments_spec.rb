require "rails_helper"

# ASC-14 Parte 2: pagos a deudas, cuota contra abono a capital.
# Contrato fijado por estas pruebas (bajo /api/v1/cromo, service account, parámetros dentro de `cromo`):
#   POST /debt_payments   registrar_pago_deuda: transaction_id, debt_id, payment_type? ("cuota" por defecto o
#                         "abono_capital"), interest? (entero en COP; solo para cuota)
#   POST /transactions/:id/reclassify  con debt_id aplica la misma lógica (acepta además payment_type e interest)
# Scope de escritura: debts:update. Auditoría: record_type "Transaction", herramienta "registrar_pago_deuda".
# Respuesta: data.record es la foto de la transacción con debt_id y metadata.debt_application:
#   { payment_type, interest, principal, balance_before, balance_after, note }
#   note: null, "no_interest_rate" (deuda sin tasa: todo a capital) o "manual_balance_adjustment" (hay un ajuste manual
#   de saldo posterior a la transacción: el saldo no se mueve). Repetir sobre una transacción ya aplicada no cambia
#   nada (changed: false) y devuelve la misma aplicación guardada.
# Interés de una cuota sin interest indicado: saldo antes x interest_rate (tasa mensual en %), redondeado al entero.
RSpec.describe "Cromo: pagos a deudas (ASC-14)" do
  include_context "cromo asc14"

  let(:rate) { 2.0 }
  let!(:debt) do
    create(:debt, user: user, account: account, name: "Crédito moto", current_balance: 1_000_000, interest_rate: rate,
                  monthly_payment: 100_000)
  end
  let(:txn) { payment_txn(date: "2026-12-18", amount: 100_000) }

  def pay(transaction = txn, key: nil, **extra)
    cromo_post("debt_payments", { transaction_id: transaction.id, debt_id: debt.id }.merge(extra), key: key)
  end

  def application = json.dig("data", "record", "metadata", "debt_application")

  before { travel_to Time.zone.local(2026, 12, 19, 12, 0, 0) }

  describe "cuota" do
    it "ASC-14 CA2.1: tasa mensual 2 % y cuota de 100.000 sin intereses: intereses 20.000, capital 80.000, saldo 920.000" do
      pay(key: "dp-1")

      expect(response).to have_http_status(:ok)
      expect(debt.reload.current_balance).to eq(920_000)
      expect(application).to eq("payment_type" => "cuota", "interest" => 20_000, "principal" => 80_000,
                                "balance_before" => 1_000_000, "balance_after" => 920_000, "note" => nil)
      expect(json["data"]["record"]).to include("debt_id" => debt.id)
      expect(AuditEvent.last).to have_attributes(tool: "registrar_pago_deuda", record_type: "Transaction",
                                                 record_id: txn.id.to_s, idempotency_key: "dp-1",
                                                 actor: "u_owner", service_account_id: service_account.id)
    end

    it "ASC-14 CA2.2: cuota con interest 30.000: capital 70.000 y saldo 930.000" do
      pay(interest: 30_000)

      expect(debt.reload.current_balance).to eq(930_000)
      expect(application).to include("payment_type" => "cuota", "interest" => 30_000, "principal" => 70_000,
                                     "balance_before" => 1_000_000, "balance_after" => 930_000)
    end

    it "ASC-14 CA2.3: una deuda sin tasa lleva todo a capital y la respuesta lo indica" do
      debt.update!(interest_rate: 0)
      pay

      expect(debt.reload.current_balance).to eq(900_000)
      expect(application).to include("interest" => 0, "principal" => 100_000, "balance_after" => 900_000,
                                     "note" => "no_interest_rate")
    end

    it "ASC-14 CA2.1: intereses mayores que el monto de la cuota responden 422 y no mueven el saldo" do
      pay(interest: 150_000)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(debt.reload.current_balance).to eq(1_000_000)
      expect(AuditEvent.count).to eq(0)
    end
  end

  describe "abono_capital" do
    it "ASC-14 CA2.2: abono_capital de 100.000: saldo 900.000 e intereses 0" do
      pay(payment_type: "abono_capital")

      expect(debt.reload.current_balance).to eq(900_000)
      expect(application).to eq("payment_type" => "abono_capital", "interest" => 0, "principal" => 100_000,
                                "balance_before" => 1_000_000, "balance_after" => 900_000, "note" => nil)
    end

    it "ASC-14 CA2.2: un tipo desconocido responde 422" do
      pay(payment_type: "refinanciacion")

      expect(response).to have_http_status(:unprocessable_entity)
      expect(debt.reload.current_balance).to eq(1_000_000)
    end
  end

  describe "reclasificar_transaccion con deuda_id" do
    it "ASC-14 CA2.4: usa cuota por defecto con la misma partición" do
      cromo_post("transactions/#{txn.id}/reclassify", { debt_id: debt.id }, key: "rc-1")

      expect(response).to have_http_status(:ok)
      expect(debt.reload.current_balance).to eq(920_000)
      expect(txn.reload.debt_id).to eq(debt.id)
      expect(json.dig("data", "record", "metadata", "debt_application"))
        .to include("payment_type" => "cuota", "interest" => 20_000, "principal" => 80_000)
    end

    it "ASC-14 CA2.4: acepta payment_type abono_capital" do
      cromo_post("transactions/#{txn.id}/reclassify", { debt_id: debt.id, payment_type: "abono_capital" })

      expect(debt.reload.current_balance).to eq(900_000)
    end

    it "ASC-14 CA2.4: repetirlo no resta otra vez (saldo igual tras la segunda llamada)" do
      cromo_post("transactions/#{txn.id}/reclassify", { debt_id: debt.id }, key: "rc-2")
      cromo_post("transactions/#{txn.id}/reclassify", { debt_id: debt.id }, key: "rc-3")

      expect(response).to have_http_status(:ok)
      expect(debt.reload.current_balance).to eq(920_000)
    end

    it "ASC-14 CA2.4: ligar con reclasificar una transacción ya aplicada con registrar_pago_deuda no resta otra vez" do
      pay(key: "dp-2")
      cromo_post("transactions/#{txn.id}/reclassify", { debt_id: debt.id }, key: "rc-4")

      expect(debt.reload.current_balance).to eq(920_000)
    end

    it "ASC-14 CA2.4: registrar_pago_deuda sobre una transacción ya aplicada no resta otra vez (changed false)" do
      pay(key: "dp-3")
      pay(key: "dp-4")

      expect(response).to have_http_status(:ok)
      expect(json["data"]).to include("changed" => false, "replayed" => false)
      expect(debt.reload.current_balance).to eq(920_000)
      expect(application).to include("balance_before" => 1_000_000, "balance_after" => 920_000)
      expect(AuditEvent.where(tool: "registrar_pago_deuda").count).to eq(1)
    end
  end

  describe "ajuste manual de saldo" do
    it "ASC-14 CA2.5: con un ajuste manual posterior a la transacción, ligarla no mueve el saldo y la respuesta lo dice" do
      transaction = txn                                  # fecha 2026-12-18, creada el 19
      travel_to Time.zone.local(2026, 12, 20, 12, 0, 0)
      cromo_post("debts", { id: debt.id, current_balance: 950_000 }, key: "adj-1")
      expect(AuditEvent.where(tool: "crear_o_editar_deuda").count).to eq(1)

      pay(transaction, key: "dp-5")

      expect(response).to have_http_status(:ok)
      expect(debt.reload.current_balance).to eq(950_000)
      expect(application).to include("note" => "manual_balance_adjustment", "balance_before" => 950_000,
                                     "balance_after" => 950_000)
      expect(transaction.reload.debt_id).to eq(debt.id)
    end

    it "ASC-14 CA2.5: el mismo caso con reclasificar_transaccion no mueve el saldo" do
      transaction = txn
      travel_to Time.zone.local(2026, 12, 20, 12, 0, 0)
      cromo_post("debts", { id: debt.id, current_balance: 950_000 })
      cromo_post("transactions/#{transaction.id}/reclassify", { debt_id: debt.id })

      expect(debt.reload.current_balance).to eq(950_000)
    end

    it "ASC-14 CA2.5: un ajuste manual anterior a la transacción no impide aplicarla" do
      travel_to Time.zone.local(2026, 12, 10, 12, 0, 0)
      cromo_post("debts", { id: debt.id, current_balance: 950_000 })
      travel_to Time.zone.local(2026, 12, 19, 12, 0, 0)

      pay                                                 # transacción del 18 de diciembre

      expect(debt.reload.current_balance).to eq(869_000)
      expect(application).to include("interest" => 19_000, "principal" => 81_000, "note" => nil)
    end
  end

  describe "idempotencia, permisos y separación de cuentas" do
    it "ASC-14 CA2.6: la misma clave de idempotencia dos veces es un solo efecto" do
      2.times { pay(key: "dp-6") }

      expect(json["data"]).to include("replayed" => true)
      expect(debt.reload.current_balance).to eq(920_000)
      expect(AuditEvent.where(tool: "registrar_pago_deuda").count).to eq(1)
    end

    it "ASC-14 CA2.6: una delegación sin debts:update recibe 403 y no cambia nada" do
      delegation.update!(scopes: %w[transactions:read debts:read transactions:update])
      pay(key: "dp-7")

      expect(response).to have_http_status(:forbidden)
      expect(debt.reload.current_balance).to eq(1_000_000)
      expect(txn.reload.debt_id).to be_nil
      expect(AuditEvent.count).to eq(0)
    end

    it "ASC-14 CA2.6: la transacción de otra cuenta responde 404" do
      foreign = create(:transaction, user: foreign_user, account: foreign_user.default_account, date: "2026-12-18",
                                     year: 2026, month: 12, amount: 100_000)
      pay(foreign, key: "dp-8")

      expect(response).to have_http_status(:not_found)
      expect(debt.reload.current_balance).to eq(1_000_000)
      expect(foreign.reload.debt_id).to be_nil
    end

    it "ASC-14 CA2.6: la deuda de otra cuenta responde 404" do
      other_debt = create(:debt, user: foreign_user, account: foreign_user.default_account, current_balance: 500_000)
      cromo_post("debt_payments", { transaction_id: txn.id, debt_id: other_debt.id }, key: "dp-9")

      expect(response).to have_http_status(:not_found)
      expect(other_debt.reload.current_balance).to eq(500_000)
      expect(AuditEvent.count).to eq(0)
    end

    it "ASC-14 CA2.6: la cuenta demo no escribe: 403 y sin cambios" do
      demo = Demo::Interactors::ResetDemoAccount.new.call
      owner_id = Account.find(demo[:account_id]).owner_user_id
      Delegation.create!(user_id: owner_id, account_id: demo[:account_id], service_account: service_account,
                         agent_type: agent_type, scopes: scopes, granted_at: Time.current)
      post "/api/v1/cromo/debt_payments", params: { cromo: { transaction_id: txn.id, debt_id: debt.id } },
                                          headers: headers(key: "demo-dp", account_id: demo[:account_id]), as: :json

      expect(response).to have_http_status(:forbidden)
      expect(debt.reload.current_balance).to eq(1_000_000)
      expect(AuditEvent.count).to eq(0)
    end
  end
end
