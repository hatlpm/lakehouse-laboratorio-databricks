# Modelo de datos de Gold

Este documento describe el modelo en estrella de `laboratorio.gold` y la fórmula de cada indicador del dashboard.
Se lee antes de cambiar una tabla de Gold, al armar el dashboard o al preparar la defensa.

## 1. Diagrama

```
                 dim_fecha                         dim_cliente
          (fecha_sk, inicio_semana)            (cliente_sk, 0 = Sin cliente)
             |         |        \                 /            |
 fecha_recepcion_sk    |   fecha_hoja_sk       cliente_sk    cliente_sk
             |         |   fecha_reporte_sk     /              |
             v         v          v            v               v
      +----------------+       +---------------------------------------+
      | fact_remision  |       |          fact_determinacion           |
      | 1 fila por     |       |  1 fila por determinación             |
      | remisión       |       |  CLUSTER BY (fecha_reporte_sk,        |
      | recibida       |       |              cliente_sk)              |
      +----------------+       +---------------------------------------+
             ^                    ^              ^               ^
             |                    |              |               |
        remision_id          metodo_sk      control_sk      estandar_sk
     (relación lógica)            |              |               |
                             dim_metodo     dim_control     dim_estandar
                                                            (SCD tipo 2)

  bitacora_pipeline: tabla aparte, 1 fila por ejecución (PRE-8)
  Vistas v_pre*: leen los hechos y las dimensiones; una vista por pregunta
```

## 2. Tablas

### Dimensiones

| Tabla | Grano | Clave | Columnas principales | De dónde sale |
|---|---|---|---|---|
| `dim_fecha` | 1 día de 2026 | `fecha_sk` (INT `yyyyMMdd`) | `fecha`, `anio`, `mes`, `nombre_mes`, `semana_iso`, `inicio_semana` (lunes), `dia_semana` (1 = lunes), `nombre_dia` | Generada con `sequence()`. La semana va de lunes a domingo (RG11, DA-31) |
| `dim_cliente` | 1 cliente | `cliente_sk` (INT) | `cliente_nombre` | Unión de `silver.remisiones.cliente` y `silver.determinaciones.cliente_hoja`, con `upper(trim())` y espacios simples. La fila `0` es `Sin cliente`. La clave sale de `row_number()` por nombre |
| `dim_metodo` | 1 método | `metodo_sk` (INT) | `metodo_codigo`, `metodo_descripcion` | Catálogo fijo: `EF-GRV`, `EF-RET`, `EF-AA`, `SIN METODO` (RS02) |
| `dim_control` | 1 tipo de control | `control_sk` (INT) | `muestra_control`, `clase_control`, `origen_control` | Combinaciones distintas de Silver. Origen nulo pasa a `no aplica` |
| `dim_estandar` | 1 versión de un estándar | `estandar_sk` (BIGINT IDENTITY) | `codigo_std`, `valor_referencia`, `desviacion_estandar`, `valid_from`, `valid_to`, `is_current` | `silver.estandares`, con historial SCD tipo 2 (notebook 03, RG01 a RG03) |

### Hechos y registro

| Tabla | Grano | Clave | Columnas principales | De dónde sale |
|---|---|---|---|---|
| `fact_remision` | 1 remisión recibida | `remision_id` | `fecha_recepcion`, `tipo_remision` (`fisica`, `digital`, `sin muestras`), `muestras_recibidas`, `determinaciones`, `determinaciones_reportadas`, `fecha_primer_reporte`, `fecha_ultimo_reporte`, `horas_primera_entrega`, `horas_entrega_completa`, `esta_pendiente` | `silver.remisiones` + conteos de `silver.muestras_recibidas` y `silver.determinaciones` por remisión |
| `fact_determinacion` | 1 determinación | `determinacion_id` | `remision_id`, `hoja_trabajo_id`, `tipo_muestra`, `estado_muestra`, `es_reanalisis`, `es_reportada`, `fecha_reporte`, `tenor_au_gton`, `horas_respuesta`, `en_plazo`, `control_evaluado`, `control_cumple`, `z_estandar`, `rsd_par`, `precision_par` | `silver.determinaciones` + `silver.remisiones` + `silver.parametros` + `dim_estandar`. Reglas RG04 a RG10 |
| `bitacora_pipeline` | 1 ejecución del notebook | `ejecutado_en` | `ultimo_reporte`, `horas_cierre_a_analitica`, `determinaciones`, `remisiones` | `fact_determinacion` y `fact_remision` al terminar la carga. Es la única tabla que agrega filas |

### Reglas de Gold

| Regla | Qué hace |
|---|---|
| RG04 | El cliente de una determinación es el de su remisión. Si la remisión no está en recepción (antes de 2026-06-30), es el de la hoja. Si no hay ninguno, es `0` |
| RG05 | Las horas de respuesta son horas corridas entre `fecha_recepcion` y `fecha_reporte`, sin redondeo. Solo se miden en filas reportadas. Una diferencia negativa queda nula |
| RG06 | `en_plazo` se evalúa solo en `EF-GRV` con horas medidas: `horas_respuesta <= plazo_horas_ef_grv` |
| RG07 | Un blanco se evalúa si tiene tenor. Cumple si el tenor es menor que `limite_blanco_gton` |
| RG08 | Un estándar se une a la versión de `dim_estandar` vigente en la fecha de la hoja. Cumple si `abs(tenor − valor_referencia) <= 3 × desviacion_estandar` |
| RG09 | Un duplicado se une a su original en la misma hoja (Thompson-Howarth). Cumple si `rsd_par < precision_par`. El veredicto va en la fila del duplicado |
| RG10 | En retalla (`EF-RET`), estándares y duplicados quedan sin evaluar (hueco H-6) |
| RG11 | La semana va de lunes a domingo |
| RG12 | Una remisión está pendiente si no tiene ninguna determinación reportada |
| RG13 | La fecha de una analizada es su fecha de reporte (DA-23) |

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
| `fact_determinacion.remision_id` | `fact_remision.remision_id` | Relación lógica, sin restricción: las remisiones anteriores a 2026-06-30 no están en recepción |

Las claves primarias y foráneas están declaradas en Unity Catalog como informativas, salvo las de `dim_estandar` (las gestiona el notebook 03). Databricks no las valida al escribir. La validación de huérfanos se hace con conteos.

## 4. Métricas del dashboard

| Indicador | Fórmula | Vista | Pregunta | Límites declarados |
|---|---|---|---|---|
| Remisiones recibidas | `sum(remisiones_recibidas)` | `v_pre1_muestras_dia` | PRE-1 | Recepción solo desde 2026-06-30. Fecha = fecha de recepción |
| Muestras recibidas | `sum(muestras_recibidas)` | `v_pre1_muestras_dia` | PRE-1 | Las digitales salen de la copia `Muestras_digital`, no de los 481 libros (DAT-1). Una remisión con muestras físicas y digitales queda como `fisica` |
| Determinaciones analizadas | `sum(determinaciones_analizadas)` | `v_pre1_muestras_dia` | PRE-1 | Unidad = determinación, no muestra. Cuenta las filas con fecha de reporte que no son control interno. Fecha = fecha de reporte (RG13) |
| Determinaciones reportadas | `sum(determinaciones_reportadas)` en PRE-1; `sum(reportadas)` en PRE-4 | `v_pre1_muestras_dia`, `v_pre4_analisis` | PRE-1, PRE-4 | Reportada = estado `Cumple` o `Repeticion` y no es control interno (RS08) |
| Sin reporte | `sum(sin_reporte)` | `v_pre4_analisis` | PRE-4 | Fecha = fecha de reporte; si no hay, fecha de la hoja. Incluye controles; se filtran con `clase_control` |
| Remisiones pendientes | `count(*)`; antigüedad con `dias_antiguedad` | `v_pre1_pendientes` | PRE-1 | Pendiente = recibida sin ninguna determinación reportada (RG12). Una remisión con un solo reporte ya no cuenta |
| Horas promedio de respuesta | `sum(suma_horas_respuesta) / sum(determinaciones_con_horas)` | `v_pre2_tiempo_respuesta` (el dashboard calcula lo mismo como `AVG` fila por fila sobre `fact_determinacion`) | PRE-2 | Solo filas reportadas con remisión en recepción (desde 2026-06-30). Horas corridas, no hábiles. Las negativas se descartan (RG05) |
| % en plazo | `100 × sum(determinaciones_en_plazo) / sum(determinaciones_evaluadas_plazo)` | `v_pre2_tiempo_respuesta` | PRE-2 | Plazo solo para `EF-GRV` (RG06). El plazo es un valor de partida (DA-25) |
| Horas del cierre a la analítica | `horas_cierre_a_analitica` de la fila con `es_ultima_ejecucion` | `v_pre8_actualidad` | PRE-8 | El cierre se aproxima con el último `fecha_reporte`. Hora de Colombia. Una fila por ejecución del notebook |
| % de controles que cumplen, por clase | `100 × sum(cumplen) / sum(evaluados)`, filtrado por `clase_control` | `v_pre10_controles_semana` | PRE-10 | Semana de lunes a domingo según la fecha de la hoja. Retalla sin evaluar (RG10). `sin_evaluar` muestra cuántos controles quedan fuera del porcentaje |

Reglas para sumar en el dashboard:

- Las vistas entregan conteos y sumas. Los promedios y porcentajes se calculan en el dashboard, después de filtrar.
- Un porcentaje no se promedia entre días: se suman numerador y denominador.
- Cada vista expone `fecha` (DATE) para filtrar por rango.
