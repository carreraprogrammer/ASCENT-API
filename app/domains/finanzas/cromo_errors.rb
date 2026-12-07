module Finanzas
  # ASC-7: errores de los endpoints del cromo. Sus mensajes nunca llevan montos ni conceptos.
  module CromoErrors
    class NotFound < StandardError; end
    class Invalid < StandardError; end
    class IdempotencyConflict < StandardError; end
  end
end
