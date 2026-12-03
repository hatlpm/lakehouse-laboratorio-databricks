-- Databricks notebook source
-- MAGIC %md
-- MAGIC # Prueba de fallo del orquestador
-- MAGIC | | |
-- MAGIC |---|---|
-- MAGIC | Propósito | Fallar a propósito para mostrar cómo se ve una ejecución fallida en Lakeflow Jobs |
-- MAGIC | Entradas | Una tabla que no existe |
-- MAGIC | Salidas | Ninguna: la tarea termina en `FAILED` y la tarea que depende de ella no se ejecuta (`UPSTREAM_FAILED`) |
-- MAGIC | Fundamento | Guía, componente 6: identificar una ejecución exitosa o un fallo. No forma parte del pipeline |

-- COMMAND ----------

-- Consulta a una tabla inexistente: error TABLE_OR_VIEW_NOT_FOUND
SELECT count(*) AS filas FROM laboratorio.bronze.tabla_que_no_existe
