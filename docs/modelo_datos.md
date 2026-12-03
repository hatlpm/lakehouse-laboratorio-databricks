# Modelo de datos de Gold

Este documento describe el modelo de `laboratorio.gold` (una constelación de hechos) y la fórmula de cada indicador del dashboard.
Se lee antes de cambiar una tabla de Gold, al armar el dashboard o al preparar la defensa.

## 1. Tipo de modelo y diagrama

El modelo no es una sola estrella: es una **constelación de hechos** (galaxy schema).

| Pieza | Qué es aquí |
|---|---|
| Dos tablas de hechos | `fact_determinacion` (proceso de analizar) y `fact_remision` (proceso de recibir), cada una con su grano |
| Dimensiones conformadas | `dim_fecha` y `dim_cliente`: las usan los dos hechos con las mismas claves, así una cifra de cada hecho se puede poner lado a lado por día o por cliente |
| Dimensiones propias de `fact_determinacion` | `dim_metodo`, `dim_control`, `dim_estandar` (SCD tipo 2) |
| Relación entre los hechos | No hay clave foránea entre ellos. `fact_determinacion.remision_id` es una dimensión degenerada (un identificador sin tabla propia) que permite bajar de una remisión a sus determinaciones |

```
     dim_metodo      dim_control      dim_estandar (SCD tipo 2)
     metodo_sk       control_sk       estandar_sk
          \               |               /
           v              v              v
        +------------------------------------------+
        |            fact_determinacion            |  1 fila por determinación (30.338)
        |  remision_id = dimensión degenerada      |  CLUSTER BY (fecha_reporte_sk,
        |  fecha_recepcion (de su remisión, RG14)  |              cliente_sk)
        +------------------------------------------+
           ^                                  ^
  fecha_hoja_sk, fecha_reporte_sk         cliente_sk
           |                                  |
     +---------------------+       +-----------------------+
     | dim_fecha           |       | dim_cliente           |   dimensiones conformadas
     | fecha_sk            |       | cliente_sk            |
     | inicio_semana       |       | 0 = Sin cliente       |
     +---------------------+       +-----------------------+
           |                                  |
   fecha_recepcion_sk                     cliente_sk
           v                                  v
        +------------------------------------------+
        |              fact_remision               |  1 fila por remisión recibida (1.601)
        |  origen_recepcion: libro de recepción    |
        |                    o BD ordenes (RG14)   |
        +------------------------------------------+

  Las flechas van de la dimensión al hecho que la usa.
  bitacora_pipeline: tabla aparte, 1 fila por ejecución (PRE-8)
  Vistas v_pre*: leen los hechos y las dimensiones; una vista por pregunta
```

## 2. Tablas

### Dimensiones

| Tabla | Grano | Clave | Columnas principales | De dónde sale | Filas |
|---|---|---|---|---|---|
| `dim_fecha` | 1 día de 2026 | `fecha_sk` (INT `yyyyMMdd`) | `fecha`, `anio`, `mes`, `nombre_mes`, `semana_iso`, `inicio_semana` (lunes), `dia_semana` (1 = lunes), `nombre_dia` | Generada con `sequence()`. La semana va de lunes a domingo (RG11, DA-31) | 365 |
| `dim_cliente` | 1 cliente que algún hecho usa | `cliente_sk` (INT) | `cliente_nombre` | Unión de los nombres que usan los hechos: `silver.remisiones.cliente` (libro de recepción), `silver.remisiones_bd_ordenes.cliente` (RS11) y `cliente_hoja` de las determinaciones sin remisión. Se normaliza con `upper(trim())` y espacios simples. La fila `0` es `Sin cliente`. La clave sale de `row_number()` por nombre | 5 (4 clientes + `Sin cliente`) |
| `dim_metodo` | 1 método | `metodo_sk` (INT) | `metodo_codigo`, `metodo_descripcion` | Catálogo fijo: `EF-GRV`, `EF-RET`, `EF-AA`, `SIN METODO` (RS02) | 4 |
| `dim_control` | 1 tipo de control | `control_sk` (INT) | `muestra_control`, `clase_control`, `origen_control` | Combinaciones distintas de Silver. Origen nulo pasa a `no aplica` | 17 |
| `dim_estandar` | 1 versión de un estándar | `estandar_sk` (BIGINT IDENTITY) | `codigo_std`, `valor_referencia`, `desviacion_estandar`, `valid_from`, `valid_to`, `is_current` | `silver.estandares`, con historial SCD tipo 2 (notebook 03, RG01 a RG03) | 24 versiones (22 vigentes; las 2 cerradas son del estándar inventado `STD-DEMO`) |

`dim_cliente` antes tenía 7 filas: dos variantes de escritura en las hojas de resultados creaban clientes sin hechos. Ahora el nombre de una fila de BD ordenes solo entra si la fila no tiene remisión, así una variante mal escrita no crea un cliente cuando su remisión ya tiene el nombre correcto. Sigue sin existir un catálogo maestro de clientes.

### Hechos y registro

| Tabla | Grano | Clave | Columnas principales | De dónde sale | Filas |
|---|---|---|---|---|---|
| `fact_remision` | 1 remisión recibida | `remision_id` | `fecha_recepcion`, `origen_recepcion` (`libro de recepción`, `BD ordenes`), `tipo_remision` (`fisica`, `digital`, `sin muestras`, `sin libro de recepción`), `muestras_recibidas`, `determinaciones`, `determinaciones_reportadas`, `fecha_primer_reporte`, `fecha_ultimo_reporte`, `horas_primera_entrega`, `horas_entrega_completa`, `esta_pendiente` | `silver.remisiones` (958) + `silver.remisiones_bd_ordenes` (643), RG14. Conteos de `silver.muestras_recibidas` y `silver.determinaciones` por remisión. Si la remisión viene de BD ordenes, `muestras_recibidas` = códigos de muestra distintos registrados ahí | 1.601 |
| `fact_determinacion` | 1 determinación | `determinacion_id` | `remision_id` (dimensión degenerada), `hoja_trabajo_id`, `tipo_muestra`, `estado_muestra`, `es_reanalisis`, `es_reportada`, `fecha_recepcion`, `fecha_reporte`, `tenor_au_gton`, `horas_respuesta`, `en_plazo`, `control_evaluado`, `control_cumple`, `z_estandar`, `rsd_par`, `precision_par` | `silver.determinaciones` + `silver.remisiones` + `silver.remisiones_bd_ordenes` + `silver.parametros` + `dim_estandar`. Reglas RG04 a RG10 y RG14 | 30.338 |
| `bitacora_pipeline` | 1 ejecución del notebook | `ejecutado_en` | `ultimo_reporte`, `horas_cierre_a_analitica`, `determinaciones`, `remisiones` | `fact_determinacion` y `fact_remision` al terminar la carga. Es la única tabla que agrega filas | 1 por ejecución |

### Reglas de Gold

| Regla | Qué hace |
|---|---|
| RG04 | El cliente de una determinación es el de su remisión: primero el del libro de recepción y, si la remisión no está ahí, el de la remisión reconstruida de BD ordenes (RS11). Si la fila no tiene remisión, es el de la hoja. Si no hay ninguno, es `0` |
| RG05 | Las horas de respuesta son horas corridas entre `fecha_recepcion` y `fecha_reporte`, sin redondeo. Solo se miden en filas reportadas. Una diferencia negativa queda nula. En `fact_remision` se aplica igual a la primera y a la última entrega |
| RG06 | `en_plazo` se evalúa solo en `EF-GRV` con horas medidas: `horas_respuesta <= plazo_horas_ef_grv` |
| RG07 | Un blanco se evalúa si tiene tenor. Cumple si el tenor es menor que `limite_blanco_gton` |
| RG08 | Un estándar se une a la versión de `dim_estandar` vigente en la fecha de la hoja. Cumple si `abs(tenor − valor_referencia) <= 3 × desviacion_estandar` |
| RG09 | Un duplicado se une a su original en la misma hoja (Thompson-Howarth). Cumple si `rsd_par < precision_par`. El veredicto va en la fila del duplicado |
| RG10 | En retalla (`EF-RET`), estándares y duplicados quedan sin evaluar (hueco H-6) |
| RG11 | La semana va de lunes a domingo |
| RG12 | Una remisión está pendiente si no tiene ninguna determinación reportada |
| RG13 | La fecha de una analizada es su fecha de reporte (DA-23) |
| RG14 | La recepción de una remisión sale del libro de recepción; si la remisión no está ahí, de BD ordenes (`silver.remisiones_bd_ordenes`, RS11: la primera `Fecha` de la remisión). `fact_remision.origen_recepcion` dice cuál se usó y `fact_determinacion.fecha_recepcion` la lleva a cada determinación |

Por qué la `Fecha` de BD ordenes sirve como recepción: es el momento en que la remisión se registró. Lo indicó el responsable del laboratorio y los datos lo confirman: donde existen las dos fuentes (18.144 filas), la diferencia con el libro de recepción tiene mediana 0 h y 16.793 filas difieren menos de 1 hora.

## 3. Relaciones

| Clave foránea | Dimensión | Nulos permitidos |
|---|---|---|
| `fact_determinacion.fecha_hoja_sk` | `dim_fecha.fecha_sk` | No |
| `fact_determinacion.fecha_reporte_sk` | `dim_fecha.fecha_sk` | Sí: la determinación no tiene fecha de reporte |
| `fact_determinacion.cliente_sk` | `dim_cliente.cliente_sk` | No: sin cliente es `0` |
| `fact_determinacion.metodo_sk` | `dim_metodo.metodo_sk` | No |
| `fact_determinacion.control_sk` | `dim_control.control_sk` | No |
| `fact_determinacion.estandar_sk` | `dim_estandar.estandar_sk` | Sí: solo los estándares la llevan |
| `fact_remision.fecha_recepcion_sk` | `dim_fecha.fecha_sk` | No |
| `fact_remision.cliente_sk` | `dim_cliente.cliente_sk` | No |

`fact_determinacion.remision_id` no es una clave foránea: es una dimensión degenerada. Entre los dos hechos no se declara ninguna relación; para ver las determinaciones de una remisión se filtra `fact_determinacion` por `remision_id`. Puede ser nula cuando la fila no tiene remisión (DQ04).

Las claves primarias y foráneas están declaradas en Unity Catalog como informativas, salvo las de `dim_estandar` (las gestiona el notebook 03). Databricks no las valida al escribir. La validación de huérfanos se hace con conteos (DQ36 a DQ43).

## 4. Tiempo de respuesta

Hay dos medidas, alineadas con el análisis de capacidad previo del laboratorio. Las dos parten de la recepción de la remisión (RG14) y cuentan horas corridas.

```
 recepción ───────────────────────────────────────────────────────────► tiempo
 (RG14)         reporte det. 1        reporte det. 2         reporte det. N
    |                 |                     |                      |
    |<-- horas_respuesta (det. 1) -->|                             |
    |<---------- horas_respuesta (det. 2) ---------->|             |
    |<-- horas_primera_entrega ----->|                             |
    |<------------------- horas_entrega_completa ----------------->|
```

| Medida | Grano | Desde | Hasta | Columnas | Indicador |
|---|---|---|---|---|---|
| Por muestra | 1 determinación reportada | Recepción de su remisión | `Fecha reporte` de esa determinación | `fact_determinacion.horas_respuesta`, `en_plazo` | Principal: % de determinaciones `EF-GRV` reportadas en ≤ 30 h, meta 90 %. También la mediana de horas |
| Por remisión | 1 remisión | Recepción | Primer reporte (`horas_primera_entrega`) y último reporte (`horas_entrega_completa`) | `fact_remision` | Promedio de horas a la primera entrega y % de remisiones con primera entrega en ≤ 30 h. Todas las remisiones pesan igual, tengan 1 o 100 muestras |

Cobertura: 19.906 de las 19.995 determinaciones reportadas tienen horas (antes de RG14 eran 11.256). Las 89 restantes no tienen fecha de reporte, no tienen remisión o su diferencia sale negativa (RG05). En todo el año: `EF-GRV` 16.341 de 18.483 en plazo (88,4 %), mediana 21,2 h. Remisiones pendientes: 9.

## 5. Métricas del dashboard

| Indicador | Fórmula | Fuente | Pregunta | Límites declarados |
|---|---|---|---|---|
| % `EF-GRV` reportado en 30 h o menos | `avg(en_plazo)` sobre una fila por determinación reportada con horas; `en_plazo` es nulo fuera de `EF-GRV`, así que solo cuentan las `EF-GRV` | Tarjeta: `g_dia_muestra`; gráficos: `g_plazo` (`fact_determinacion`) | PRE-2 | Fecha = día de reporte. Meta 90 % (va en el título; no es un parámetro). Plazo en `silver.parametros` (DA-25) |
| Cumplimiento del plazo de 30 h (`EF-GRV`) | `sum(determinaciones)` por `cumplimiento` (En plazo ≤ 30 h / Fuera de plazo > 30 h) | `g_plazo` | PRE-2 | Fecha = día de reporte. Una fila por determinación `EF-GRV` con `en_plazo` no nulo: en todo el año 16.341 + 2.142 = 18.483 |
| Horas por muestra (mediana) | `median(horas_respuesta)` | Tarjeta: `g_dia_muestra`; gráfico: `g_muestra` | PRE-2 | Fecha = día de reporte. Horas corridas. Las negativas quedan nulas (RG05) |
| Horas a la primera entrega, por remisión (promedio) | `avg(horas_primera_entrega)` sobre una fila por remisión | `g_dia_remision` (`fact_remision`) | PRE-2 | Fecha = día de la primera entrega (`fecha_primer_reporte`). Una remisión sin reporte no cuenta |
| Muestras analizadas por mes | `sum(determinaciones)` por mes y método | `g_analizadas_mes` (`fact_determinacion`) | PRE-1 | Misma definición que "Determinaciones analizadas"; el total del año coincide con la vista (23.942) |
| Remisiones recibidas | `sum(remisiones_recibidas)` | `v_pre1_muestras_dia` | PRE-1 | Fecha = fecha de recepción (RG14). Antes del libro de recepción solo existen las remisiones que llegaron a BD ordenes |
| Muestras recibidas | `sum(muestras_recibidas)` | `v_pre1_muestras_dia` (en Gerencia, datasets `g_dia_flujo` y `g_flujo`) | PRE-1 | Las digitales salen de la copia `Muestras_digital`, no de los 481 libros (DAT-1). Una remisión con muestras físicas y digitales queda como `fisica`. Si la remisión viene de BD ordenes, cuenta los códigos de muestra registrados ahí |
| Determinaciones analizadas | `sum(determinaciones_analizadas)` | `v_pre1_muestras_dia` | PRE-1 | Unidad = determinación, no muestra. Cuenta las filas con fecha de reporte que no son control interno. Fecha = fecha de reporte (RG13) |
| Determinaciones reportadas | `sum(determinaciones_reportadas)` en PRE-1; `sum(reportadas)` en PRE-4 | `v_pre1_muestras_dia`, `v_pre4_analisis` | PRE-1, PRE-4 | Reportada = estado `Cumple` o `Repeticion` y no es control interno (RS08) |
| Sin reporte | `sum(sin_reporte)` | `v_pre4_analisis` | PRE-4 | Fecha = fecha de reporte; si no hay, fecha de la hoja. Incluye controles; se filtran con `clase_control` |
| Remisiones pendientes | `count(*)`; antigüedad con `dias_antiguedad` | `v_pre1_pendientes` | PRE-1 | Pendiente = recibida sin ninguna determinación reportada (RG12). Una remisión con un solo reporte ya no cuenta. No depende del día elegido |
| Horas promedio de respuesta (vista) | `sum(suma_horas_respuesta) / sum(determinaciones_con_horas)` | `v_pre2_tiempo_respuesta` | PRE-2 | Fecha = fecha de reporte. Queda como definición sumable en SQL; la página Gerencia no la usa porque necesita la mediana, que solo se calcula sobre filas sueltas |
| Horas del cierre a la analítica | `horas_cierre_a_analitica` de la fila con `es_ultima_ejecucion` | `v_pre8_actualidad` | PRE-8 | El cierre se aproxima con el último `fecha_reporte`. Hora de Colombia. Una fila por ejecución del notebook |
| % de controles que cumplen, por clase | `100 × sum(cumplen) / sum(evaluados)`, filtrado por `clase_control` | `v_pre10_controles_semana` | PRE-10 | Semana de lunes a domingo según la fecha de la hoja. Retalla sin evaluar (RG10). `sin_evaluar` muestra cuántos controles quedan fuera del porcentaje |

**Dos controles de fecha (página Gerencia).**

| Control | Tipo | Datasets | Qué hace |
|---|---|---|---|
| Día (tarjetas) | Parámetro `:dia` | `g_dia_flujo`, `g_dia_muestra`, `g_dia_remision` | Cada dataset filtra `fecha = :dia`. Por defecto, el último día con determinaciones reportadas; el generador lo calcula al publicar (`defecto_sql`) |
| Rango de fechas (gráficos) | Filtro de rango sobre `fecha` | `g_plazo`, `g_flujo`, `g_muestra`, `g_analizadas_mes` | Los datasets traen todo el año, sin parámetro; el rango los recorta |

Reglas para sumar en el dashboard:

- Las vistas entregan conteos y sumas. Los promedios y porcentajes se calculan en el dashboard, después de filtrar.
- Un porcentaje no se promedia entre días: se suman numerador y denominador, o se promedia un 0/1 sobre filas de detalle.
- La mediana no se puede armar con sumas: por eso `g_dia_muestra`, `g_muestra`, `g_plazo` y `g_dia_remision` entregan filas de detalle (una determinación o una remisión).
- Cada vista y cada dataset expone `fecha` (DATE) para filtrar.
