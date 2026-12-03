-- Databricks notebook source
-- MAGIC %md
-- MAGIC # 01 · Bronze: ingesta
-- MAGIC | | |
-- MAGIC |---|---|
-- MAGIC | Propósito | Guardar cada hoja de Excel como tabla Delta, con su estructura original |
-- MAGIC | Entradas | Volume `laboratorio.bronze.landing`: 5 libros de Excel (`.xlsx` y `.xlsm`) |
-- MAGIC | Salidas | 7 tablas en `laboratorio.bronze` |
-- MAGIC | Forma de carga | Carga completa (`CREATE OR REPLACE`): cada libro es una foto entera del origen. Ejecutar dos veces da el mismo resultado (idempotencia) |
-- MAGIC | Reglas | Ninguna. Bronze no corrige. Los nombres de columna quedan como en Excel (`columnMapping`). Lo que no encaja en el tipo de su columna queda en `_rescued_data` |
-- MAGIC | Metadata de ingesta | `_source_row` (orden de la fila en la hoja), `_source_file`, `_source_sheet`, `_source_modified`, `_ingestion_timestamp` |
-- MAGIC | Fundamento | Guía, componente 1 · fichas DAT-2, DAT-3, DAT-4 y DAT-13 de la especificación |

-- COMMAND ----------

-- Recepción · una fila por remisión (DAT-2, hoja Remisiones)
CREATE OR REPLACE TABLE laboratorio.bronze.remisiones
TBLPROPERTIES ('delta.columnMapping.mode' = 'name') AS
SELECT *,
       monotonically_increasing_id()    AS _source_row,
       _metadata.file_path              AS _source_file,
       'Remisiones'                     AS _source_sheet,
       _metadata.file_modification_time AS _source_modified,
       current_timestamp()              AS _ingestion_timestamp
FROM read_files('/Volumes/laboratorio/bronze/landing/captura_remisiones.xlsx',
                format => 'excel', headerRows => 1, dataAddress => 'Remisiones')

-- COMMAND ----------

-- Recepción · una fila por muestra de remisión física (DAT-2, hoja Muestras)
CREATE OR REPLACE TABLE laboratorio.bronze.muestras_fisicas
TBLPROPERTIES ('delta.columnMapping.mode' = 'name') AS
SELECT *,
       monotonically_increasing_id()    AS _source_row,
       _metadata.file_path              AS _source_file,
       'Muestras'                       AS _source_sheet,
       _metadata.file_modification_time AS _source_modified,
       current_timestamp()              AS _ingestion_timestamp
FROM read_files('/Volumes/laboratorio/bronze/landing/captura_remisiones.xlsx',
                format => 'excel', headerRows => 1, dataAddress => 'Muestras')

-- COMMAND ----------

-- Recepción · una fila por muestra de remisión digital (hoja Muestras_digital)
-- Límite declarado: esta hoja es una copia que un script hace de los libros del cliente (DAT-1).
CREATE OR REPLACE TABLE laboratorio.bronze.muestras_digitales
TBLPROPERTIES ('delta.columnMapping.mode' = 'name') AS
SELECT *,
       monotonically_increasing_id()    AS _source_row,
       _metadata.file_path              AS _source_file,
       'Muestras_digital'               AS _source_sheet,
       _metadata.file_modification_time AS _source_modified,
       current_timestamp()              AS _ingestion_timestamp
FROM read_files('/Volumes/laboratorio/bronze/landing/captura_remisiones.xlsx',
                format => 'excel', headerRows => 1, dataAddress => 'Muestras_digital')

-- COMMAND ----------

-- Resultados · una fila por determinación, libro activo (DAT-3, Hoja1)
CREATE OR REPLACE TABLE laboratorio.bronze.bd_ordenes_activo
TBLPROPERTIES ('delta.columnMapping.mode' = 'name') AS
SELECT *,
       monotonically_increasing_id()    AS _source_row,
       _metadata.file_path              AS _source_file,
       'Hoja1'                          AS _source_sheet,
       _metadata.file_modification_time AS _source_modified,
       current_timestamp()              AS _ingestion_timestamp
FROM read_files('/Volumes/laboratorio/bronze/landing/bd_ordenes_activo.xlsm',
                format => 'excel', headerRows => 1, dataAddress => 'Hoja1')

-- COMMAND ----------

-- Resultados · una fila por determinación, libro anterior (DAT-4, Hoja1)
CREATE OR REPLACE TABLE laboratorio.bronze.bd_ordenes_anterior
TBLPROPERTIES ('delta.columnMapping.mode' = 'name') AS
SELECT *,
       monotonically_increasing_id()    AS _source_row,
       _metadata.file_path              AS _source_file,
       'Hoja1'                          AS _source_sheet,
       _metadata.file_modification_time AS _source_modified,
       current_timestamp()              AS _ingestion_timestamp
FROM read_files('/Volumes/laboratorio/bronze/landing/bd_ordenes_anterior.xlsm',
                format => 'excel', headerRows => 1, dataAddress => 'Hoja1')

-- COMMAND ----------

-- Catálogo de estándares · una fila por material de referencia (DAT-13, hoja INV_STD, rango A2:M24)
CREATE OR REPLACE TABLE laboratorio.bronze.estandares
TBLPROPERTIES ('delta.columnMapping.mode' = 'name') AS
SELECT *,
       monotonically_increasing_id()    AS _source_row,
       _metadata.file_path              AS _source_file,
       'INV_STD'                        AS _source_sheet,
       _metadata.file_modification_time AS _source_modified,
       current_timestamp()              AS _ingestion_timestamp
FROM read_files('/Volumes/laboratorio/bronze/landing/grafico_control_2026.xlsx',
                format => 'excel', headerRows => 1, dataAddress => 'INV_STD!A2:M24')

-- COMMAND ----------

-- Duplicados · constantes k y So de Thompson-Howarth (libro de duplicados, hoja DU Internos, rango O2:P5)
-- Sin fila de encabezado (headerRows => 0): la columna 1 es la etiqueta y la 2 el valor.
CREATE OR REPLACE TABLE laboratorio.bronze.constantes_duplicados
TBLPROPERTIES ('delta.columnMapping.mode' = 'name') AS
SELECT *,
       monotonically_increasing_id()    AS _source_row,
       _metadata.file_path              AS _source_file,
       'DU Internos'                    AS _source_sheet,
       _metadata.file_modification_time AS _source_modified,
       current_timestamp()              AS _ingestion_timestamp
FROM read_files('/Volumes/laboratorio/bronze/landing/duplicados_laboratorio_2026.xlsx',
                format => 'excel', headerRows => 0, dataAddress => 'DU Internos!O2:P5')
