-- Databricks notebook source
-- MAGIC %md
-- MAGIC # 03 · Gold: `dim_estandar` con SCD tipo 2
-- MAGIC | | |
-- MAGIC |---|---|
-- MAGIC | Propósito | Guardar el historial del catálogo de estándares (materiales de referencia) |
-- MAGIC | Entradas | `laboratorio.silver.estandares` |
-- MAGIC | Salidas | `laboratorio.gold.dim_estandar` |
-- MAGIC | Por qué SCD tipo 2 | El valor de referencia de un estándar puede cambiar cuando entra un lote nuevo. Una lectura se juzga contra el valor que estaba vigente cuando se hizo, no contra el de hoy |
-- MAGIC | Columnas de historial | `estandar_sk` (clave sustituta), `valid_from`, `valid_to` (`9999-12-31` = sin fecha de fin) e `is_current` |
-- MAGIC | Reglas | RG01 cerrar la versión que cambió · RG02 cerrar el estándar que ya no está en el origen · RG03 insertar la versión nueva |
-- MAGIC | Orden | Primero se cierra y después se inserta. Si se inserta primero, el cierre alcanza a la fila recién creada |
-- MAGIC | Zona horaria | `valid_from` y `valid_to` van en hora de Colombia, igual que las fechas que escribe el laboratorio. Así la vigencia y la fecha de una lectura se comparan en la misma hora |
-- MAGIC | Idempotencia | Si el origen no cambió, las tres celdas no modifican ninguna fila |
-- MAGIC | Fundamento | Guía, componente 4 · patrón de la semana 5 del curso (`MERGE` para cerrar + `INSERT` para la versión nueva) |

-- COMMAND ----------

-- Tabla de la dimensión: la clave sustituta la genera Delta (IDENTITY)
CREATE TABLE IF NOT EXISTS laboratorio.gold.dim_estandar (
  estandar_sk         BIGINT GENERATED ALWAYS AS IDENTITY COMMENT 'Clave sustituta: una por versión',
  codigo_std          STRING    COMMENT 'Clave de negocio: código del estándar',
  nombre_estandar     STRING,
  grupo               STRING,
  valor_referencia    DOUBLE    COMMENT 'g/t de Au. Atributo historizado',
  desviacion_estandar DOUBLE    COMMENT 'Atributo historizado',
  valid_from          TIMESTAMP COMMENT 'Desde cuándo vale esta versión',
  valid_to            TIMESTAMP COMMENT '9999-12-31 = versión vigente',
  is_current          BOOLEAN   COMMENT 'TRUE = versión vigente'
)
COMMENT 'Catálogo de estándares con historial SCD tipo 2'

-- COMMAND ----------

-- RG01 y RG02 · Cerrar la versión vigente cuando el origen trae otro valor, o cuando el estándar ya no está en el origen
MERGE INTO laboratorio.gold.dim_estandar AS destino
USING laboratorio.silver.estandares AS origen
  ON destino.codigo_std = origen.codigo_std
WHEN MATCHED AND destino.is_current
             AND (   NOT (destino.valor_referencia    <=> origen.valor_referencia)
                  OR NOT (destino.desviacion_estandar <=> origen.desviacion_estandar)) THEN
  UPDATE SET valid_to = from_utc_timestamp(current_timestamp(), 'America/Bogota'), is_current = FALSE
WHEN NOT MATCHED BY SOURCE AND destino.is_current THEN
  UPDATE SET valid_to = from_utc_timestamp(current_timestamp(), 'America/Bogota'), is_current = FALSE

-- COMMAND ----------

-- RG03 · Insertar la versión nueva de cada estándar que quedó sin versión vigente
-- La primera versión de un código vale desde 1900-01-01: así cubre las lecturas anteriores a la primera carga.
INSERT INTO laboratorio.gold.dim_estandar
  (codigo_std, nombre_estandar, grupo, valor_referencia, desviacion_estandar, valid_from, valid_to, is_current)
WITH vigentes AS (
  SELECT codigo_std FROM laboratorio.gold.dim_estandar WHERE is_current
),
con_historia AS (
  SELECT DISTINCT codigo_std FROM laboratorio.gold.dim_estandar
)
SELECT origen.codigo_std,
       origen.nombre_estandar,
       origen.grupo,
       origen.valor_referencia,
       origen.desviacion_estandar,
       CASE WHEN con_historia.codigo_std IS NULL THEN TIMESTAMP '1900-01-01' ELSE from_utc_timestamp(current_timestamp(), 'America/Bogota') END,
       TIMESTAMP '9999-12-31',
       TRUE
FROM laboratorio.silver.estandares AS origen
LEFT JOIN vigentes     ON vigentes.codigo_std     = origen.codigo_std
LEFT JOIN con_historia ON con_historia.codigo_std = origen.codigo_std
WHERE vigentes.codigo_std IS NULL
