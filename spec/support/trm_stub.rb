# ASC-6: los specs nunca salen a datos.gov.co. stub_trm fija la respuesta del cliente HTTP
# de la TRM (lo que devolvería la fila más reciente con vigenciadesde <= fecha).
module TrmStub
  def stub_trm(rate:, valid_from: Date.new(2026, 12, 7), valid_to: valid_from)
    allow_any_instance_of(Finanzas::Gateways::TrmClient)
      .to receive(:latest_on_or_before)
      .and_return({ rate: BigDecimal(rate.to_s), valid_from: valid_from, valid_to: valid_to })
  end

  def stub_trm_unavailable
    allow_any_instance_of(Finanzas::Gateways::TrmClient).to receive(:latest_on_or_before).and_return(nil)
  end
end

RSpec.configure do |config|
  config.include TrmStub
end
