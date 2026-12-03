-- Databricks notebook source
-- MAGIC %md
-- MAGIC # 05 · Calidad de datos
-- MAGIC | | |
-- MAGIC |---|---|
-- MAGIC | Propósito | Medir, después de cada carga, si los datos de Bronze, Silver y Gold cumplen las reglas de calidad, guardar el resultado y detener el pipeline si el modelo está roto |
-- MAGIC | Entradas | `laboratorio.bronze` (7 tablas de 5 libros), `laboratorio.silver` (`determinaciones`, `remisiones`, `muestras_recibidas`), `laboratorio.gold` (dimensiones y hechos) |
-- MAGIC | Salidas | `gold.calidad_resultados` (historial: una tanda de filas por ejecución) · `gold.calidad_ejecucion_actual` (marca de la ejecución) · `gold.v_calidad_ultima` (última tanda, para el dashboard) · `silver.cuarentena_determinaciones` (filas que incumplen, con sus motivos) |
-- MAGIC | Tipos de regla | `nulos` · `unicidad` · `tipos` · `coherencia` entre tablas y capas · `rango` |
-- MAGIC | Severidad | `ERROR`: rompe el modelo (clave nula o repetida, capa que pierde filas, huérfano, intervalo SCD inválido). La puerta de calidad (última celda) falla y el job termina en FAILED · `AVISO`: el registro se marca y sigue |
-- MAGIC | Qué pasa con los que incumplen | Ningún registro se borra (L31). Un `AVISO` deja la fila en Silver y en Gold y la lista en `silver.cuarentena_determinaciones` con el código de la regla, para corregirla en el origen. Un `ERROR` no borra nada: el job termina en FAILED y avisa. Limitación: como calidad corre después de `gold`, las tablas de Gold ya quedaron recargadas; la mejora es validar en un esquema de preparación antes de publicar |
-- MAGIC | Forma | Cada celda `INSERT` mide un grupo de reglas con una CTE (`UNION ALL` de una consulta por regla) y comparte `ejecutado_en` con las demás celdas. `count_if(condición)` equivale al patrón `SUM(CASE WHEN condición THEN 1 ELSE 0 END)` del curso y devuelve 0, no nulo, en una tabla vacía. `pct_cumple` se trunca a 2 decimales: solo marca 100 si ninguna fila incumple |
-- MAGIC | Fundamento | Guía, componente 5 · semana 9 del curso: Data Quality como task del workflow (row counts por capa, null checks, integridad referencial, range checks) · reglas RS01 a RS11 de Silver y RG01 a RG03 del SCD tipo 2 |

-- COMMAND ----------

-- Historial de resultados: una tanda de filas por ejecución (no se reemplaza)
CREATE TABLE IF NOT EXISTS laboratorio.gold.calidad_resultados (
  ejecutado_en    TIMESTAMP COMMENT 'Marca de la ejecución: igual para todas las reglas de una tanda',
  regla_id        STRING    COMMENT 'DQ01, DQ02, …',
  capa            STRING    COMMENT 'bronze, silver o gold',
  tabla           STRING,
  tipo            STRING    COMMENT 'nulos, unicidad, tipos, coherencia o rango',
  descripcion     STRING    COMMENT 'Lo que se espera que cumpla cada fila',
  severidad       STRING    COMMENT 'ERROR = rompe el modelo y detiene el pipeline · AVISO = se marca y sigue',
  filas_evaluadas BIGINT,
  filas_incumplen BIGINT,
  pct_cumple      DOUBLE,
  accion          STRING    COMMENT 'Qué pasa con los registros que incumplen',
  cumple          BOOLEAN   COMMENT 'filas_incumplen = 0'
)
COMMENT 'Historial de las validaciones de calidad de datos'

-- COMMAND ----------

-- Marca de esta ejecución: todas las celdas INSERT la leen para que la tanda comparta ejecutado_en
CREATE OR REPLACE TABLE laboratorio.gold.calidad_ejecucion_actual AS
SELECT current_timestamp() AS ejecutado_en

-- COMMAND ----------

-- DQ01 a DQ07 · Nulos en Silver
INSERT INTO laboratorio.gold.calidad_resultados
WITH reglas AS (
  SELECT 'DQ01' AS regla_id, 'silver' AS capa, 'determinaciones' AS tabla, 'nulos' AS tipo,
         'determinacion_id no es nulo' AS descripcion, 'ERROR' AS severidad,
         count(*) AS filas_evaluadas, count_if(determinacion_id IS NULL) AS filas_incumplen,
         'Detiene el pipeline: una determinación sin clave no se puede cargar en Gold' AS accion
  FROM laboratorio.silver.determinaciones
  UNION ALL
  SELECT 'DQ02', 'silver', 'remisiones', 'nulos', 'remision_id no es nulo', 'ERROR',
         count(*), count_if(remision_id IS NULL),
         'Detiene el pipeline: una remisión sin clave no se puede cargar en Gold'
  FROM laboratorio.silver.remisiones
  UNION ALL
  SELECT 'DQ03', 'silver', 'remisiones', 'nulos', 'fecha_recepcion no es nula', 'ERROR',
         count(*), count_if(fecha_recepcion IS NULL),
         'Detiene el pipeline: sin fecha de recepción no hay horas de respuesta ni pendientes'
  FROM laboratorio.silver.remisiones
  UNION ALL
  SELECT 'DQ04', 'silver', 'determinaciones', 'nulos', 'remision_id no es nulo (IDREM con patrón AAA-999999)', 'AVISO',
         count(*), count_if(remision_id IS NULL),
         'Se conserva remision_id_original; la fila sigue en Silver y Gold y va a cuarentena'
  FROM laboratorio.silver.determinaciones
  UNION ALL
  SELECT 'DQ05', 'silver', 'determinaciones', 'nulos', 'Toda determinación reportada tiene fecha_reporte', 'AVISO',
         count_if(es_reportada), count_if(es_reportada AND fecha_reporte IS NULL),
         'Cuenta como reportada pero queda sin horas de respuesta; va a cuarentena'
  FROM laboratorio.silver.determinaciones
  UNION ALL
  SELECT 'DQ06', 'silver', 'determinaciones', 'nulos', 'Toda determinación reportada tiene tenor', 'AVISO',
         count_if(es_reportada), count_if(es_reportada AND tenor_au_gton IS NULL),
         'Cuenta como reportada sin valor de tenor; va a cuarentena'
  FROM laboratorio.silver.determinaciones
  UNION ALL
  SELECT 'DQ07', 'silver', 'determinaciones', 'nulos', 'posicion_hornada no es nula', 'AVISO',
         count(*), count_if(posicion_hornada IS NULL),
         'Marcada sin_posicion (RS10): no entra en la clave hoja + posición; va a cuarentena'
  FROM laboratorio.silver.determinaciones
)
SELECT e.ejecutado_en, r.regla_id, r.capa, r.tabla, r.tipo, r.descripcion, r.severidad,
       r.filas_evaluadas, r.filas_incumplen,
       coalesce(floor(10000 * try_divide(r.filas_evaluadas - r.filas_incumplen, r.filas_evaluadas)) / 100, 100) AS pct_cumple,
       r.accion, r.filas_incumplen = 0 AS cumple
FROM reglas AS r CROSS JOIN laboratorio.gold.calidad_ejecucion_actual AS e

-- COMMAND ----------

-- DQ08 a DQ10 · Unicidad en Silver (filas_incumplen = filas sobrantes de una clave repetida)
INSERT INTO laboratorio.gold.calidad_resultados
WITH reglas AS (
  SELECT 'DQ08' AS regla_id, 'silver' AS capa, 'determinaciones' AS tabla, 'unicidad' AS tipo,
         'determinacion_id es único' AS descripcion, 'ERROR' AS severidad,
         count(*) AS filas_evaluadas, count(*) - count(DISTINCT determinacion_id) AS filas_incumplen,
         'Detiene el pipeline: una clave repetida duplicaría la determinación en Gold' AS accion
  FROM laboratorio.silver.determinaciones
  UNION ALL
  SELECT 'DQ09', 'silver', 'remisiones', 'unicidad', 'remision_id es único', 'ERROR',
         count(*), count(*) - count(DISTINCT remision_id),
         'Detiene el pipeline: una remisión repetida duplicaría el hecho y sus horas de respuesta'
  FROM laboratorio.silver.remisiones
  UNION ALL
  SELECT 'DQ10', 'silver', 'determinaciones', 'unicidad', 'Hoja de trabajo + posición identifican una sola fila', 'AVISO',
         count(*), count_if(clave_repetida),
         'Marcada clave_repetida (RS10); no se borra porque no se sabe cuál es la correcta; va a cuarentena'
  FROM laboratorio.silver.determinaciones
)
SELECT e.ejecutado_en, r.regla_id, r.capa, r.tabla, r.tipo, r.descripcion, r.severidad,
       r.filas_evaluadas, r.filas_incumplen,
       coalesce(floor(10000 * try_divide(r.filas_evaluadas - r.filas_incumplen, r.filas_evaluadas)) / 100, 100) AS pct_cumple,
       r.accion, r.filas_incumplen = 0 AS cumple
FROM reglas AS r CROSS JOIN laboratorio.gold.calidad_ejecucion_actual AS e

-- COMMAND ----------

-- DQ11 a DQ18 · Unicidad en Gold: claves de los hechos, claves sustitutas y versión vigente del SCD tipo 2
INSERT INTO laboratorio.gold.calidad_resultados
WITH reglas AS (
  SELECT 'DQ11' AS regla_id, 'gold' AS capa, 'fact_determinacion' AS tabla, 'unicidad' AS tipo,
         'determinacion_id es único (grano: 1 determinación)' AS descripcion, 'ERROR' AS severidad,
         count(*) AS filas_evaluadas, count(*) - count(DISTINCT determinacion_id) AS filas_incumplen,
         'Detiene el pipeline: el hecho rompió su grano y contaría dos veces' AS accion
  FROM laboratorio.gold.fact_determinacion
  UNION ALL
  SELECT 'DQ12', 'gold', 'fact_remision', 'unicidad', 'remision_id es único (grano: 1 remisión)', 'ERROR',
         count(*), count(*) - count(DISTINCT remision_id),
         'Detiene el pipeline: el hecho rompió su grano y contaría dos veces'
  FROM laboratorio.gold.fact_remision
  UNION ALL
  SELECT 'DQ13', 'gold', 'dim_fecha', 'unicidad', 'fecha_sk es única', 'ERROR', count(*), count(*) - count(DISTINCT fecha_sk),
         'Detiene el pipeline: una clave sustituta repetida multiplica las filas del hecho al unir'
  FROM laboratorio.gold.dim_fecha
  UNION ALL
  SELECT 'DQ14', 'gold', 'dim_cliente', 'unicidad', 'cliente_sk es única', 'ERROR', count(*), count(*) - count(DISTINCT cliente_sk),
         'Detiene el pipeline: una clave sustituta repetida multiplica las filas del hecho al unir'
  FROM laboratorio.gold.dim_cliente
  UNION ALL
  SELECT 'DQ15', 'gold', 'dim_metodo', 'unicidad', 'metodo_sk es única', 'ERROR', count(*), count(*) - count(DISTINCT metodo_sk),
         'Detiene el pipeline: una clave sustituta repetida multiplica las filas del hecho al unir'
  FROM laboratorio.gold.dim_metodo
  UNION ALL
  SELECT 'DQ16', 'gold', 'dim_control', 'unicidad', 'control_sk es única', 'ERROR', count(*), count(*) - count(DISTINCT control_sk),
         'Detiene el pipeline: una clave sustituta repetida multiplica las filas del hecho al unir'
  FROM laboratorio.gold.dim_control
  UNION ALL
  SELECT 'DQ17', 'gold', 'dim_estandar', 'unicidad', 'estandar_sk es única', 'ERROR', count(*), count(*) - count(DISTINCT estandar_sk),
         'Detiene el pipeline: una clave sustituta repetida multiplica las filas del hecho al unir'
  FROM laboratorio.gold.dim_estandar
  UNION ALL
  SELECT 'DQ18', 'gold', 'dim_estandar', 'unicidad', 'A lo sumo una versión vigente (is_current) por codigo_std', 'ERROR',
         count(*), count_if(vigentes > 1),
         'Detiene el pipeline: una lectura de estándar se juzgaría contra dos valores de referencia'
  FROM (SELECT codigo_std, count_if(is_current) AS vigentes FROM laboratorio.gold.dim_estandar GROUP BY codigo_std)
)
SELECT e.ejecutado_en, r.regla_id, r.capa, r.tabla, r.tipo, r.descripcion, r.severidad,
       r.filas_evaluadas, r.filas_incumplen,
       coalesce(floor(10000 * try_divide(r.filas_evaluadas - r.filas_incumplen, r.filas_evaluadas)) / 100, 100) AS pct_cumple,
       r.accion, r.filas_incumplen = 0 AS cumple
FROM reglas AS r CROSS JOIN laboratorio.gold.calidad_ejecucion_actual AS e

-- COMMAND ----------

-- DQ19 a DQ29 · Tipos: valores que no cupieron en su tipo (Bronze) y valores fuera de catálogo (Silver)
INSERT INTO laboratorio.gold.calidad_resultados
WITH reglas AS (
  SELECT 'DQ19' AS regla_id, 'bronze' AS capa, 'remisiones' AS tabla, 'tipos' AS tipo,
         '_rescued_data vacío: cada valor cupo en el tipo de su columna' AS descripcion, 'AVISO' AS severidad,
         count(*) AS filas_evaluadas, count_if(_rescued_data IS NOT NULL) AS filas_incumplen,
         'El valor que no cupo se conserva en _rescued_data; la fila sigue y se revisa el origen' AS accion
  FROM laboratorio.bronze.remisiones
  UNION ALL
  SELECT 'DQ20', 'bronze', 'muestras_fisicas', 'tipos', '_rescued_data vacío: cada valor cupo en el tipo de su columna', 'AVISO',
         count(*), count_if(_rescued_data IS NOT NULL),
         'El valor que no cupo se conserva en _rescued_data; la fila sigue y se revisa el origen'
  FROM laboratorio.bronze.muestras_fisicas
  UNION ALL
  SELECT 'DQ21', 'bronze', 'muestras_digitales', 'tipos', '_rescued_data vacío: cada valor cupo en el tipo de su columna', 'AVISO',
         count(*), count_if(_rescued_data IS NOT NULL),
         'El valor que no cupo se conserva en _rescued_data; la fila sigue y se revisa el origen'
  FROM laboratorio.bronze.muestras_digitales
  UNION ALL
  SELECT 'DQ22', 'bronze', 'bd_ordenes_activo', 'tipos', '_rescued_data vacío: cada valor cupo en el tipo de su columna', 'AVISO',
         count(*), count_if(_rescued_data IS NOT NULL),
         'El valor que no cupo se conserva en _rescued_data; la fila sigue y se revisa el origen'
  FROM laboratorio.bronze.bd_ordenes_activo
  UNION ALL
  SELECT 'DQ23', 'bronze', 'bd_ordenes_anterior', 'tipos', '_rescued_data vacío: cada valor cupo en el tipo de su columna', 'AVISO',
         count(*), count_if(_rescued_data IS NOT NULL),
         'El valor que no cupo se conserva en _rescued_data; la fila sigue y se revisa el origen'
  FROM laboratorio.bronze.bd_ordenes_anterior
  UNION ALL
  SELECT 'DQ24', 'bronze', 'estandares', 'tipos', '_rescued_data vacío: cada valor cupo en el tipo de su columna', 'AVISO',
         count(*), count_if(_rescued_data IS NOT NULL),
         'El valor que no cupo se conserva en _rescued_data; la fila sigue y se revisa el origen'
  FROM laboratorio.bronze.estandares
  UNION ALL
  SELECT 'DQ25', 'bronze', 'constantes_duplicados', 'tipos', '_rescued_data vacío: cada valor cupo en el tipo de su columna', 'AVISO',
         count(*), count_if(_rescued_data IS NOT NULL),
         'El valor que no cupo se conserva en _rescued_data; la fila sigue y se revisa el origen'
  FROM laboratorio.bronze.constantes_duplicados
  UNION ALL
  SELECT 'DQ26', 'silver', 'determinaciones', 'tipos', 'El tenor informado convierte a número (RS05)', 'AVISO',
         count_if(tenor_au_gton IS NOT NULL OR tenor_invalido), count_if(tenor_invalido),
         'Marcada tenor_invalido: el tenor queda nulo, el texto original sigue en Bronze; va a cuarentena'
  FROM laboratorio.silver.determinaciones
  UNION ALL
  SELECT 'DQ27', 'silver', 'determinaciones', 'tipos', 'El método está en el catálogo (no SIN METODO, RS02)', 'AVISO',
         count(*), count_if(metodo = 'SIN METODO'),
         'Queda como SIN METODO y se conserva metodo_original; va a cuarentena'
  FROM laboratorio.silver.determinaciones
  UNION ALL
  SELECT 'DQ28', 'silver', 'determinaciones', 'tipos', 'El estado de la muestra está informado (no Sin estado, RS06)', 'AVISO',
         count(*), count_if(estado_muestra = 'Sin estado'),
         'Queda como Sin estado: no cuenta como reportada; va a cuarentena'
  FROM laboratorio.silver.determinaciones
  UNION ALL
  SELECT 'DQ29', 'silver', 'determinaciones', 'tipos', 'El tipo de control está clasificado (no Sin clasificar, RS04 y RS06)', 'AVISO',
         count(*), count_if(clase_control = 'Sin clasificar'),
         'Queda como Sin clasificar: no entra en los indicadores de control; va a cuarentena'
  FROM laboratorio.silver.determinaciones
)
SELECT e.ejecutado_en, r.regla_id, r.capa, r.tabla, r.tipo, r.descripcion, r.severidad,
       r.filas_evaluadas, r.filas_incumplen,
       coalesce(floor(10000 * try_divide(r.filas_evaluadas - r.filas_incumplen, r.filas_evaluadas)) / 100, 100) AS pct_cumple,
       r.accion, r.filas_incumplen = 0 AS cumple
FROM reglas AS r CROSS JOIN laboratorio.gold.calidad_ejecucion_actual AS e

-- COMMAND ----------

-- DQ30 a DQ33 · Coherencia Bronze → Silver y entre las tablas de Silver
INSERT INTO laboratorio.gold.calidad_resultados
WITH esperadas AS (  -- RS01: libro anterior antes del corte + libro activo completo
  SELECT (SELECT count(*) FROM laboratorio.bronze.bd_ordenes_anterior WHERE `Fecha` < '2026-06-30')
       + (SELECT count(*) FROM laboratorio.bronze.bd_ordenes_activo) AS filas
),
reglas AS (
  SELECT 'DQ30' AS regla_id, 'silver' AS capa, 'determinaciones' AS tabla, 'coherencia' AS tipo,
         'Bronze → Silver sin pérdida: filas = libro activo + libro anterior antes del corte' AS descripcion,
         'ERROR' AS severidad, e.filas AS filas_evaluadas,
         abs(e.filas - (SELECT count(*) FROM laboratorio.silver.determinaciones)) AS filas_incumplen,
         'Detiene el pipeline: Silver perdió o duplicó determinaciones' AS accion
  FROM esperadas AS e
  UNION ALL
  SELECT 'DQ31', 'silver', 'determinaciones', 'coherencia', 'Determinación desde el 2026-06-30 con remisión registrada en recepción', 'AVISO',
         count(*), count_if(r.remision_id IS NULL),
         'Se conserva; no se pueden calcular sus horas de respuesta; va a cuarentena'
  FROM laboratorio.silver.determinaciones AS d
  LEFT JOIN laboratorio.silver.remisiones AS r ON r.remision_id = d.remision_id
  WHERE d.fecha_hoja >= '2026-06-30' AND d.remision_id IS NOT NULL
  UNION ALL
  SELECT 'DQ32', 'silver', 'muestras_recibidas', 'coherencia', 'Muestra recibida con remisión registrada en recepción', 'AVISO',
         count(*), count_if(r.remision_id IS NULL),
         'La muestra se conserva pero no suma a ninguna remisión hasta corregir la recepción'
  FROM laboratorio.silver.muestras_recibidas AS m
  LEFT JOIN laboratorio.silver.remisiones AS r ON r.remision_id = m.remision_id
  UNION ALL
  SELECT 'DQ33', 'silver', 'remisiones', 'coherencia', 'Remisión recibida con al menos una muestra', 'AVISO',
         count(*), count_if(m.remision_id IS NULL),
         'La remisión se conserva y cuenta como recibida con 0 muestras'
  FROM laboratorio.silver.remisiones AS r
  LEFT JOIN (SELECT DISTINCT remision_id FROM laboratorio.silver.muestras_recibidas) AS m ON m.remision_id = r.remision_id
)
SELECT e.ejecutado_en, r.regla_id, r.capa, r.tabla, r.tipo, r.descripcion, r.severidad,
       r.filas_evaluadas, r.filas_incumplen,
       coalesce(floor(10000 * try_divide(r.filas_evaluadas - r.filas_incumplen, r.filas_evaluadas)) / 100, 100) AS pct_cumple,
       r.accion, r.filas_incumplen = 0 AS cumple
FROM reglas AS r CROSS JOIN laboratorio.gold.calidad_ejecucion_actual AS e

-- COMMAND ----------

-- DQ34 a DQ44 · Coherencia Silver → Gold e integridad referencial de los hechos (huérfanos)
INSERT INTO laboratorio.gold.calidad_resultados
WITH fd AS (SELECT * FROM laboratorio.gold.fact_determinacion),
     fr AS (SELECT * FROM laboratorio.gold.fact_remision),
reglas AS (
  SELECT 'DQ34' AS regla_id, 'gold' AS capa, 'fact_determinacion' AS tabla, 'coherencia' AS tipo,
         'Silver → Gold sin pérdida: filas de fact_determinacion = filas de silver.determinaciones' AS descripcion,
         'ERROR' AS severidad, (SELECT count(*) FROM laboratorio.silver.determinaciones) AS filas_evaluadas,
         abs((SELECT count(*) FROM laboratorio.silver.determinaciones) - (SELECT count(*) FROM fd)) AS filas_incumplen,
         'Detiene el pipeline: Gold perdió o duplicó determinaciones' AS accion
  UNION ALL
  SELECT 'DQ35', 'gold', 'fact_remision', 'coherencia', 'Silver → Gold sin pérdida: filas de fact_remision = remisiones del libro de recepción + remisiones de BD ordenes', 'ERROR',
         (SELECT count(*) FROM laboratorio.silver.remisiones) + (SELECT count(*) FROM laboratorio.silver.remisiones_bd_ordenes),
         abs((SELECT count(*) FROM laboratorio.silver.remisiones) + (SELECT count(*) FROM laboratorio.silver.remisiones_bd_ordenes) - (SELECT count(*) FROM fr)),
         'Detiene el pipeline: Gold perdió o duplicó remisiones'
  UNION ALL
  SELECT 'DQ36', 'gold', 'fact_determinacion', 'coherencia', 'fecha_hoja_sk existe en dim_fecha', 'ERROR',
         count(fd.fecha_hoja_sk), count_if(fd.fecha_hoja_sk IS NOT NULL AND d.fecha_sk IS NULL),
         'Detiene el pipeline: la fila huérfana desaparece al unir el hecho con la dimensión'
  FROM fd LEFT JOIN laboratorio.gold.dim_fecha AS d ON d.fecha_sk = fd.fecha_hoja_sk
  UNION ALL
  SELECT 'DQ37', 'gold', 'fact_determinacion', 'coherencia', 'fecha_reporte_sk existe en dim_fecha', 'ERROR',
         count(fd.fecha_reporte_sk), count_if(fd.fecha_reporte_sk IS NOT NULL AND d.fecha_sk IS NULL),
         'Detiene el pipeline: la fila huérfana desaparece al unir el hecho con la dimensión'
  FROM fd LEFT JOIN laboratorio.gold.dim_fecha AS d ON d.fecha_sk = fd.fecha_reporte_sk
  UNION ALL
  SELECT 'DQ38', 'gold', 'fact_determinacion', 'coherencia', 'cliente_sk existe en dim_cliente', 'ERROR',
         count(fd.cliente_sk), count_if(fd.cliente_sk IS NOT NULL AND d.cliente_sk IS NULL),
         'Detiene el pipeline: la fila huérfana desaparece al unir el hecho con la dimensión'
  FROM fd LEFT JOIN laboratorio.gold.dim_cliente AS d ON d.cliente_sk = fd.cliente_sk
  UNION ALL
  SELECT 'DQ39', 'gold', 'fact_determinacion', 'coherencia', 'metodo_sk existe en dim_metodo', 'ERROR',
         count(fd.metodo_sk), count_if(fd.metodo_sk IS NOT NULL AND d.metodo_sk IS NULL),
         'Detiene el pipeline: la fila huérfana desaparece al unir el hecho con la dimensión'
  FROM fd LEFT JOIN laboratorio.gold.dim_metodo AS d ON d.metodo_sk = fd.metodo_sk
  UNION ALL
  SELECT 'DQ40', 'gold', 'fact_determinacion', 'coherencia', 'control_sk existe en dim_control', 'ERROR',
         count(fd.control_sk), count_if(fd.control_sk IS NOT NULL AND d.control_sk IS NULL),
         'Detiene el pipeline: la fila huérfana desaparece al unir el hecho con la dimensión'
  FROM fd LEFT JOIN laboratorio.gold.dim_control AS d ON d.control_sk = fd.control_sk
  UNION ALL
  SELECT 'DQ41', 'gold', 'fact_determinacion', 'coherencia', 'estandar_sk existe en dim_estandar', 'ERROR',
         count(fd.estandar_sk), count_if(fd.estandar_sk IS NOT NULL AND d.estandar_sk IS NULL),
         'Detiene el pipeline: la fila huérfana desaparece al unir el hecho con la dimensión'
  FROM fd LEFT JOIN laboratorio.gold.dim_estandar AS d ON d.estandar_sk = fd.estandar_sk
  UNION ALL
  SELECT 'DQ42', 'gold', 'fact_remision', 'coherencia', 'fecha_recepcion_sk existe en dim_fecha', 'ERROR',
         count(fr.fecha_recepcion_sk), count_if(fr.fecha_recepcion_sk IS NOT NULL AND d.fecha_sk IS NULL),
         'Detiene el pipeline: la fila huérfana desaparece al unir el hecho con la dimensión'
  FROM fr LEFT JOIN laboratorio.gold.dim_fecha AS d ON d.fecha_sk = fr.fecha_recepcion_sk
  UNION ALL
  SELECT 'DQ43', 'gold', 'fact_remision', 'coherencia', 'cliente_sk existe en dim_cliente', 'ERROR',
         count(fr.cliente_sk), count_if(fr.cliente_sk IS NOT NULL AND d.cliente_sk IS NULL),
         'Detiene el pipeline: la fila huérfana desaparece al unir el hecho con la dimensión'
  FROM fr LEFT JOIN laboratorio.gold.dim_cliente AS d ON d.cliente_sk = fr.cliente_sk
  UNION ALL
  SELECT 'DQ44', 'gold', 'fact_determinacion', 'coherencia', 'Lectura de estándar (no EF-RET, RG10) con versión de dim_estandar vigente en su fecha', 'AVISO',
         count(*), count_if(fd.estandar_sk IS NULL),
         'Se conserva con control_evaluado = false (RG08): no entra en el % de controles; se revisa el catálogo de estándares'
  FROM fd
  JOIN laboratorio.gold.dim_control AS c ON c.control_sk = fd.control_sk
  JOIN laboratorio.gold.dim_metodo  AS m ON m.metodo_sk  = fd.metodo_sk
  WHERE c.clase_control = 'Estándar' AND m.metodo_codigo <> 'EF-RET'
)
SELECT e.ejecutado_en, r.regla_id, r.capa, r.tabla, r.tipo, r.descripcion, r.severidad,
       r.filas_evaluadas, r.filas_incumplen,
       coalesce(floor(10000 * try_divide(r.filas_evaluadas - r.filas_incumplen, r.filas_evaluadas)) / 100, 100) AS pct_cumple,
       r.accion, r.filas_incumplen = 0 AS cumple
FROM reglas AS r CROSS JOIN laboratorio.gold.calidad_ejecucion_actual AS e

-- COMMAND ----------

-- DQ45 a DQ47 · Rango en Silver: tenor y orden de las fechas
INSERT INTO laboratorio.gold.calidad_resultados
WITH reglas AS (
  SELECT 'DQ45' AS regla_id, 'silver' AS capa, 'determinaciones' AS tabla, 'rango' AS tipo,
         'El tenor no es negativo' AS descripcion, 'AVISO' AS severidad,
         count(tenor_au_gton) AS filas_evaluadas, count_if(tenor_au_gton < 0) AS filas_incumplen,
         'El valor se conserva; va a cuarentena para corregirlo en el origen' AS accion
  FROM laboratorio.silver.determinaciones
  UNION ALL
  SELECT 'DQ46', 'silver', 'determinaciones', 'rango', 'fecha_reporte no es anterior a fecha_hoja', 'AVISO',
         count_if(fecha_reporte IS NOT NULL AND fecha_hoja IS NOT NULL), count_if(fecha_reporte < fecha_hoja),
         'Las fechas se conservan; va a cuarentena para corregirlas en el origen'
  FROM laboratorio.silver.determinaciones
  UNION ALL
  SELECT 'DQ47', 'silver', 'determinaciones', 'rango', 'fecha_reporte no es anterior a la recepción de su remisión', 'AVISO',
         count_if(d.fecha_reporte IS NOT NULL AND r.fecha_recepcion IS NOT NULL), count_if(d.fecha_reporte < r.fecha_recepcion),
         'Las fechas se conservan; sus horas de respuesta salen negativas; va a cuarentena'
  FROM laboratorio.silver.determinaciones AS d
  LEFT JOIN laboratorio.silver.remisiones AS r ON r.remision_id = d.remision_id
)
SELECT e.ejecutado_en, r.regla_id, r.capa, r.tabla, r.tipo, r.descripcion, r.severidad,
       r.filas_evaluadas, r.filas_incumplen,
       coalesce(floor(10000 * try_divide(r.filas_evaluadas - r.filas_incumplen, r.filas_evaluadas)) / 100, 100) AS pct_cumple,
       r.accion, r.filas_incumplen = 0 AS cumple
FROM reglas AS r CROSS JOIN laboratorio.gold.calidad_ejecucion_actual AS e

-- COMMAND ----------

-- DQ48 a DQ50 · Rango en Gold: intervalos del SCD tipo 2 y horas de respuesta
INSERT INTO laboratorio.gold.calidad_resultados
WITH solapes AS (  -- una versión solapa si otra versión del mismo código comparte parte de su intervalo [valid_from, valid_to)
  SELECT a.estandar_sk, count(b.estandar_sk) > 0 AS solapa
  FROM laboratorio.gold.dim_estandar AS a
  LEFT JOIN laboratorio.gold.dim_estandar AS b
    ON b.codigo_std = a.codigo_std AND b.estandar_sk <> a.estandar_sk
   AND b.valid_from < a.valid_to AND a.valid_from < b.valid_to
  GROUP BY a.estandar_sk
),
reglas AS (
  SELECT 'DQ48' AS regla_id, 'gold' AS capa, 'dim_estandar' AS tabla, 'rango' AS tipo,
         'Cada versión empieza antes de terminar (valid_from < valid_to)' AS descripcion, 'ERROR' AS severidad,
         count(*) AS filas_evaluadas, count_if(NOT (valid_from < valid_to) OR valid_from IS NULL OR valid_to IS NULL) AS filas_incumplen,
         'Detiene el pipeline: la versión no se puede asignar a ninguna lectura' AS accion
  FROM laboratorio.gold.dim_estandar
  UNION ALL
  SELECT 'DQ49', 'gold', 'dim_estandar', 'rango', 'Las versiones de un mismo codigo_std no se solapan', 'ERROR',
         count(*), count_if(solapa),
         'Detiene el pipeline: una lectura caería en dos versiones a la vez'
  FROM solapes
  UNION ALL
  SELECT 'DQ50', 'gold', 'fact_determinacion', 'rango', 'horas_respuesta no es negativa (RG05 deja nula una diferencia negativa)', 'AVISO',
         count(horas_respuesta), count_if(horas_respuesta < 0),
         'Se conserva sin horas de respuesta; el origen está en las fechas y la fila está en cuarentena (DQ47)'
  FROM laboratorio.gold.fact_determinacion
)
SELECT e.ejecutado_en, r.regla_id, r.capa, r.tabla, r.tipo, r.descripcion, r.severidad,
       r.filas_evaluadas, r.filas_incumplen,
       coalesce(floor(10000 * try_divide(r.filas_evaluadas - r.filas_incumplen, r.filas_evaluadas)) / 100, 100) AS pct_cumple,
       r.accion, r.filas_incumplen = 0 AS cumple
FROM reglas AS r CROSS JOIN laboratorio.gold.calidad_ejecucion_actual AS e

-- COMMAND ----------

-- Cuarentena: determinaciones que incumplen alguna regla de registro, con sus motivos. Nada se borra: la fila sigue en Silver y en Gold
CREATE OR REPLACE VIEW laboratorio.silver.cuarentena_determinaciones
COMMENT 'Lista de trabajo para corregir en el origen: filas de silver.determinaciones que incumplen alguna regla DQ de registro'
AS
WITH evaluadas AS (
  SELECT d.*,
         concat_ws(' · ',  -- concat_ws omite los nulos: solo quedan los motivos que aplican
           CASE WHEN d.remision_id IS NULL THEN 'DQ04 sin remisión' END,
           CASE WHEN d.es_reportada AND d.fecha_reporte IS NULL THEN 'DQ05 reportada sin fecha de reporte' END,
           CASE WHEN d.es_reportada AND d.tenor_au_gton IS NULL THEN 'DQ06 reportada sin tenor' END,
           CASE WHEN d.sin_posicion THEN 'DQ07 sin posición' END,
           CASE WHEN d.clave_repetida THEN 'DQ10 clave hoja + posición repetida' END,
           CASE WHEN d.tenor_invalido THEN 'DQ26 tenor inválido' END,
           CASE WHEN d.metodo = 'SIN METODO' THEN 'DQ27 sin método' END,
           CASE WHEN d.estado_muestra = 'Sin estado' THEN 'DQ28 sin estado' END,
           CASE WHEN d.clase_control = 'Sin clasificar' THEN 'DQ29 control sin clasificar' END,
           CASE WHEN d.fecha_hoja >= '2026-06-30' AND d.remision_id IS NOT NULL AND r.remision_id IS NULL
                THEN 'DQ31 remisión no está en recepción' END,
           CASE WHEN d.tenor_au_gton < 0 THEN 'DQ45 tenor negativo' END,
           CASE WHEN d.fecha_reporte < d.fecha_hoja THEN 'DQ46 reporte antes de la hoja' END,
           CASE WHEN d.fecha_reporte < r.fecha_recepcion THEN 'DQ47 reporte antes de la recepción' END
         ) AS motivos
  FROM laboratorio.silver.determinaciones AS d
  LEFT JOIN laboratorio.silver.remisiones AS r ON r.remision_id = d.remision_id
)
SELECT * FROM evaluadas WHERE motivos <> ''

-- COMMAND ----------

-- Última ejecución de las validaciones (fuente del dashboard)
CREATE OR REPLACE VIEW laboratorio.gold.v_calidad_ultima
COMMENT 'Resultado de la última ejecución de las validaciones de calidad'
AS
SELECT * FROM laboratorio.gold.calidad_resultados
WHERE ejecutado_en = (SELECT max(ejecutado_en) FROM laboratorio.gold.calidad_resultados)

-- COMMAND ----------

-- Resultado de las validaciones de esta ejecución
SELECT regla_id, capa, tabla, tipo, severidad, filas_evaluadas, filas_incumplen, pct_cumple, cumple, accion
FROM laboratorio.gold.v_calidad_ultima
ORDER BY regla_id

-- COMMAND ----------

-- Filas en cuarentena por motivo (una fila puede tener varios motivos)
SELECT motivo, count(*) AS filas
FROM (SELECT explode(split(motivos, ' · ')) AS motivo FROM laboratorio.silver.cuarentena_determinaciones)
GROUP BY motivo
ORDER BY motivo

-- COMMAND ----------

-- Puerta de calidad: falla (y el job termina en FAILED) si alguna regla ERROR no cumple en la última ejecución
SELECT assert_true(count_if(severidad = 'ERROR' AND NOT cumple) = 0,
                   'Hay reglas de calidad de severidad ERROR que no cumplen: ver gold.v_calidad_ultima') AS puerta_calidad
FROM laboratorio.gold.v_calidad_ultima
