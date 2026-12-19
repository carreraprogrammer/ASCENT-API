require "rails_helper"

# ASC-14 (revisión): lectura de una transacción para el agente, desligar y volver a ligar una deuda, y los scopes de
# desligar.
# Contrato fijado por estas pruebas (bajo /api/v1/cromo, service account):
#   GET /transactions/:id   scope transactions:read, filtrado por la cuenta del token. 404 si es de otra cuenta o no existe.
#     data: { id (string), concept, amount, date (YYYY-MM-DD), transaction_type, category {id, name}, subcategory
#     {id, name, code}, classification_reasoning (string o null) }. NO trae `metadata` (puede traer el texto del correo);
#     el razonamiento sale de metadata["classification_reasoning"] a un campo propio de primer nivel.
#   POST /transactions/:id/reclassify con debt_id: null desliga la deuda: limpia metadata.debt_application y revierte
#     el capital que esa aplicación había restado al saldo (saldo = saldo + principal). Sin aplicación (movimiento ligado
#     a mano) desligar no toca el saldo. Volver a ligar (a la misma u otra deuda) aplica de nuevo la partición.
#     La aplicación solo está vigente si debt_id está presente.
#   Desligar exige el scope de escritura de lo que se desliga: debts:update (deuda) y recurring_obligations:update
#   (obligación), igual que ligar.
RSpec.describe "Cromo: lectura de una transacción, desligar deuda y scopes (ASC-14 revisión)" do
  include_context "cromo asc14"

  let!(:debt) do
    create(:debt, user: user, account: account, name: "Crédito moto", current_balance: 1_000_000, interest_rate: 2.0)
  end
  let(:txn) { payment_txn(date: "2026-12-18", amount: 100_000) }

  def reclassify(transaction, body, key: nil)
    cromo_post("transactions/#{transaction.id}/reclassify", body, key: key)
  end

  before { travel_to Time.zone.local(2026, 12, 19, 12, 0, 0) }

  describe "GET /transactions/:id" do
    let(:food) do
      create(:subcategory, category: create(:category, :discretionary, account_id: account.id), code: "comida", name: "Comida")
    end
    let!(:classified) do
      payment_txn(concept: "Almuerzo", amount: 25_000, date: "2026-12-17", category: food.category, subcategory: food,
                  metadata: { "classification_reasoning" => "Comercio de comidas, gasto frecuente",
                              "email_body" => "TEXTO-CORREO-SECRETO", "debt_application" => { "principal" => 1 } })
    end

    def show(id, hdrs = headers)
      get "/api/v1/cromo/transactions/#{id}", headers: hdrs
    end

    it "ASC-14 CA4.1: devuelve solo los campos necesarios con la clasificación y el razonamiento guardado" do
      show(classified.id)

      expect(response).to have_http_status(:ok)
      expect(json["data"]).to include("id" => classified.id.to_s, "concept" => "Almuerzo", "amount" => 25_000,
                                      "date" => "2026-12-17", "transaction_type" => "expense",
                                      "classification_reasoning" => "Comercio de comidas, gasto frecuente")
      expect(json["data"]["category"]).to include("id" => food.category.id)
      expect(json["data"]["subcategory"]).to include("id" => food.id, "code" => "comida", "name" => "Comida")
    end

    it "ASC-14 CA4.1: no devuelve la metadata completa ni el texto del correo" do
      show(classified.id)

      expect(json["data"]).not_to have_key("metadata")
      expect(response.body).not_to include("TEXTO-CORREO-SECRETO")
      expect(response.body).not_to include("debt_application")
    end

    it "ASC-14 CA4.1: un movimiento antiguo sin razonamiento responde classification_reasoning null" do
      old = payment_txn(concept: "Antiguo", metadata: {})
      show(old.id)

      expect(response).to have_http_status(:ok)
      expect(json["data"]).to include("concept" => "Antiguo", "classification_reasoning" => nil)
    end

    it "ASC-14 CA4.1: la transacción de otra cuenta responde 404 sin filtrar nada de ella" do
      foreign = create(:transaction, user: foreign_user, account: foreign_user.default_account, concept: "Ajeno-secreto",
                                     date: "2026-12-17", year: 2026, month: 12,
                                     metadata: { "classification_reasoning" => "RAZON-AJENA" })
      show(foreign.id)

      expect(response).to have_http_status(:not_found)
      expect(response.body).not_to include("Ajeno-secreto")
      expect(response.body).not_to include("RAZON-AJENA")
    end

    it "ASC-14 CA4.1: un id inexistente responde 404" do
      show(999_999_999)

      expect(response).to have_http_status(:not_found)
    end

    it "ASC-14 CA4.1: una delegación sin transactions:read recibe 403" do
      delegation.update!(scopes: %w[debts:read])
      show(classified.id)

      expect(response).to have_http_status(:forbidden)
    end

    it "ASC-14 CA4.1: el JWT de una persona recibe 403 (solo el service account del agente)" do
      show(classified.id, auth_headers_for(user))

      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "desligar y volver a ligar una deuda" do
    let!(:other_debt) do
      create(:debt, user: user, account: account, name: "Otra deuda", current_balance: 500_000, interest_rate: 0)
    end

    def application = txn.reload.metadata["debt_application"]

    it "ASC-14 CA2.4: desligar limpia la aplicación y devuelve el capital al saldo" do
      reclassify(txn, { debt_id: debt.id }, key: "ul-1")
      expect(debt.reload.current_balance).to eq(920_000)

      reclassify(txn, { debt_id: nil }, key: "ul-2")

      expect(response).to have_http_status(:ok)
      expect(txn.reload.debt_id).to be_nil
      expect(txn.metadata["debt_application"]).to be_nil
      expect(debt.reload.current_balance).to eq(1_000_000)
    end

    it "ASC-14 CA2.4: volver a ligar a la misma deuda aplica de nuevo la partición" do
      reclassify(txn, { debt_id: debt.id }, key: "ul-3")
      reclassify(txn, { debt_id: nil }, key: "ul-4")
      reclassify(txn, { debt_id: debt.id }, key: "ul-5")

      expect(response).to have_http_status(:ok)
      expect(txn.reload.debt_id).to eq(debt.id)
      expect(debt.reload.current_balance).to eq(920_000)
      expect(application).to include("interest" => 20_000, "principal" => 80_000, "balance_before" => 1_000_000,
                                     "balance_after" => 920_000)
    end

    it "ASC-14 CA2.4: volver a ligar a otra deuda la aplica ahí y deja la primera como estaba" do
      reclassify(txn, { debt_id: debt.id }, key: "ul-6")
      reclassify(txn, { debt_id: nil }, key: "ul-7")
      reclassify(txn, { debt_id: other_debt.id }, key: "ul-8")

      expect(response).to have_http_status(:ok)
      expect(txn.reload.debt_id).to eq(other_debt.id)
      expect(debt.reload.current_balance).to eq(1_000_000)
      expect(other_debt.reload.current_balance).to eq(400_000)
      expect(application).to include("interest" => 0, "principal" => 100_000, "note" => "no_interest_rate")
    end

    it "ASC-14 CA2.4: la aplicación solo vale con debt_id presente: tras desligar, ligar no responde 200 sin ligar" do
      reclassify(txn, { debt_id: debt.id })
      reclassify(txn, { debt_id: nil })
      reclassify(txn, { debt_id: other_debt.id })

      expect(txn.reload.debt_id).to eq(other_debt.id)
    end

    it "ASC-14 CA2.4: desligar un movimiento ligado a mano (sin aplicación) no toca el saldo" do
      linked = payment_txn(debt_id: debt.id)
      reclassify(linked, { debt_id: nil }, key: "ul-9")

      expect(response).to have_http_status(:ok)
      expect(linked.reload.debt_id).to be_nil
      expect(debt.reload.current_balance).to eq(1_000_000)
    end
  end

  describe "desligar exige el scope de escritura" do
    let!(:obligation) do
      create(:recurring_obligation, user: user, account: account, name: "Crédito moto", amount: 800_000, due_day: 29)
    end

    it "ASC-14 CA1.4: desligar una deuda sin debts:update recibe 403 y sigue ligada" do
      linked = payment_txn(debt_id: debt.id)
      delegation.update!(scopes: %w[transactions:read transactions:update])
      reclassify(linked, { debt_id: nil }, key: "sc-1")

      expect(response).to have_http_status(:forbidden)
      expect(linked.reload.debt_id).to eq(debt.id)
      expect(AuditEvent.count).to eq(0)
    end

    it "ASC-14 CA1.4: desligar una obligación sin recurring_obligations:update recibe 403 y sigue ligada" do
      linked = payment_txn(recurring_obligation_id: obligation.id)
      delegation.update!(scopes: %w[transactions:read transactions:update])
      reclassify(linked, { recurring_obligation_id: nil }, key: "sc-2")

      expect(response).to have_http_status(:forbidden)
      expect(linked.reload.recurring_obligation_id).to eq(obligation.id)
      expect(AuditEvent.count).to eq(0)
    end

    it "ASC-14 CA1.4: con los scopes de escritura sí desliga deuda y obligación" do
      linked = payment_txn(debt_id: debt.id, recurring_obligation_id: obligation.id)
      reclassify(linked, { debt_id: nil, recurring_obligation_id: nil }, key: "sc-3")

      expect(response).to have_http_status(:ok)
      expect(linked.reload).to have_attributes(debt_id: nil, recurring_obligation_id: nil)
    end
  end
end
