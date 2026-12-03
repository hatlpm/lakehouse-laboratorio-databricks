-- Databricks notebook source
-- MAGIC %md
-- MAGIC # Demostración · un cambio en `dim_estandar` (SCD tipo 2)
-- MAGIC | | |
-- MAGIC |---|---|
-- MAGIC | Propósito | Demostrar que un cambio conserva la versión anterior |
-- MAGIC | Cómo | Con un estándar inventado, `STD-DEMO`. Ningún estándar real se toca y ninguna lectura real lo usa |
-- MAGIC | Pasos | 1 alta · 2 cambio de valor (llega un lote nuevo) · 3 ver el historial · 4 uso en el tiempo · 5 limpieza |
-- MAGIC | Importante | Después de los pasos 1, 2 y 5 se ejecuta el notebook `etl/03_dim_estandar_scd2`, que es el mismo código del pipeline |
-- MAGIC | Fundamento | Guía, componente 4: "Demostrar un cambio y cómo se conserva la versión anterior" |

-- COMMAND ----------

-- Paso 1 · Alta: entra al catálogo un estándar inventado
INSERT INTO laboratorio.silver.estandares (codigo_std, nombre_estandar, grupo, valor_referencia, desviacion_estandar)
VALUES ('STD-DEMO', 'Estándar de demostración (valores inventados)', 'DEMO', 1.00, 0.05)

-- COMMAND ----------

-- MAGIC %run ../etl/03_dim_estandar_scd2

-- COMMAND ----------

-- Paso 2 · Cambio: llega un lote nuevo y su valor de referencia pasa de 1,00 a 1,08
UPDATE laboratorio.silver.estandares
SET valor_referencia = 1.08
WHERE codigo_std = 'STD-DEMO'

-- COMMAND ----------

-- MAGIC %run ../etl/03_dim_estandar_scd2

-- COMMAND ----------

-- Paso 3 · Historial: dos versiones; la anterior quedó cerrada y la nueva es la vigente
SELECT estandar_sk, codigo_std, valor_referencia, desviacion_estandar, valid_from, valid_to, is_current
FROM laboratorio.gold.dim_estandar
WHERE codigo_std = 'STD-DEMO'
ORDER BY valid_from

-- COMMAND ----------

-- Paso 4 · Uso en el tiempo: una lectura se juzga con la versión vigente en su fecha
WITH lecturas AS (
  SELECT 'lectura de ayer' AS lectura, from_utc_timestamp(current_timestamp(), 'America/Bogota') - INTERVAL 1 DAY AS fecha_lectura
  UNION ALL
  SELECT 'lectura de ahora', from_utc_timestamp(current_timestamp(), 'America/Bogota')
)
SELECT lecturas.lectura, dim.estandar_sk, dim.valor_referencia AS valor_con_que_se_juzga
FROM lecturas
JOIN laboratorio.gold.dim_estandar AS dim
  ON dim.codigo_std = 'STD-DEMO'
 AND lecturas.fecha_lectura >= dim.valid_from
 AND lecturas.fecha_lectura <  dim.valid_to
ORDER BY lecturas.fecha_lectura

-- COMMAND ----------

-- Paso 5 · Limpieza: el estándar inventado sale del origen; el pipeline cierra su versión vigente (RG02)
DELETE FROM laboratorio.silver.estandares
WHERE codigo_std = 'STD-DEMO'

-- COMMAND ----------

-- MAGIC %run ../etl/03_dim_estandar_scd2

-- COMMAND ----------

-- Resultado final · el historial se conserva: dos versiones cerradas y ninguna vigente
SELECT estandar_sk, codigo_std, valor_referencia, valid_from, valid_to, is_current
FROM laboratorio.gold.dim_estandar
WHERE codigo_std = 'STD-DEMO'
ORDER BY valid_from
