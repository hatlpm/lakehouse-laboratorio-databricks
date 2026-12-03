-- Databricks notebook source
-- MAGIC %md
-- MAGIC # 02 · Silver: limpieza y conformación
-- MAGIC | | |
-- MAGIC |---|---|
-- MAGIC | Propósito | Pasar de las hojas de Excel (bronze) a tablas limpias, tipadas y con nombres de negocio, sin borrar registros |
-- MAGIC | Entradas | `laboratorio.bronze`: `bd_ordenes_anterior`, `bd_ordenes_activo`, `remisiones`, `muestras_fisicas`, `muestras_digitales`, `estandares`, `constantes_duplicados` |
-- MAGIC | Salidas | 6 tablas en `laboratorio.silver`: `determinaciones`, `remisiones`, `muestras_recibidas`, `estandares`, `parametros`, `remisiones_bd_ordenes` |
-- MAGIC | Forma de carga | Carga completa (`CREATE OR REPLACE`). Ejecutar dos veces da el mismo resultado (idempotencia) |
-- MAGIC | Reglas | RS01 unión sin solape · RS02 método · RS03 tipo de control · RS04 clase y origen del control · RS05 tenor · RS06 vacíos · RS07 remisión y reanálisis · RS08 reportada · RS09 relleno de remisión · RS10 marcas de posición · RS11 recepción de las remisiones que no están en el libro de recepción · RS12 fracción de retalla registrada como EF-GRV |
-- MAGIC | Principio | Ningún registro se borra (L31): limpiar es transformar y marcar. RS01 es la eliminación de duplicados de la guía |
-- MAGIC | Metadata | Cada tabla conserva `_ingestion_timestamp` (bronze) y agrega `_silver_timestamp` |
-- MAGIC | Fundamento | Guía, componente 2 · sección 7.2 a 7.4 del diseño aprobado |

-- COMMAND ----------

-- Resultados · una fila por determinación (RS01 a RS08 y RS10)
CREATE OR REPLACE TABLE laboratorio.silver.determinaciones AS
WITH libros_unidos AS (  -- RS01: libro anterior solo antes del corte + libro activo completo
  SELECT 'ANT' AS libro_origen, _source_row AS fila_origen, `Fecha` AS fecha, `IDREM` AS idrem,
         `Nombre Cliente` AS cliente, `Codigo Muestra` AS codigo_muestra, `Metodo` AS metodo,
         `ID Hoja Trabajo` AS hoja, `Posicion Hornada` AS posicion, `Estado Muestra` AS estado,
         `Tenor Au (g/ton)` AS tenor, `Fecha reporte` AS fecha_reporte, `Tipo muestra` AS tipo_muestra,
         `Muestra control` AS control, `Codigo DU` AS codigo_du, _ingestion_timestamp
  FROM laboratorio.bronze.bd_ordenes_anterior
  WHERE `Fecha` < '2026-06-30'
  UNION ALL
  SELECT 'ACT', _source_row, `Fecha`, `IDREM`, `Nombre Cliente`, `Codigo Muestra`, `Metodo`,
         `ID Hoja Trabajo`, `Posicion Hornada`, `Estado Muestra`, `Tenor Au (g/ton)`, `Fecha reporte`,
         `Tipo muestra`, `Muestra control`, `Codigo DU`, _ingestion_timestamp
  FROM laboratorio.bronze.bd_ordenes_activo
),
normalizado AS (
  SELECT
    concat(libro_origen, '-', fila_origen)                              AS determinacion_id,
    libro_origen,
    fila_origen,
    CAST(fecha AS TIMESTAMP)                                            AS fecha_hoja,
    nullif(trim(idrem), '')                                             AS remision_id_original,
    -- RS07: la remisión es la base AAA-999999; lo que sigue (R, -R, REP) es el sufijo de reanálisis
    nullif(upper(regexp_extract(trim(idrem), '^([A-Za-z]{3}-[0-9]{6})', 1)), '') AS remision_id,
    coalesce(trim(idrem) RLIKE '^[A-Za-z]{3}-[0-9]{6}[ -]*[A-Za-z]+$', false)    AS es_reanalisis,
    nullif(trim(cliente), '')                                           AS cliente_hoja,
    nullif(trim(codigo_muestra), '')                                    AS codigo_muestra,
    metodo                                                              AS metodo_original,
    -- RS02: EF-AAS es el mismo método que EF-AA; vacío queda como SIN METODO
    -- RS12: una fracción de retalla (+150 o -150 en el código de muestra) es EF-RET aunque esté registrada como EF-GRV
    CASE WHEN nullif(trim(metodo), '') IS NULL THEN 'SIN METODO'
         WHEN upper(trim(metodo)) = 'EF-AAS' THEN 'EF-AA'
         WHEN upper(trim(metodo)) = 'EF-GRV' AND codigo_muestra RLIKE '([+] ?150|(^|[ (])- ?150)([^0-9]|$)' THEN 'EF-RET'
         ELSE upper(trim(metodo)) END                                   AS metodo,
    coalesce(upper(trim(metodo)) = 'EF-GRV' AND codigo_muestra RLIKE '([+] ?150|(^|[ (])- ?150)([^0-9]|$)', false) AS metodo_corregido,
    nullif(trim(hoja), '')                                              AS hoja_trabajo_id,
    CAST(posicion AS INT)                                               AS posicion_hornada,
    coalesce(nullif(trim(estado), ''), 'Sin estado')                    AS estado_muestra,  -- RS06
    -- RS05: el tenor llega como texto; acepta coma decimal; lo que no convierte queda nulo
    try_cast(replace(nullif(trim(tenor), ''), ',', '.') AS DOUBLE)      AS tenor_au_gton,
    nullif(trim(tenor), '') IS NOT NULL
      AND try_cast(replace(trim(tenor), ',', '.') AS DOUBLE) IS NULL    AS tenor_invalido,
    CAST(fecha_reporte AS TIMESTAMP)                                    AS fecha_reporte,
    nullif(trim(tipo_muestra), '')                                      AS tipo_muestra,
    -- RS03: trim, un solo espacio y sufijo interno/externo en minúscula · RS06: vacío pasa a Sin clasificar
    coalesce(regexp_replace(regexp_replace(
               nullif(regexp_replace(trim(control), ' +', ' '), ''),
               '(?i) externo$', ' externo'), '(?i) interno$', ' interno'),
             'Sin clasificar')                                          AS muestra_control,
    nullif(trim(codigo_du), '')                                         AS codigo_du,
    _ingestion_timestamp
  FROM libros_unidos
),
clasificado AS (  -- RS04: clase y origen del control a partir de muestra_control normalizado
  SELECT *,
    CASE WHEN upper(muestra_control) LIKE 'MUESTRA ORG%' THEN 'Muestra'
         WHEN upper(muestra_control) RLIKE 'DUF|DUG'      THEN 'Duplicado'
         WHEN upper(muestra_control) LIKE 'STD%'          THEN 'Estándar'
         WHEN upper(muestra_control) LIKE 'BK%'           THEN 'Blanco'
         ELSE 'Sin clasificar' END                                      AS clase_control,
    CASE WHEN muestra_control RLIKE '(?i) (interno|int)$'      THEN 'interno'
         WHEN muestra_control RLIKE '(?i) (externo|ext|exte)$' THEN 'externo' END AS origen_control
  FROM normalizado
),
marcado AS (
  SELECT *,
    clase_control IN ('Duplicado', 'Estándar', 'Blanco')
      AND coalesce(origen_control = 'interno', false)                   AS es_control_interno,
    posicion_hornada IS NULL                                            AS sin_posicion,      -- RS10
    -- RS10: misma hoja de trabajo y misma posición en más de una fila (se marca, no se borra)
    CASE WHEN hoja_trabajo_id IS NOT NULL AND posicion_hornada IS NOT NULL
         THEN count(*) OVER (PARTITION BY hoja_trabajo_id, posicion_hornada) > 1
         ELSE false END                                                 AS clave_repetida
  FROM clasificado
)
SELECT determinacion_id, libro_origen, fila_origen, fecha_hoja, remision_id_original, remision_id,
       es_reanalisis, cliente_hoja, codigo_muestra, metodo_original, metodo, metodo_corregido, hoja_trabajo_id,
       posicion_hornada, estado_muestra, tenor_au_gton, tenor_invalido, fecha_reporte, tipo_muestra,
       muestra_control, clase_control, origen_control, es_control_interno, codigo_du,
       -- RS08: reportada = Cumple o Repeticion y no es control interno (DA-24)
       estado_muestra IN ('Cumple', 'Repeticion') AND NOT es_control_interno AS es_reportada,
       sin_posicion, clave_repetida, _ingestion_timestamp,
       current_timestamp() AS _silver_timestamp
FROM marcado

-- COMMAND ----------

-- Recepción · una fila por remisión
CREATE OR REPLACE TABLE laboratorio.silver.remisiones AS
SELECT upper(trim(remission_id))            AS remision_id,
       CAST(reception_date AS TIMESTAMP)    AS fecha_recepcion,
       nullif(trim(client), '')             AS cliente,
       nullif(trim(humidity_types), '')     AS tipos_humedad,
       _ingestion_timestamp,
       current_timestamp()                  AS _silver_timestamp
FROM laboratorio.bronze.remisiones

-- COMMAND ----------

-- Recepción · una fila por muestra recibida, físicas y digitales (RS09)
CREATE OR REPLACE TABLE laboratorio.silver.muestras_recibidas AS
WITH fisicas AS (  -- RS09: la remisión viene solo en la primera fila; se rellena hacia abajo
  SELECT last_value(nullif(upper(trim(remission_id)), ''), true)
           OVER (ORDER BY _source_row ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS remision_id,
         nullif(trim(sample_name), '') AS nombre_muestra, 'fisica' AS tipo_remision,
         nullif(trim(tipo), '') AS tipo, nullif(trim(origin), '') AS origen,
         coalesce(lower(trim(ef_ret)) IN ('sí', 'si'), false) AS pide_retalla,
         nullif(trim(qc_type), '') AS qc_type, _source_row AS fila_origen, _ingestion_timestamp
  FROM laboratorio.bronze.muestras_fisicas
),
digitales AS (
  SELECT nullif(upper(trim(remission_id)), ''), nullif(trim(sample_name), ''), 'digital',
         nullif(trim(tipo), ''), nullif(trim(origin), ''), CAST(NULL AS BOOLEAN),
         CAST(NULL AS STRING), _source_row, _ingestion_timestamp
  FROM laboratorio.bronze.muestras_digitales
)
SELECT *, current_timestamp() AS _silver_timestamp
FROM (SELECT * FROM fisicas UNION ALL SELECT * FROM digitales)
WHERE nombre_muestra IS NOT NULL  -- solo se descartan filas totalmente vacías (sin muestra)

-- COMMAND ----------

-- Catálogo · una fila por estándar (material de referencia)
CREATE OR REPLACE TABLE laboratorio.silver.estandares AS
SELECT upper(trim(`Codigo STD`))                  AS codigo_std,
       nullif(trim(`Nombre del estandar`), '')    AS nombre_estandar,
       CAST(`Valor Referencia (g/ton)` AS DOUBLE) AS valor_referencia,
       CAST(`Desviacion estandar` AS DOUBLE)      AS desviacion_estandar,
       CAST(`Fecha uso` AS TIMESTAMP)             AS fecha_uso,
       CAST(`Fecha de agotamiento` AS TIMESTAMP)  AS fecha_agotamiento,
       nullif(trim(`Grupo`), '')                  AS grupo,
       _ingestion_timestamp,
       current_timestamp()                        AS _silver_timestamp
FROM laboratorio.bronze.estandares

-- COMMAND ----------

-- Parámetros del negocio · una fila por parámetro (sección 7.4); k y So se leen del libro, no se escriben aquí
CREATE OR REPLACE TABLE laboratorio.silver.parametros AS
WITH constantes AS (
  SELECT lower(trim(CAST(_c0 AS STRING))) AS etiqueta, CAST(_c1 AS DOUBLE) AS valor, _ingestion_timestamp
  FROM laboratorio.bronze.constantes_duplicados
),
filas AS (
SELECT 'limite_blanco_gton' AS parametro, CAST(0.3 AS DOUBLE) AS valor,
       'Un blanco cumple si su tenor (g/ton) es menor que este límite' AS descripcion,
       'Responsable del laboratorio, 2026-12-03' AS fuente, CAST(NULL AS TIMESTAMP) AS _ingestion_timestamp
UNION ALL
SELECT 'plazo_horas_ef_grv', CAST(30 AS DOUBLE), 'Plazo de entrega en horas del método EF-GRV',
       'DA-25 de la especificación (valor de partida)', CAST(NULL AS TIMESTAMP)
UNION ALL
SELECT 'k_duplicados', valor, 'Constante k de Thompson-Howarth: precision = 2·So/promedio + 2·k',
       'Libro de duplicados, hoja DU Internos, celda P2', _ingestion_timestamp
FROM constantes WHERE etiqueta = 'k'
UNION ALL
SELECT 'so_duplicados', valor, 'Constante So de Thompson-Howarth: precision = 2·So/promedio + 2·k',
       'Libro de duplicados, hoja DU Internos, celda P3', _ingestion_timestamp
FROM constantes WHERE etiqueta = 'so'
)
SELECT *, current_timestamp() AS _silver_timestamp
FROM filas

-- COMMAND ----------

-- RS11 · Remisiones que no están en el libro de recepción (el libro existe desde el 2026-06-30)
-- Su momento de recepción sale de la columna `Fecha` de BD ordenes (aquí `fecha_hoja`): es la fecha y hora
-- en que la remisión se registró. Donde existen las dos fuentes coinciden (mediana de la diferencia: 0 horas).
CREATE OR REPLACE TABLE laboratorio.silver.remisiones_bd_ordenes AS
SELECT d.remision_id,
       min(d.fecha_hoja)                                   AS fecha_recepcion,
       mode(d.cliente_hoja)                                AS cliente,  -- el nombre más frecuente en sus filas
       count(DISTINCT CASE WHEN d.clase_control = 'Muestra' THEN d.codigo_muestra END) AS muestras_en_bd_ordenes,
       count(*)                                            AS determinaciones,
       current_timestamp()                                 AS _silver_timestamp
FROM laboratorio.silver.determinaciones AS d
LEFT ANTI JOIN laboratorio.silver.remisiones AS r ON r.remision_id = d.remision_id
WHERE d.remision_id IS NOT NULL AND d.fecha_hoja IS NOT NULL
GROUP BY d.remision_id
