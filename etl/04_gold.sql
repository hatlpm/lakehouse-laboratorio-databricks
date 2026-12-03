-- Databricks notebook source
-- MAGIC %md
-- MAGIC # 04 · Gold: modelo dimensional, bitácora y vistas de métricas
-- MAGIC | | |
-- MAGIC |---|---|
-- MAGIC | Propósito | Dejar los datos de Silver en un modelo dimensional (constelación de hechos: dos hechos que comparten dimensiones) listo para el dashboard: dimensiones, dos tablas de hechos, una bitácora de ejecución y una vista por pregunta de negocio |
-- MAGIC | Entradas | `laboratorio.silver`: `determinaciones`, `remisiones`, `remisiones_bd_ordenes`, `muestras_recibidas`, `parametros` · `laboratorio.gold.dim_estandar` (notebook 03, SCD tipo 2) |
-- MAGIC | Salidas | `laboratorio.gold`: `dim_fecha`, `dim_cliente`, `dim_metodo`, `dim_control`, `fact_remision`, `fact_determinacion`, `bitacora_pipeline` y 6 vistas `v_pre*` |
-- MAGIC | Forma de carga | Carga completa (`CREATE OR REPLACE`). La bitácora es la excepción: agrega una fila por ejecución |
-- MAGIC | Reglas | RG04 cliente · RG05 horas de respuesta · RG06 en plazo · RG07 blanco · RG08 estándar · RG09 duplicado · RG10 retalla · RG11 semana de lunes a domingo · RG12 pendiente · RG13 fecha de una analizada · RG14 origen de la fecha de recepción |
-- MAGIC | Optimización | `fact_determinacion` con liquid clustering por (`fecha_reporte_sk`, `cliente_sk`), `OPTIMIZE` y estadísticas con `ANALYZE TABLE` |
-- MAGIC | Claves | Al final: PK y FK informativas de Unity Catalog (documentan el modelo; Databricks no las valida al escribir). `CREATE OR REPLACE` las borra, por eso se agregan en cada ejecución |
-- MAGIC | Fundamento | Guía, componentes 3 y 7 · sección 7.4 y 7.5 del diseño aprobado · modelo dimensional del curso (`dim_`/`fact_`) |

-- COMMAND ----------

-- Dimensión fecha · una fila por día de 2026 (RG11: la semana va de lunes a domingo, DA-31)
CREATE OR REPLACE TABLE laboratorio.gold.dim_fecha AS
WITH dias AS (
  SELECT explode(sequence(DATE '2026-01-01', DATE '2026-12-31', INTERVAL 1 DAY)) AS fecha
)
SELECT CAST(date_format(fecha, 'yyyyMMdd') AS INT)        AS fecha_sk,
       fecha,
       year(fecha)                                        AS anio,
       month(fecha)                                       AS mes,
       element_at(array('enero', 'febrero', 'marzo', 'abril', 'mayo', 'junio', 'julio', 'agosto',
                        'septiembre', 'octubre', 'noviembre', 'diciembre'), month(fecha)) AS nombre_mes,
       weekofyear(fecha)                                  AS semana_iso,
       CAST(date_trunc('WEEK', fecha) AS DATE)            AS inicio_semana,  -- lunes de la semana
       weekday(fecha) + 1                                 AS dia_semana,     -- 1 = lunes … 7 = domingo
       element_at(array('lunes', 'martes', 'miércoles', 'jueves', 'viernes', 'sábado', 'domingo'),
                  weekday(fecha) + 1)                     AS nombre_dia
FROM dias

-- COMMAND ----------

-- Dimensión cliente · solo los nombres que algún hecho usa (RG04), con nombre normalizado
-- Orden de confianza: libro de recepción, remisión reconstruida de BD ordenes (RS11) y, sin remisión, la fila.
-- Así una variante mal escrita en una fila no crea un cliente si su remisión ya tiene el nombre correcto.
-- La clave sale de row_number() por nombre: es estable entre ejecuciones mientras no entren clientes nuevos.
-- Un cliente nuevo puede correr las claves de los que van después; por eso los hechos se recargan completos.
CREATE OR REPLACE TABLE laboratorio.gold.dim_cliente AS
WITH nombres AS (
  SELECT cliente AS nombre FROM laboratorio.silver.remisiones
  UNION
  SELECT cliente FROM laboratorio.silver.remisiones_bd_ordenes
  UNION
  SELECT cliente_hoja FROM laboratorio.silver.determinaciones WHERE remision_id IS NULL
),
normalizados AS (
  SELECT DISTINCT regexp_replace(upper(trim(nombre)), ' +', ' ') AS cliente_nombre
  FROM nombres
  WHERE nullif(trim(nombre), '') IS NOT NULL
)
SELECT 0 AS cliente_sk, 'Sin cliente' AS cliente_nombre
UNION ALL
SELECT CAST(row_number() OVER (ORDER BY cliente_nombre) AS INT), cliente_nombre
FROM normalizados

-- COMMAND ----------

-- Dimensión método · catálogo fijo de los 4 métodos que deja Silver (RS02)
CREATE OR REPLACE TABLE laboratorio.gold.dim_metodo AS
SELECT CAST(metodo_sk AS INT) AS metodo_sk, metodo_codigo, metodo_descripcion
FROM VALUES
  (1, 'EF-GRV',     'Ensayo al fuego con final gravimétrico'),
  (2, 'EF-RET',     'Ensayo al fuego con retalla'),
  (3, 'EF-AA',      'Ensayo al fuego con absorción atómica'),
  (4, 'SIN METODO', 'Sin método registrado')
  AS t(metodo_sk, metodo_codigo, metodo_descripcion)

-- COMMAND ----------

-- Dimensión control · combinaciones distintas de tipo, clase y origen del control (RS03 y RS04)
CREATE OR REPLACE TABLE laboratorio.gold.dim_control AS
WITH controles AS (
  SELECT DISTINCT muestra_control, clase_control,
         coalesce(origen_control, 'no aplica') AS origen_control
  FROM laboratorio.silver.determinaciones
)
SELECT CAST(row_number() OVER (ORDER BY clase_control, origen_control, muestra_control) AS INT) AS control_sk,
       muestra_control, clase_control, origen_control
FROM controles

-- COMMAND ----------

-- Hechos de remisión · una fila por remisión recibida (RG12: pendiente es lo recibido sin reporte)
CREATE OR REPLACE TABLE laboratorio.gold.fact_remision AS
WITH remisiones AS (  -- RG14: la recepción sale del libro de recepción; si la remisión no está ahí, de BD ordenes (RS11)
  SELECT remision_id, fecha_recepcion, cliente, 'libro de recepción' AS origen_recepcion,
         CAST(NULL AS BIGINT) AS muestras_en_bd_ordenes
  FROM laboratorio.silver.remisiones
  UNION ALL
  SELECT remision_id, fecha_recepcion, cliente, 'BD ordenes', muestras_en_bd_ordenes
  FROM laboratorio.silver.remisiones_bd_ordenes
),
recibidas AS (  -- una remisión con muestras físicas y digitales queda como 'fisica' (max del texto)
  SELECT remision_id, count(*) AS muestras_recibidas, max(tipo_remision) AS tipo_remision
  FROM laboratorio.silver.muestras_recibidas
  GROUP BY remision_id
),
analisis AS (
  SELECT remision_id,
         count(*)                                            AS determinaciones,
         count_if(es_reportada)                              AS determinaciones_reportadas,
         min(CASE WHEN es_reportada THEN fecha_reporte END)  AS fecha_primer_reporte,
         max(CASE WHEN es_reportada THEN fecha_reporte END)  AS fecha_ultimo_reporte
  FROM laboratorio.silver.determinaciones
  WHERE remision_id IS NOT NULL
  GROUP BY remision_id
),
unido AS (  -- RG05: horas corridas sin redondeo; una diferencia negativa queda nula
  SELECT r.remision_id, r.fecha_recepcion, r.cliente, r.origen_recepcion,
         coalesce(m.tipo_remision, CASE WHEN r.origen_recepcion = 'BD ordenes' THEN 'sin libro de recepción'
                                        ELSE 'sin muestras' END) AS tipo_remision,
         coalesce(m.muestras_recibidas, r.muestras_en_bd_ordenes, 0) AS muestras_recibidas,
         coalesce(a.determinaciones, 0)                      AS determinaciones,
         coalesce(a.determinaciones_reportadas, 0)           AS determinaciones_reportadas,
         a.fecha_primer_reporte, a.fecha_ultimo_reporte,
         (unix_micros(a.fecha_primer_reporte) - unix_micros(r.fecha_recepcion)) / 3.6e9 AS horas_primera,
         (unix_micros(a.fecha_ultimo_reporte) - unix_micros(r.fecha_recepcion)) / 3.6e9 AS horas_completa
  FROM remisiones r
  LEFT JOIN recibidas m ON m.remision_id = r.remision_id
  LEFT JOIN analisis  a ON a.remision_id = r.remision_id
)
SELECT u.remision_id,
       CAST(date_format(u.fecha_recepcion, 'yyyyMMdd') AS INT) AS fecha_recepcion_sk,
       u.fecha_recepcion, u.origen_recepcion,
       coalesce(c.cliente_sk, 0)                               AS cliente_sk,
       u.tipo_remision, u.muestras_recibidas, u.determinaciones, u.determinaciones_reportadas,
       u.fecha_primer_reporte, u.fecha_ultimo_reporte,
       CASE WHEN u.horas_primera  >= 0 THEN u.horas_primera  END AS horas_primera_entrega,
       CASE WHEN u.horas_completa >= 0 THEN u.horas_completa END AS horas_entrega_completa,
       u.determinaciones_reportadas = 0                        AS esta_pendiente  -- RG12
FROM unido u
LEFT JOIN laboratorio.gold.dim_cliente c
  ON c.cliente_nombre = regexp_replace(upper(trim(u.cliente)), ' +', ' ')

-- COMMAND ----------

-- Hechos de determinación · una fila por determinación (RG04 a RG10), con liquid clustering
CREATE OR REPLACE TABLE laboratorio.gold.fact_determinacion
CLUSTER BY (fecha_reporte_sk, cliente_sk)
AS
WITH parametros AS (
  SELECT max(CASE WHEN parametro = 'limite_blanco_gton' THEN valor END) AS limite_blanco,
         max(CASE WHEN parametro = 'plazo_horas_ef_grv' THEN valor END) AS plazo_grv,
         max(CASE WHEN parametro = 'k_duplicados'       THEN valor END) AS k,
         max(CASE WHEN parametro = 'so_duplicados'      THEN valor END) AS so
  FROM laboratorio.silver.parametros
),
base AS (  -- RG04: cliente de la remisión (libro de recepción o BD ordenes); sin remisión, el de la fila; si no hay, 0
  SELECT d.*,
         coalesce(r.fecha_recepcion, rb.fecha_recepcion) AS fecha_recepcion,  -- RG14: libro de recepción o BD ordenes
         coalesce(cr.cliente_sk, crb.cliente_sk, ch.cliente_sk, 0) AS cliente_sk
  FROM laboratorio.silver.determinaciones d
  LEFT JOIN laboratorio.silver.remisiones r ON r.remision_id = d.remision_id
  LEFT JOIN laboratorio.silver.remisiones_bd_ordenes rb ON rb.remision_id = d.remision_id
  LEFT JOIN laboratorio.gold.dim_cliente cr
    ON cr.cliente_nombre = regexp_replace(upper(trim(r.cliente)), ' +', ' ')
  LEFT JOIN laboratorio.gold.dim_cliente crb
    ON crb.cliente_nombre = regexp_replace(upper(trim(rb.cliente)), ' +', ' ')
  LEFT JOIN laboratorio.gold.dim_cliente ch
    ON ch.cliente_nombre = regexp_replace(upper(trim(d.cliente_hoja)), ' +', ' ')
),
duplicados AS (  -- RG09: cada duplicado, numerado dentro de su hoja y del código de su original
  SELECT determinacion_id, hoja_trabajo_id, codigo_du AS clave, tenor_au_gton AS tenor_dup,
         row_number() OVER (PARTITION BY hoja_trabajo_id, codigo_du ORDER BY posicion_hornada, fila_origen) AS n
  FROM laboratorio.silver.determinaciones
  WHERE clase_control = 'Duplicado' AND codigo_du IS NOT NULL AND hoja_trabajo_id IS NOT NULL
),
originales AS (  -- RG09: cada original, numerado igual; la unión por n la deja 1 a 1
  SELECT hoja_trabajo_id, codigo_muestra AS clave, tenor_au_gton AS tenor_orig,
         row_number() OVER (PARTITION BY hoja_trabajo_id, codigo_muestra ORDER BY posicion_hornada, fila_origen) AS n
  FROM laboratorio.silver.determinaciones
  WHERE clase_control = 'Muestra' AND codigo_muestra IS NOT NULL AND hoja_trabajo_id IS NOT NULL
),
pares AS (
  SELECT d.determinacion_id, d.tenor_dup, o.tenor_orig
  FROM duplicados d
  JOIN originales o ON o.hoja_trabajo_id = d.hoja_trabajo_id AND o.clave = d.clave AND o.n = d.n
),
estandares AS (  -- RG08: la versión del estándar vigente en la fecha de la hoja (SCD tipo 2)
  SELECT b.determinacion_id, e.estandar_sk, e.valor_referencia, e.desviacion_estandar
  FROM base b
  JOIN laboratorio.gold.dim_estandar e
    ON upper(trim(b.codigo_muestra)) = e.codigo_std
   AND b.fecha_hoja >= e.valid_from AND b.fecha_hoja < e.valid_to
  WHERE b.clase_control = 'Estándar'
),
medido AS (  -- RG05: horas corridas entre recepción y reporte, sin redondeo, solo en filas reportadas
  SELECT b.*, s.estandar_sk, s.valor_referencia, s.desviacion_estandar, p.tenor_dup, p.tenor_orig,
         (p.tenor_dup + p.tenor_orig) / 2 AS promedio,
         CASE WHEN b.es_reportada AND b.fecha_recepcion IS NOT NULL AND b.fecha_reporte IS NOT NULL
              THEN (unix_micros(b.fecha_reporte) - unix_micros(b.fecha_recepcion)) / 3.6e9 END AS horas_brutas
  FROM base b
  LEFT JOIN estandares s ON s.determinacion_id = b.determinacion_id
  LEFT JOIN pares      p ON p.determinacion_id = b.determinacion_id
),
evaluado AS (
  SELECT m.*, prm.*,
         CASE WHEN m.horas_brutas >= 0 THEN m.horas_brutas END AS horas_respuesta,  -- RG05: negativa → nula
         CASE WHEN m.clase_control IN ('Muestra', 'Sin clasificar') THEN NULL
              WHEN m.metodo = 'EF-RET' AND m.clase_control IN ('Estándar', 'Duplicado') THEN false  -- RG10 (H-6)
              WHEN m.clase_control = 'Blanco'    THEN m.tenor_au_gton IS NOT NULL                    -- RG07
              WHEN m.clase_control = 'Estándar'  THEN m.estandar_sk IS NOT NULL
                                                      AND m.tenor_au_gton IS NOT NULL               -- RG08
              WHEN m.clase_control = 'Duplicado' THEN coalesce(m.tenor_dup IS NOT NULL
                                                      AND m.tenor_orig IS NOT NULL AND m.promedio > 0, false)  -- RG09
         END AS control_evaluado
  FROM medido m
  CROSS JOIN parametros prm
)
SELECT e.determinacion_id,
       CAST(date_format(e.fecha_hoja, 'yyyyMMdd') AS INT)    AS fecha_hoja_sk,
       CAST(date_format(e.fecha_reporte, 'yyyyMMdd') AS INT) AS fecha_reporte_sk,
       e.cliente_sk, dm.metodo_sk, dc.control_sk,
       e.estandar_sk, e.remision_id, e.hoja_trabajo_id, e.codigo_muestra, e.tipo_muestra,
       e.estado_muestra, e.es_reanalisis, e.es_reportada, e.fecha_recepcion, e.fecha_reporte, e.tenor_au_gton,
       e.horas_respuesta,
       CASE WHEN e.metodo = 'EF-GRV' AND e.horas_respuesta IS NOT NULL
            THEN e.horas_respuesta <= e.plazo_grv END        AS en_plazo,  -- RG06
       e.control_evaluado,
       CASE WHEN e.control_evaluado THEN
         CASE e.clase_control
           WHEN 'Blanco'    THEN e.tenor_au_gton < e.limite_blanco                                       -- RG07
           WHEN 'Estándar'  THEN abs(e.tenor_au_gton - e.valor_referencia) <= 3 * e.desviacion_estandar  -- RG08
           WHEN 'Duplicado' THEN abs(e.tenor_dup - e.tenor_orig) / (sqrt(2) * e.promedio)
                                 < 2 * e.so / e.promedio + 2 * e.k                                      -- RG09
         END END                                             AS control_cumple,
       CASE WHEN e.control_evaluado AND e.clase_control = 'Estándar'
            THEN try_divide(e.tenor_au_gton - e.valor_referencia, e.desviacion_estandar) END AS z_estandar,
       CASE WHEN e.control_evaluado AND e.clase_control = 'Duplicado'
            THEN abs(e.tenor_dup - e.tenor_orig) / (sqrt(2) * e.promedio) END AS rsd_par,
       CASE WHEN e.control_evaluado AND e.clase_control = 'Duplicado'
            THEN 2 * e.so / e.promedio + 2 * e.k END         AS precision_par
FROM evaluado e
JOIN laboratorio.gold.dim_metodo  dm ON dm.metodo_codigo = e.metodo
JOIN laboratorio.gold.dim_control dc ON dc.muestra_control = e.muestra_control
                                    AND dc.clase_control   = e.clase_control
                                    AND dc.origen_control  = coalesce(e.origen_control, 'no aplica')

-- COMMAND ----------

-- Optimización · compacta los archivos y los ordena por las columnas de clustering
OPTIMIZE laboratorio.gold.fact_determinacion

-- COMMAND ----------

-- Optimización · estadísticas de todas las columnas para el optimizador de consultas
ANALYZE TABLE laboratorio.gold.fact_determinacion COMPUTE STATISTICS FOR ALL COLUMNS

-- COMMAND ----------

-- Bitácora · tabla de registro; se crea una sola vez
CREATE TABLE IF NOT EXISTS laboratorio.gold.bitacora_pipeline (
  ejecutado_en             TIMESTAMP COMMENT 'Hora de Colombia en que terminó la carga de Gold',
  ultimo_reporte           TIMESTAMP COMMENT 'Máxima fecha_reporte de fact_determinacion (hora de Colombia)',
  horas_cierre_a_analitica DOUBLE    COMMENT 'Horas entre ultimo_reporte y ejecutado_en (PRE-8)',
  determinaciones          BIGINT    COMMENT 'Filas de fact_determinacion',
  remisiones               BIGINT    COMMENT 'Filas de fact_remision'
)
COMMENT 'Una fila por ejecución del pipeline (PRE-8)'

-- COMMAND ----------

-- Bitácora · agrega la fila de esta ejecución (las fechas del laboratorio están en hora de Colombia)
INSERT INTO laboratorio.gold.bitacora_pipeline
WITH ahora AS (
  SELECT from_utc_timestamp(current_timestamp(), 'America/Bogota') AS ejecutado_en
),
hechos AS (
  SELECT max(fecha_reporte) AS ultimo_reporte, count(*) AS determinaciones
  FROM laboratorio.gold.fact_determinacion
)
SELECT a.ejecutado_en, h.ultimo_reporte,
       (unix_micros(a.ejecutado_en) - unix_micros(h.ultimo_reporte)) / 3.6e9,
       h.determinaciones,
       (SELECT count(*) FROM laboratorio.gold.fact_remision)
FROM ahora a CROSS JOIN hechos h

-- COMMAND ----------

-- PRE-1 · Por día y cliente: recibidas (fecha de recepción) y analizadas (RG13: fecha de reporte)
-- Analizada = determinación con fecha de reporte que no es control interno. Reportada = es_reportada (RS08).
CREATE OR REPLACE VIEW laboratorio.gold.v_pre1_muestras_dia AS
WITH recibidas AS (
  SELECT CAST(fecha_recepcion AS DATE) AS fecha, cliente_sk,
         count(*) AS remisiones_recibidas, sum(muestras_recibidas) AS muestras_recibidas
  FROM laboratorio.gold.fact_remision
  GROUP BY ALL
),
analizadas AS (
  SELECT CAST(f.fecha_reporte AS DATE) AS fecha, f.cliente_sk,
         count(*) AS determinaciones_analizadas, count_if(f.es_reportada) AS determinaciones_reportadas
  FROM laboratorio.gold.fact_determinacion f
  JOIN laboratorio.gold.dim_control c ON c.control_sk = f.control_sk
  WHERE f.fecha_reporte IS NOT NULL
    AND NOT (c.origen_control = 'interno' AND c.clase_control IN ('Duplicado', 'Estándar', 'Blanco'))
  GROUP BY ALL
)
SELECT coalesce(r.fecha, a.fecha) AS fecha, cl.cliente_nombre,
       coalesce(r.remisiones_recibidas, 0)       AS remisiones_recibidas,
       coalesce(r.muestras_recibidas, 0)         AS muestras_recibidas,
       coalesce(a.determinaciones_analizadas, 0) AS determinaciones_analizadas,
       coalesce(a.determinaciones_reportadas, 0) AS determinaciones_reportadas
FROM recibidas r
FULL OUTER JOIN analizadas a ON a.fecha = r.fecha AND a.cliente_sk = r.cliente_sk
JOIN laboratorio.gold.dim_cliente cl ON cl.cliente_sk = coalesce(r.cliente_sk, a.cliente_sk)

-- COMMAND ----------

-- PRE-1 · Una fila por remisión pendiente (RG12), con su antigüedad en días a hoy (hora de Colombia)
CREATE OR REPLACE VIEW laboratorio.gold.v_pre1_pendientes AS
SELECT CAST(r.fecha_recepcion AS DATE) AS fecha,
       r.remision_id, c.cliente_nombre, r.fecha_recepcion, r.tipo_remision, r.muestras_recibidas,
       datediff(CAST(from_utc_timestamp(current_timestamp(), 'America/Bogota') AS DATE),
                CAST(r.fecha_recepcion AS DATE)) AS dias_antiguedad
FROM laboratorio.gold.fact_remision r
JOIN laboratorio.gold.dim_cliente c ON c.cliente_sk = r.cliente_sk
WHERE r.esta_pendiente

-- COMMAND ----------

-- PRE-2 · Por fecha de reporte, cliente y método: horas de respuesta (RG05) y plazo (RG06), en conteos sumables
CREATE OR REPLACE VIEW laboratorio.gold.v_pre2_tiempo_respuesta AS
SELECT CAST(f.fecha_reporte AS DATE)  AS fecha,
       c.cliente_nombre, m.metodo_codigo,
       count(f.horas_respuesta)       AS determinaciones_con_horas,
       sum(f.horas_respuesta)         AS suma_horas_respuesta,
       count(f.en_plazo)              AS determinaciones_evaluadas_plazo,
       count_if(f.en_plazo)           AS determinaciones_en_plazo
FROM laboratorio.gold.fact_determinacion f
JOIN laboratorio.gold.dim_cliente c ON c.cliente_sk = f.cliente_sk
JOIN laboratorio.gold.dim_metodo  m ON m.metodo_sk  = f.metodo_sk
WHERE f.horas_respuesta IS NOT NULL
GROUP BY ALL

-- COMMAND ----------

-- PRE-4 · Por fecha (de reporte; si no hay, de la hoja), cliente, tipo de muestra y método
CREATE OR REPLACE VIEW laboratorio.gold.v_pre4_analisis AS
SELECT coalesce(CAST(f.fecha_reporte AS DATE), fh.fecha) AS fecha,
       c.cliente_nombre, f.tipo_muestra, m.metodo_codigo, ct.clase_control,
       count(*)                     AS determinaciones,
       count_if(f.es_reportada)     AS reportadas,
       count_if(NOT f.es_reportada) AS sin_reporte
FROM laboratorio.gold.fact_determinacion f
JOIN laboratorio.gold.dim_cliente c  ON c.cliente_sk  = f.cliente_sk
JOIN laboratorio.gold.dim_metodo  m  ON m.metodo_sk   = f.metodo_sk
JOIN laboratorio.gold.dim_control ct ON ct.control_sk = f.control_sk
JOIN laboratorio.gold.dim_fecha   fh ON fh.fecha_sk   = f.fecha_hoja_sk
GROUP BY ALL

-- COMMAND ----------

-- PRE-8 · La bitácora, con la última ejecución marcada
CREATE OR REPLACE VIEW laboratorio.gold.v_pre8_actualidad AS
SELECT CAST(ejecutado_en AS DATE) AS fecha,
       ejecutado_en, ultimo_reporte, horas_cierre_a_analitica, determinaciones, remisiones,
       ejecutado_en = max(ejecutado_en) OVER () AS es_ultima_ejecucion
FROM laboratorio.gold.bitacora_pipeline

-- COMMAND ----------

-- PRE-10 · Por semana (RG11, lunes a domingo, según la fecha de la hoja), clase, origen y método del control
CREATE OR REPLACE VIEW laboratorio.gold.v_pre10_controles_semana AS
SELECT fh.inicio_semana AS fecha, fh.inicio_semana,
       c.clase_control, c.origen_control, m.metodo_codigo,
       count(*)                                     AS controles,
       count_if(f.control_evaluado)                 AS evaluados,
       count_if(f.control_cumple)                   AS cumplen,
       count_if(NOT coalesce(f.control_evaluado, false)) AS sin_evaluar
FROM laboratorio.gold.fact_determinacion f
JOIN laboratorio.gold.dim_control c  ON c.control_sk = f.control_sk
JOIN laboratorio.gold.dim_metodo  m  ON m.metodo_sk  = f.metodo_sk
JOIN laboratorio.gold.dim_fecha   fh ON fh.fecha_sk  = f.fecha_hoja_sk
WHERE c.clase_control IN ('Blanco', 'Estándar', 'Duplicado')
GROUP BY ALL

-- COMMAND ----------

-- Claves informativas · columnas de clave primaria sin nulos
ALTER TABLE laboratorio.gold.dim_fecha ALTER COLUMN fecha_sk SET NOT NULL

-- COMMAND ----------

-- Claves informativas · PK dim_fecha (CREATE OR REPLACE borra las restricciones; por eso se agregan de nuevo en cada ejecución)
ALTER TABLE laboratorio.gold.dim_fecha ADD CONSTRAINT pk_dim_fecha PRIMARY KEY (fecha_sk)

-- COMMAND ----------

-- Claves informativas · NOT NULL dim_cliente
ALTER TABLE laboratorio.gold.dim_cliente ALTER COLUMN cliente_sk SET NOT NULL

-- COMMAND ----------

-- Claves informativas · PK dim_cliente
ALTER TABLE laboratorio.gold.dim_cliente ADD CONSTRAINT pk_dim_cliente PRIMARY KEY (cliente_sk)

-- COMMAND ----------

-- Claves informativas · NOT NULL dim_metodo
ALTER TABLE laboratorio.gold.dim_metodo ALTER COLUMN metodo_sk SET NOT NULL

-- COMMAND ----------

-- Claves informativas · PK dim_metodo
ALTER TABLE laboratorio.gold.dim_metodo ADD CONSTRAINT pk_dim_metodo PRIMARY KEY (metodo_sk)

-- COMMAND ----------

-- Claves informativas · NOT NULL dim_control
ALTER TABLE laboratorio.gold.dim_control ALTER COLUMN control_sk SET NOT NULL

-- COMMAND ----------

-- Claves informativas · PK dim_control
ALTER TABLE laboratorio.gold.dim_control ADD CONSTRAINT pk_dim_control PRIMARY KEY (control_sk)

-- COMMAND ----------

-- Claves informativas · NOT NULL fact_remision
ALTER TABLE laboratorio.gold.fact_remision ALTER COLUMN remision_id SET NOT NULL

-- COMMAND ----------

-- Claves informativas · PK fact_remision
ALTER TABLE laboratorio.gold.fact_remision ADD CONSTRAINT pk_fact_remision PRIMARY KEY (remision_id)

-- COMMAND ----------

-- Claves informativas · NOT NULL fact_determinacion
ALTER TABLE laboratorio.gold.fact_determinacion ALTER COLUMN determinacion_id SET NOT NULL

-- COMMAND ----------

-- Claves informativas · PK fact_determinacion
ALTER TABLE laboratorio.gold.fact_determinacion ADD CONSTRAINT pk_fact_determinacion PRIMARY KEY (determinacion_id)

-- COMMAND ----------

-- Claves informativas · FK fact_remision → dim_fecha
ALTER TABLE laboratorio.gold.fact_remision ADD CONSTRAINT fk_fr_fecha_recepcion FOREIGN KEY (fecha_recepcion_sk) REFERENCES laboratorio.gold.dim_fecha (fecha_sk)

-- COMMAND ----------

-- Claves informativas · FK fact_remision → dim_cliente
ALTER TABLE laboratorio.gold.fact_remision ADD CONSTRAINT fk_fr_cliente FOREIGN KEY (cliente_sk) REFERENCES laboratorio.gold.dim_cliente (cliente_sk)

-- COMMAND ----------

-- Claves informativas · FK fact_determinacion → dim_fecha (hoja)
ALTER TABLE laboratorio.gold.fact_determinacion ADD CONSTRAINT fk_fd_fecha_hoja FOREIGN KEY (fecha_hoja_sk) REFERENCES laboratorio.gold.dim_fecha (fecha_sk)

-- COMMAND ----------

-- Claves informativas · FK fact_determinacion → dim_fecha (reporte)
ALTER TABLE laboratorio.gold.fact_determinacion ADD CONSTRAINT fk_fd_fecha_reporte FOREIGN KEY (fecha_reporte_sk) REFERENCES laboratorio.gold.dim_fecha (fecha_sk)

-- COMMAND ----------

-- Claves informativas · FK fact_determinacion → dim_cliente
ALTER TABLE laboratorio.gold.fact_determinacion ADD CONSTRAINT fk_fd_cliente FOREIGN KEY (cliente_sk) REFERENCES laboratorio.gold.dim_cliente (cliente_sk)

-- COMMAND ----------

-- Claves informativas · FK fact_determinacion → dim_metodo
ALTER TABLE laboratorio.gold.fact_determinacion ADD CONSTRAINT fk_fd_metodo FOREIGN KEY (metodo_sk) REFERENCES laboratorio.gold.dim_metodo (metodo_sk)

-- COMMAND ----------

-- Claves informativas · FK fact_determinacion → dim_control
ALTER TABLE laboratorio.gold.fact_determinacion ADD CONSTRAINT fk_fd_control FOREIGN KEY (control_sk) REFERENCES laboratorio.gold.dim_control (control_sk)
