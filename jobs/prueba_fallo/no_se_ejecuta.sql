-- Databricks notebook source
-- MAGIC %md
-- MAGIC # Prueba de fallo: tarea dependiente
-- MAGIC Depende de `falla_a_proposito`. Como esa tarea falla, el orquestador no la ejecuta y la marca `UPSTREAM_FAILED`.

-- COMMAND ----------

-- Consulta trivial: solo correría si la tarea anterior terminara bien
SELECT 1 AS ok
