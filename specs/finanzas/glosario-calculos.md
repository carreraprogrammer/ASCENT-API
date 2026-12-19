# Glosario de cálculos — fuente de verdad del lenguaje

> 📋 Auditoría completa de fórmulas (ubicación exacta, respaldo bibliográfico y
> banderas de inconsistencia 🟢🟡🟠🔴): ver **`reporte-calculos.md`**.
> Estado: ✅ documento vivo — actualizar cuando cambie una fórmula
> Creado: 2026-06-12
> Regla ASCENT: la UI y el agente SIEMPRE usan el nombre plano. El término técnico
> es interno (código y prompts de sistema); nunca se le muestra al usuario.
> Cada número visible debe poder responder "¿de dónde sale?" con la explicación plana
> y los números del propio usuario.

| Nombre plano (lo que ve el usuario) | Término interno | Dónde se calcula |
|---|---|---|
| Margen libre / Cuánto puedes mover | `commitment_gap` | `CashFlowRunway` |
| Tu ritmo | `daily_necessary_burn` | `CashFlowRunway#compute_daily_burn` |
| Lo que tienes hoy | `confirmed_balance` | `SummaryController` |
| Días de colchón | `buffer_days` | `CashFlowRunway` |
| Tu estado (tranquilo/justo/en rojo) | `health_status` | `CashFlowRunway#classify_status` |
| Disponible real | `net_balance` | `TransactionRepository#balance` |
| Saldo arrastrado | `carryover_from_previous_month` | `SummaryController` |
| Meses de colchón (fondo) | `emergency_fund.months_covered` | `HealthMetrics` |
| Proyección a fin de mes | burn rate proyectado | `BurnRateCalculator` |
| Carga fija sobre tu ingreso | `ratio_gastos_fijos` | `HealthMetrics` |
| Carga de deudas sobre tu ingreso | `dti` | `HealthMetrics` |
| Lo que ahorras de tu ingreso | `tasa_ahorro` | `HealthMetrics` |
| Edad de tu plata | `age_of_money` | `HealthMetrics` |
| Ingreso extra del mes | `realized_overflow` | `SummaryController` |
| Prioridad del excedente | `coaching_priority` | `HealthMetrics` |

---

## Fórmulas y explicación plana

### Margen libre (`commitment_gap`)
```
margen_libre = lo_que_tienes_hoy
             − pagos_que_vencen_antes_del_próximo_ingreso (lo no pagado aún)
             − (tu_ritmo × días_hasta_el_próximo_ingreso)
```
**Explicación plana:** "Tomamos lo que tienes hoy, le restamos los pagos fijos que
vencen antes de tu próximo ingreso y lo que vas a necesitar para el día a día hasta
esa fecha. Lo que queda es tuyo para mover sin poner nada en riesgo."

### Tu ritmo (`daily_necessary_burn`)
```
ritmo = suma de gastos confirmados de categoría "necessary"
        de los últimos 30 días ÷ 30
```
- **NO incluye** pagos comprometidos (arriendo, cuotas, suscripciones) — esos se
  cuentan aparte como compromisos. Tampoco gasto flexible (RFC-0001: el tier `flexible`
  absorbe lo que antes era discrecional/inversión-en-sí/social).
- Requiere ≥ 14 días de historial; si no hay, usa $30.000/día como estimado
  (`has_sufficient_history: false` → la UI debe decir "estimado").

**Explicación plana:** "Es el promedio diario de tus gastos del día a día (mercado,
transporte, comida) en los últimos 30 días. Tus pagos fijos no entran aquí — esos
los contamos aparte."

### Lo que tienes hoy (`confirmed_balance`)
```
lo_que_tienes_hoy = ingresos confirmados − gastos confirmados + saldo arrastrado del mes anterior
```

### Días de colchón (`buffer_days`)
```
colchón = ((lo_que_tienes_hoy − pagos_antes_del_próximo_ingreso) ÷ tu_ritmo)
        − días_hasta_el_próximo_ingreso
```
**Plana:** "Cuántos días de respiro te quedan después de llegar a tu próximo ingreso."

### Tu estado (`health_status`)
- **En rojo (critical):** lo que tienes hoy ≤ 0, o el margen libre es negativo.
- **Justo (warning):** el colchón es menor a 2 días.
- **Tranquilo (comfortable):** el resto.

### Próximo ingreso
El día más cercano en el futuro entre las fechas esperadas de tus fuentes de ingreso
activas (incluye quincenas con schedules). El ingreso de HOY ya está dentro de
"lo que tienes hoy", por eso no cuenta. Sin fuentes → fin de mes.

### Disponible real (`net_balance`)
```
disponible_real = balance_del_mes + saldo_arrastrado
```
donde `balance_del_mes = ingresos confirmados − gastos confirmados del mes`.

Los **ajustes de conciliación** (`balance_adjustments`) suman o restan al saldo acumulado
para cuadrarlo con el banco, pero NO son ingresos ni gastos: no aparecen en ninguna
estadística, presupuesto ni ritmo. Aparecen solo dentro del "saldo arrastrado".

### Meses de colchón del fondo de emergencia (`months_covered`)
```
meses = saldo_del_fondo ÷ suma de TODAS las obligaciones mensuales activas
        (incluye mínimos de deuda — en Colombia no pagarlos reporta a DataCrédito)
```
Metas: 1 mes (starter) · 3 meses (suficiente) · 6 meses (óptimo).

### Proyección a fin de mes (burn rate proyectado, por gaveta)
```
proyección = (gastado_en_la_gaveta ÷ días_transcurridos) × días_del_mes
```
**Plana:** "Si sigues a este paso, así terminas el mes."

### Carga fija sobre tu ingreso (`ratio_gastos_fijos`)
```
carga_fija = obligaciones recurrentes mensuales ÷ ingreso base del plan × 100
```
≤50% excelente · 51-65% saludable · 66-75% alerta · >75% crítico (problema
estructural, no de disciplina).

### Carga de deudas (`dti`)
```
dti = pagos mínimos mensuales de deudas activas ÷ ingreso base × 100
```
≤20% segura · 21-35% advertencia · >35% estrés.

### Lo que ahorras (`tasa_ahorro`)
```
tasa = aportes mensuales a metas activas ÷ ingreso base × 100
```

### Edad de tu plata (`age_of_money`)
Promedio de días entre que la plata entró y se gastó (últimos 10 egresos, FIFO
aproximado). ≥30 días = ya no vives quincena a quincena.

### Prioridad del excedente (`coaching_priority`)
Secuencia fija (NC-3): fondo starter de 1 mes → atacar deuda → fondo de 3 meses →
invertir. La calcula la API; los agentes la obedecen sin re-derivarla.

---

## Notas de drift
- `safe_to_deploy` ya no existe como interactor (`LiquidityProjection` referenciado
  en CLAUDE.md no está en el código). El guardarraíl real es `commitment_gap`.

---

## Flujo de caja (ASC-8 y ASC-10, `GET /api/v1/cash_flow`)

```
pesos_disponibles = saldo de las cuentas de activo en COP        (los dólares se muestran aparte)
neto_total        = pesos_disponibles + dólares a la TRM del día - tarjeta_por_pagar.total
neto_solo_pesos   = pesos_disponibles - tarjeta_por_pagar.total   (neto_hoy es el mismo valor, un ciclo más)
neto_hoy (ASC-8)  = pesos_disponibles − tarjeta_por_pagar.total
saldo(día)        = saldo(día anterior) + ingresos(día) − obligaciones(día) − débito_tarjeta(día)
margen_libre (ASC-10, hasta fin de mes) = pesos + dólares a TRM + ingresos esperados (pesos y USD)
                                          - obligaciones pendientes - tarjeta por pagar
margen_libre (ASC-8) = ingresos esperados por llegar + pesos disponibles
                                  − obligaciones pendientes − débito de tarjeta
```
**Explicación plana:** "Pesos disponibles" es lo que hay hoy en pesos. "Neto" es eso menos lo que debes de la tarjeta. El margen libre sí cuenta el ingreso que falta por llegar, y la pantalla muestra su fórmula. Los dólares se muestran en dólares con su equivalente a la TRM del día, pero no suman a los pesos. La proyección va día por día hasta el próximo ingreso y hasta fin de mes; el punto más bajo es el menor saldo del tramo y, si es negativo, `faltante` dice cuánto falta y qué día. Lo de hoy se da por incluido en el saldo de hoy. Las cuotas de deudas ligadas a una tarjeta salen en el pago de la tarjeta, no como obligación aparte.

**ASC-10 (reemplaza lo anterior donde se contradice):** "Neto" suma los dólares a la TRM del día; el neto solo en pesos no los cuenta. El margen libre usa la fórmula de ASC-10 (incluye dólares y el ingreso esperado en USD y extraordinario).
- **Titular** (`titular.tipo`): `convertir_usd` cuando faltan pesos pero alcanzan los dólares (cuántos USD convertir, a cuántos pesos equivale y qué día); `faltante` ("Te faltan ...") solo cuando no alcanza ni con dólares; `alcanza` si no falta nada.
- **Tarjeta por pagar, por tarjeta:** `dia_corte`, `dia_limite_pago` y `dia_habitual_pago` (el día en que Daniel suele pagar; si falta cae a `debit_day`), `proximo_pago_habitual`, `limite_sin_intereses` (primer día límite de pago posterior al próximo corte) y `pago_esperado_corte` (lo que se debe de la tarjeta; baja con cada abono suelto). La proyección paga la tarjeta en su día habitual de pago. Las tarjetas no se debitan solas.
- **Obligaciones con tarjeta** (`recurring_obligations.payment_method = card` + `payment_card_id`): no bajan los pesos; suben la tarjeta por pagar en su fecha (`obligaciones_tarjeta`) y salen en el pago de esa tarjeta.
- **Ingresos en USD:** una fuente semanal (`cadence = weekly`) con su `day_of_week` (0 domingo .. 6 sábado; GEM = jueves, 4) reparte su monto mensual entre los días de la semana que tiene el mes (monto / jueves del mes). Se muestra en `ingresos_usd` con su equivalente `ingresos_usd_cop` a la TRM y no se suma al saldo en pesos. Sin `day_of_week` no se proyecta. No cuenta como "próximo ingreso" (ese sigue siendo el de pesos).
- **Ingreso extraordinario esperado** (`/api/v1/expected_incomes`: nombre, fecha, monto, moneda): entra a la proyección en su fecha mientras está `expected`; al llegar un ingreso real confirmado de la misma moneda, sin fuente de ingreso propia, entre 3 días antes y 15 después y dentro del 10% del monto, queda `fulfilled` (con `fulfilled_transaction_id`) y sale, sin contarse dos veces.
- Pago del corte e intereses de tarjeta: ver `medios-de-pago.md` sección 10 (el residuo va a "Costos financieros").

**ASC-14 (obligaciones por período, pausas e ingreso ya recibido):**
- **Cobertura por período:** cada vencimiento de una obligación es un período `YYYY-MM`. Un pago ligado (`transactions.recurring_obligation_id`) cubre el período guardado en `transactions.obligation_period` o, si no lo trae, el vencimiento más cercano a la fecha del pago que otro pago no cubra ya (el próximo o, hacia atrás, el anterior). Un período cubierto no sale en `obligaciones_proximas` ni suma en `obligaciones` de la proyección. Desaplicar el pago lo devuelve a pendiente sin tocar la transacción.
- **Omisión y pausa:** `recurring_obligations.omit_periods` (lista de `YYYY-MM`) y `pause_until` (fecha, inclusive) dejan la obligación activa pero no la cuentan en esos períodos ni fechas.
- **Ingreso ya recibido:** un ingreso real ligado a una fuente cumple su fecha esperada más cercana (a 10 días o menos, una sola vez cada uno); esa fecha no se proyecta otra vez ni cuenta como `proximo_ingreso`.
- **Pago a deuda:** `cuota` = intereses (los indicados o saldo × tasa mensual / 100, redondeado y sin pasar del pago) + capital (el resto); `abono_capital` = todo a capital. El saldo baja por el capital; si hay un ajuste manual del saldo (`crear_o_editar_deuda`) de ese día o posterior, el saldo no se mueve. Repetir no resta otra vez.
- **Traslado USD/COP:** el monto en moneda extranjera tiene que ser menor que el monto en COP; si no, 422 `implausible_conversion`.

**ASC-12 (posible duplicado de ingreso):** un mismo pago puede llegar en dos correos (el anuncio y la confirmación) con `source_event_id` distinto. Al crear un ingreso `pending` con fuente de ingreso resuelta, si ya existe otro ingreso (pendiente o confirmado) del mismo usuario, con la misma fuente, la misma moneda y el mismo monto original (en COP, el monto), con fecha a 3 días o menos (constante `POSSIBLE_DUPLICATE_WINDOW_DAYS` en `CreateTransaction`, ventana inclusiva), el nuevo queda `pending` con `metadata.possible_duplicate_of` = id del existente y no se autoconfirma por fuente (`income_source_match`). Nunca se descarta: el usuario decide. Un pendiente no mueve el saldo de las cuentas (solo suman las confirmadas), pero el `balance_total` del resumen mensual sí incluye pendientes. A más de 3 días ambos se confirman como siempre. Sin fuente resuelta no cambia nada. El mismo `source_event_id` sigue dando 409.
