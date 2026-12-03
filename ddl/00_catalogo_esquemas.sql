-- Databricks notebook source
-- MAGIC %md
-- MAGIC # 00 · Catálogo, esquemas y volume
-- MAGIC | | |
-- MAGIC |---|---|
-- MAGIC | Propósito | Crear la estructura del proyecto en Unity Catalog |
-- MAGIC | Entradas | Ninguna |
-- MAGIC | Salidas | Catálogo `laboratorio`, esquemas `bronze`, `silver`, `gold` y volume `bronze.landing` |
-- MAGIC | Fundamento | Arquitectura medallion del curso. Se ejecuta una sola vez |

-- COMMAND ----------

-- Catálogo del proyecto
CREATE CATALOG IF NOT EXISTS laboratorio COMMENT 'Analítica del laboratorio: proyecto final del bootcamp de Data Engineering'

-- COMMAND ----------

-- Esquema bronze: datos tal cual llegan
CREATE SCHEMA IF NOT EXISTS laboratorio.bronze COMMENT 'Ingesta: una tabla por hoja de Excel, todo en texto, con metadata de ingesta'

-- COMMAND ----------

-- Esquema silver: datos limpios
CREATE SCHEMA IF NOT EXISTS laboratorio.silver COMMENT 'Datos tipados, sin duplicados y con las reglas de negocio aplicadas'

-- COMMAND ----------

-- Esquema gold: modelo dimensional
CREATE SCHEMA IF NOT EXISTS laboratorio.gold COMMENT 'Hechos, dimensiones y vistas de métricas para el dashboard'

-- COMMAND ----------

-- Volume de landing: los libros de Excel sin cambios
CREATE VOLUME IF NOT EXISTS laboratorio.bronze.landing COMMENT 'Libros de Excel del laboratorio tal cual llegan'
