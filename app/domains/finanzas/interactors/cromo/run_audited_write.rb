require "digest"

module Finanzas
  module Interactors
    module Cromo
      # ASC-7: toda escritura del cromo pasa por aquí. Da dos garantías:
      #
      # - Auditoría: si la operación cambia algo, deja un AuditEvent con quién (actor = sub del token del cerebro,
      #   client_id del cliente MCP y el service account), cuándo, la herramienta, el registro y su foto antes y
      #   después, en la misma transacción de base de datos que el cambio.
      # - Idempotencia: con Idempotency-Key, la misma llave con la misma petición devuelve el resultado guardado sin
      #   volver a escribir (replayed: true); la misma llave con otra petición es un conflicto. Sin llave, cada
      #   operación es idempotente por naturaleza (confirmar algo confirmado o fijar el mismo valor no cambia nada).
      #
      # La operación es un bloque que devuelve { record_type:, record_id:, before:, after:, created: }.
      class RunAuditedWrite
        def initialize(repo: Finanzas::Repositories::AuditEventRepository.new)
          @repo = repo
        end

        def call(account_id:, tool:, actor:, request:, client_id: nil, service_account_id: nil, idempotency_key: nil)
          raise Finanzas::CromoErrors::Invalid, "falta el actor (X-Cromo-Actor)" if actor.blank?

          key = idempotency_key.presence&.to_s&.first(200)
          fingerprint = Digest::SHA256.hexdigest([ tool, canonical(request) ].to_json)
          replay = replay_for(account_id, key, fingerprint)
          return replay if replay

          @repo.transaction do
            outcome = yield
            changed = outcome[:before] != outcome[:after]
            event = nil
            if changed
              event = @repo.create!(account_id: account_id, service_account_id: service_account_id, actor: actor.to_s.first(200),
                                    client_id: client_id.to_s.first(200).presence, tool: tool,
                                    record_type: outcome[:record_type], record_id: outcome[:record_id]&.to_s,
                                    before: outcome[:before], after: outcome[:after], idempotency_key: key,
                                    request_fingerprint: fingerprint, response_status: outcome[:created] ? 201 : 200)
            end
            result(outcome[:record_type], outcome[:record_id], outcome[:after], changed: changed, replayed: false,
                   created: outcome[:created] && changed, audit_event_id: event&.id)
          end
        rescue ActiveRecord::RecordNotUnique
          # Otra petición con la misma llave ganó la carrera: se responde con lo que ella dejó.
          replay_for(account_id, key, fingerprint) || raise
        end

        private

        def replay_for(account_id, key, fingerprint)
          event = @repo.find_by_key(account_id: account_id, idempotency_key: key)
          return nil unless event
          unless event.request_fingerprint == fingerprint
            raise Finanzas::CromoErrors::IdempotencyConflict, "esa Idempotency-Key ya se usó con otra petición"
          end

          result(event.record_type, event.record_id, event.after, changed: true, replayed: true, created: false,
                 audit_event_id: event.id)
        end

        def result(record_type, record_id, after, changed:, replayed:, created:, audit_event_id:)
          { record_type: record_type, record_id: record_id&.to_s, record: after, changed: changed, replayed: replayed,
            created: created, audit_event_id: audit_event_id }
        end

        def canonical(value)
          case value
          when Hash then value.to_h.transform_keys(&:to_s).sort.to_h.transform_values { |v| canonical(v) }
          when Array then value.map { |v| canonical(v) }
          else value.to_s
          end
        end
      end
    end
  end
end
