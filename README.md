# Analítica del laboratorio · proyecto final de Data Engineering

Pipeline de datos de punta a punta en Databricks: toma los libros de Excel donde hoy nace el dato de un laboratorio de análisis de oro, aplica reglas trazables y entrega un modelo dimensional y un dashboard para tres actores: Gerencia, Operativo y Control de calidad.

![Arquitectura](docs/arquitectura.png)

## 1. Problema y objetivo

Hoy la analítica del laboratorio se hace a mano en Excel: los datos se copian de un libro a otro, se limpian dos veces en dos sitios distintos y los indicadores se cuentan con tablas dinámicas. El resultado llega tarde, no siempre cuadra y nadie puede seguir una cifra hasta su origen.

**Objetivo.** Reemplazar los pasos manuales de copiar, limpiar y contar por un pipeline que:

- lee los libros donde el dato nace, sin copias intermedias;
- limpia en un solo lugar, con reglas que tienen código y que no borran ningún registro;
- valida la calidad en cada ejecución y se detiene si el modelo queda roto;
- entrega los indicadores de los tres actores desde un mismo modelo.

Las preguntas de negocio salen de una especificación previa (fase 0), que encadena necesidad → dolor → pregunta → dato. Esta versión responde las cinco preguntas de prioridad 1:

| Código | Pregunta de negocio | Actor | Página del dashboard |
|---|---|---|---|
| PRE-1 | ¿Cuántas muestras se recibieron, se analizaron, se reportaron y están pendientes, por día y por cliente? | Gerencia | Gerencia, Operativo |
| PRE-2 | ¿Cuántas horas pasan entre la recepción y el reporte, y qué porcentaje sale dentro del plazo (30 h para `EF-GRV`)? | Gerencia y Operativo | Gerencia |
| PRE-4 | ¿Qué se analizó, se reportó y quedó sin reporte, por cliente, tipo de muestra y método? | Operativo | Operativo |
| PRE-8 | ¿Qué tan al día está la analítica: cuántas horas pasan entre el último reporte y la analítica lista? | Operativo y Control de calidad | Gerencia |
| PRE-10 | ¿Qué porcentaje semanal de los controles cumple: blancos, estándares y duplicados? | Control de calidad | Control de calidad |

## 2. Fuentes

Cinco libros de Excel (`.xlsx` y `.xlsm`) que el laboratorio llena a mano o con macros. El script `tools/subir_fuentes.ps1` los copia sin cambios al volume `laboratorio.bronze.landing`. **Los datos no están en este repositorio** y los nombres de cliente no aparecen en ningún archivo.

| Libro (nombre en el volume) | Hoja | Qué es una fila | Tabla Bronze | Filas |
|---|---|---|---|---|
| Recepción (`captura_remisiones.xlsx`) | `Remisiones` | Una remisión recibida | `bronze.remisiones` | 958 |
| Recepción (`captura_remisiones.xlsx`) | `Muestras` | Una muestra de remisión física | `bronze.muestras_fisicas` | 5.617 |
| Recepción (`captura_remisiones.xlsx`) | `Muestras_digital` | Una muestra de remisión digital | `bronze.muestras_digitales` | 4.764 |
| Resultados, libro activo (`bd_ordenes_activo.xlsm`) | `Hoja1` | Una determinación (muestra × método × hoja de trabajo) | `bronze.bd_ordenes_activo` | 18.156 |
| Resultados, libro anterior (`bd_ordenes_anterior.xlsm`) | `Hoja1` | Una determinación | `bronze.bd_ordenes_anterior` | 21.802 |
| Catálogo de estándares (`grafico_control_2026.xlsx`) | `INV_STD` | Un material de referencia | `bronze.estandares` | 22 |
| Duplicados (`duplicados_laboratorio_2026.xlsx`) | `DU Internos` (un rango de celdas) | Una constante del criterio de precisión | `bronze.constantes_duplicados` | 4 |

Formato: Excel. Forma de carga: completa (cada libro es una foto entera del origen), con `read_files(..., format => 'excel')`. No hay checkpoint ni carga incremental: cada ejecución vuelve a subir los cinco libros y Bronze los relee enteros. El volume es almacenamiento administrado por Databricks, no un bucket propio (Free Edition no admite ubicaciones de almacenamiento externas).

Los libros de resultados ("BD ordenes") también aportan la fecha de recepción: su columna `Fecha` es el momento en que la remisión se registró. El libro de recepción solo existe desde el 2026-06-30; para las remisiones que no están en él, la recepción sale de BD ordenes (reglas RS11 y RG14, sección 7).

## 3. Requisitos

- Un workspace de Databricks con Unity Catalog y un SQL warehouse serverless. El proyecto corre en **Databricks Free Edition (AWS)**.
- Databricks CLI (versión 0.205 o superior) con un perfil autenticado (`databricks auth login`).
- Python 3.9 o superior con `databricks-sdk`, solo para las herramientas de `tools/` y el generador de `dashboard/`.
- PowerShell, para `tools/subir_fuentes.ps1`, `tools/desplegar_job.ps1` y `tools/ejecutar_job.ps1`.
- Un archivo local `tools/entorno.local.ps1` (no se versiona) que define el entorno y dónde están los libros en el computador:
  ```powershell
  $env:DATABRICKS_CONFIG_PROFILE = '<perfil del CLI>'
  $env:DBX_WAREHOUSE_ID          = '<id del SQL warehouse>'
  $PY                            = '<ruta a python.exe>'

  # nombre en el volume (fijo, lo espera etl/01_bronze.sql) = ruta local del libro
  $global:FUENTES = [ordered]@{
      'captura_remisiones.xlsx'          = '<carpeta>\<libro de recepción>.xlsx'
      'bd_ordenes_activo.xlsm'           = '<carpeta>\<libro de resultados activo>.xlsm'
      'bd_ordenes_anterior.xlsm'         = '<carpeta>\<libro de resultados anterior>.xlsm'
      'grafico_control_2026.xlsx'        = '<carpeta>\<libro del gráfico de control>.xlsx'
      'duplicados_laboratorio_2026.xlsx' = '<carpeta>\<libro de duplicados>.xlsx'
  }
  ```
- Los libros de Excel del laboratorio, que no se distribuyen.

## 4. Estructura del repositorio

```
├── README.md
├── ddl/         00_catalogo_esquemas.sql      catálogo, esquemas y volume (una sola vez)
├── etl/         01_bronze.sql                 ingesta: 7 tablas con metadata de ingesta
│                02_silver.sql                 limpieza y reglas de negocio RS01-RS12
│                03_dim_estandar_scd2.sql      dim_estandar con historial (SCD tipo 2)
│                04_gold.sql                   dimensiones, hechos, bitácora, vistas, optimización, PK/FK
├── calidad/     05_calidad.sql                50 reglas DQ01-DQ50, cuarentena y puerta de calidad
├── demo/        scd2_demostracion.sql         demostración de un cambio en dim_estandar
├── jobs/        pipeline_laboratorio.json     definición del Lakeflow Job (5 tareas)
│                prueba_fallo/                 job aparte que falla a propósito
├── dashboard/   dashboard_spec.json           especificación del dashboard (datasets, parámetros y widgets)
│                crear_dashboard.py            generador: valida, crea o actualiza y publica
│                analitica_laboratorio.lvdash.json   dashboard generado
├── tools/       subir_fuentes.ps1             copia los 5 libros al volume landing
│                ejecutar_sql.py               ejecuta un notebook .sql celda por celda en el warehouse
│                desplegar_job.ps1             importa los notebooks y crea o actualiza el job
│                ejecutar_job.ps1              lanza el job, espera y escribe el informe por tarea
├── docs/        arquitectura.png (+ arquitectura.py, que lo genera)
│                modelo_datos.md               grano, claves, relaciones y fórmula de cada indicador
│                decisiones.md                 decisiones técnicas con su alternativa descartada
└── evidencias/  salidas de ejecución, sin datos reales
```

Cada archivo `.sql` es un notebook de Databricks en formato fuente: se importa al workspace tal cual. Cada notebook empieza con una ficha (propósito, entradas, salidas, reglas y fundamento) y cada celda hace una sola transformación.

## 5. Pasos de ejecución

Todo se ejecuta desde la raíz del repositorio, en PowerShell.

1. **Cargar el entorno.** `. .\tools\entorno.local.ps1`
2. **Crear la estructura** (una sola vez): catálogo `laboratorio`, esquemas `bronze`, `silver`, `gold` y volume `landing`.
   ```powershell
   & $PY tools\ejecutar_sql.py --file ddl\00_catalogo_esquemas.sql
   ```
   El catálogo se crea por SQL; por la CLI no funciona en Free Edition.
3. **Subir los libros** al volume. `.\tools\subir_fuentes.ps1` recorre `$global:FUENTES`, copia cada libro con `databricks fs cp ... --overwrite` a `/Volumes/laboratorio/bronze/landing/` con el nombre que espera `etl/01_bronze.sql` y al final lista el contenido del volume. Se detiene si falta un archivo local o si una copia falla.
4. **Desplegar el job.** `.\tools\desplegar_job.ps1` importa `ddl/`, `etl/`, `calidad/` y `demo/` al workspace, reemplaza la ruta y el warehouse en `jobs/pipeline_laboratorio.json` y crea el job `pipeline_laboratorio` (o lo reemplaza si existe).
5. **Ejecutar el job.** `.\tools\ejecutar_job.ps1 -Salida evidencias\job_ejecucion_completa.txt`, o *Run now* en la interfaz de Jobs. El script espera el final y devuelve 0 si la ejecución termina en `SUCCESS`.
6. **Crear el dashboard.** `& $PY dashboard\crear_dashboard.py dashboard\dashboard_spec.json`. Valida cada dataset contra el warehouse, crea o actualiza el dashboard "Analítica del laboratorio" y lo publica.
7. **(Opcional) Demostración SCD tipo 2.** Abrir `demo/scd2_demostracion.sql` en el workspace y correrlo celda por celda; entre pasos ejecuta el notebook 03 con `%run`.
8. **(Opcional) Prueba de fallo.** `.\tools\desplegar_job.ps1 -Definicion jobs\prueba_fallo\zz_prueba_fallo.json -Carpetas jobs\prueba_fallo` y luego `.\tools\ejecutar_job.ps1 -Nombre zz_prueba_fallo`.

**Cómo se reconoce el resultado.** Éxito: las cinco tareas en `SUCCESS` y `RESULTADO GLOBAL: SUCCESS` (`evidencias/job_ejecucion_completa.txt`). Fallo: la tarea que falla queda `FAILED`, las que dependen de ella quedan `UPSTREAM_FAILED` y no corren (`evidencias/job_ejecucion_fallo.txt`). Si una regla de calidad de severidad `ERROR` no se cumple, la tarea `calidad` falla y el job termina en `FAILED`.

## 6. Descripción del flujo

```
 Excel ─► LANDING ─► BRONZE ─► SILVER ─► dim_estandar ─► GOLD ─────────► CALIDAD ─► dashboard
          (volume)   7 tablas  6 tablas  (SCD tipo 2)    constelación    50 reglas   AI/BI
   subir_fuentes.ps1                                     de hechos       + puerta
                                                         + vistas
 Lakeflow Job pipeline_laboratorio:  bronze → silver → dim_estandar_scd2 → gold → calidad
```

| Capa | Qué hace | Cómo | Resultado |
|---|---|---|---|
| Landing | Guarda los libros tal cual llegan | `tools/subir_fuentes.ps1` (`databricks fs cp`) a un volume administrado de Unity Catalog | 5 libros |
| Bronze | Una tabla Delta por hoja, sin correcciones, con metadata de ingesta (`_source_file`, `_source_sheet`, `_source_row`, `_source_modified`, `_ingestion_timestamp`, `_rescued_data`) | `read_files` con formato `excel`; `CREATE OR REPLACE` (idempotente); nombres de columna como en Excel | 7 tablas |
| Silver | Tipos, nulos, duplicados y reglas de negocio RS01–RS12. Ningún registro se borra: lo dudoso se marca | SQL con CTEs encadenadas | `determinaciones` 30.338 · `remisiones` 958 · `remisiones_bd_ordenes` 643 · `muestras_recibidas` 10.381 · `estandares` 22 · `parametros` 4 |
| `dim_estandar` | Historial de los materiales de referencia | `MERGE` que cierra la versión que cambió + `INSERT` de la versión nueva | 24 versiones, 22 vigentes |
| Gold | Constelación de hechos (dos hechos que comparten dimensiones), bitácora de ejecución y una vista por pregunta. Reglas RG04–RG14 | Tablas `dim_` y `fact_`, PK/FK informativas, liquid clustering en `fact_determinacion` | ver sección 7 |
| Calidad | 50 reglas de 5 tipos sobre las tres capas, cuarentena y puerta de calidad | Resultados en `gold.calidad_resultados`; `assert_true` detiene el job si falla una regla `ERROR` | 26 `ERROR` sin fallos · 24 `AVISO` |
| Orquestación | Corre las capas en orden y se detiene ante un fallo | Lakeflow Jobs, tareas de notebook SQL en el warehouse serverless, 1 reintento por tarea, programación diaria 18:00 (America/Bogota) en pausa | 5/5 `SUCCESS` en entre 2 y 4 minutos |

`silver.determinaciones` concilia con Bronze: 18.156 filas del libro activo + 12.182 del libro anterior con fecha previa al 2026-06-30 = 30.338 (RS01, la eliminación de duplicados entre libros).

### Reglas de Silver

| Regla | Qué hace |
|---|---|
| RS01 | Une los dos libros de resultados sin solape: el anterior antes del 2026-06-30 y el activo completo. Es la eliminación de duplicados |
| RS02 | Normaliza el método (`EF-AAS` pasa a `EF-AA`; vacío pasa a `SIN METODO`) y conserva el original |
| RS03 | Limpia el tipo de control: espacios y mayúsculas |
| RS04 | Clasifica cada fila: muestra, duplicado, estándar, blanco o sin clasificar; interno o externo |
| RS05 | Convierte el tenor a número con `try_cast`; lo que no convierte queda nulo y marcado `tenor_invalido` |
| RS06 | Estado vacío pasa a `Sin estado`; tipo de control vacío pasa a `Sin clasificar` |
| RS07 | Separa el sufijo de reanálisis del código de remisión y lo marca |
| RS08 | Marca la fila reportada: estado `Cumple` o `Repeticion`, sin controles internos |
| RS09 | Rellena hacia abajo la remisión de las muestras físicas (Excel la escribe solo en la primera fila) |
| RS10 | Marca, sin borrar, las filas sin posición y las claves hoja + posición repetidas |
| RS11 | Reconstruye las remisiones que no están en el libro de recepción (`silver.remisiones_bd_ordenes`, 643): `fecha_recepcion = min(fecha_hoja)` de la remisión, `cliente = mode(cliente_hoja)` (el nombre más frecuente) y `muestras_en_bd_ordenes` = códigos de muestra distintos |
| RS12 | Una fracción de retalla (`+150` o `-150` en el código de muestra) es `EF-RET` aunque el libro la registre como `EF-GRV`. Se conserva `metodo_original` y la fila queda marcada con `metodo_corregido`: 931 filas de 37 remisiones. Sin esta regla esas filas entraban al indicador de plazo de 30 h, que es solo de `EF-GRV` |

`fecha_hoja` es la columna `Fecha` de BD ordenes. Por qué sirve como recepción: lo indicó el responsable del laboratorio y los datos lo confirman. Donde existen las dos fuentes (18.144 filas), la diferencia con el libro de recepción tiene mediana 0 h y 16.793 filas difieren menos de 1 hora.

Los parámetros del negocio (límite de blanco, plazo de `EF-GRV` y constantes del criterio de duplicados) viven en `silver.parametros`. Las constantes de duplicados se leen de su celda de origen y no se escriben en el código.

## 7. Modelo de datos

El detalle (grano, claves, relaciones, reglas RG y fórmula de cada indicador) está en [docs/modelo_datos.md](docs/modelo_datos.md).

Gold no es una sola estrella: es una **constelación de hechos** (galaxy schema). Dos tablas de hechos, `fact_determinacion` y `fact_remision`, comparten las dimensiones conformadas `dim_fecha` y `dim_cliente`. Entre los dos hechos no hay clave foránea: `fact_determinacion` lleva `remision_id` como dimensión degenerada para bajar de una remisión a sus determinaciones.

```
     dim_metodo      dim_control      dim_estandar (SCD tipo 2)
          \               |               /
           v              v              v
        +--------------------------------------+
        |          fact_determinacion          |   grano: 1 determinación
        |  remision_id = dimensión degenerada  |
        +--------------------------------------+
           ^                              ^
  fecha_hoja_sk, fecha_reporte_sk     cliente_sk
           |                              |
     +-----------+                 +-------------+
     | dim_fecha |                 | dim_cliente |    dimensiones conformadas:
     +-----------+                 +-------------+    las usan los dos hechos
           |                              |
   fecha_recepcion_sk                cliente_sk
           v                              v
        +--------------------------------------+
        |            fact_remision             |   grano: 1 remisión recibida
        +--------------------------------------+
```

| Tabla `laboratorio.gold.` | Grano | Filas |
|---|---|---|
| `dim_fecha` | 1 día de 2026 (semana de lunes a domingo) | 365 |
| `dim_cliente` | 1 cliente que algún hecho usa (la clave `0` es `Sin cliente`) | 5 (4 clientes + `Sin cliente`) |
| `dim_metodo` | 1 método | 4 |
| `dim_control` | 1 tipo de control (clase y origen) | 17 |
| `dim_estandar` | 1 versión de un estándar (SCD tipo 2: `estandar_sk`, `valid_from`, `valid_to`, `is_current`) | 24 (22 vigentes; las 2 cerradas son del estándar inventado `STD-DEMO` que deja la demostración) |
| `fact_determinacion` | 1 determinación. Lleva `fecha_recepcion` de su remisión. Liquid clustering por `fecha_reporte_sk`, `cliente_sk` | 30.338 |
| `fact_remision` | 1 remisión recibida. `origen_recepcion` dice de dónde sale la recepción: `libro de recepción` o `BD ordenes` | 1.601 (958 + 643) |
| `bitacora_pipeline` | 1 ejecución del pipeline (alimenta PRE-8). Única tabla que agrega filas | 1 por ejecución |

Vistas de métricas: `v_pre1_muestras_dia`, `v_pre1_pendientes`, `v_pre2_tiempo_respuesta`, `v_pre4_analisis`, `v_pre8_actualidad`, `v_pre10_controles_semana`. Calidad: `gold.calidad_resultados` (historial) y `gold.v_calidad_ultima` (última ejecución). Las PK y FK están declaradas en Unity Catalog como informativas; los huérfanos se validan con las reglas DQ36 a DQ43.

### Recepción y tiempo de respuesta

**RG14.** La recepción de una remisión sale del libro de recepción y, si la remisión no está ahí, de BD ordenes (RS11). Con esto las horas de respuesta cubren todo el año: 19.906 de las 19.995 determinaciones reportadas tienen horas (antes de esta regla eran 11.256).

| Tiempo | Desde | Hasta | Columna | Indicador del dashboard |
|---|---|---|---|---|
| Por muestra | Recepción de la remisión | `Fecha reporte` de cada determinación reportada | `fact_determinacion.horas_respuesta`, `en_plazo` | % de determinaciones `EF-GRV` reportadas en ≤ 30 h (meta 90 %) y mediana de horas |
| Por remisión | Recepción de la remisión | Primer reporte / último reporte de la remisión | `fact_remision.horas_primera_entrega`, `horas_entrega_completa` | Promedio de horas a la primera entrega y % de remisiones con primera entrega en ≤ 30 h. Todas las remisiones pesan igual |

Las horas son corridas (no hábiles). Resultado en todo el año: `EF-GRV` 16.341 de 18.483 en plazo (88,4 %), mediana 21,2 h. Remisiones pendientes: 9.

## 8. Calidad de datos

| Tipo | Ejemplo | Reglas |
|---|---|---|
| Nulos | Clave de determinación o de remisión nula; reportada sin fecha de reporte | DQ01–DQ07 |
| Unicidad | Clave repetida en Silver; grano de cada hecho; clave sustituta de cada dimensión | DQ08–DQ18 |
| Tipos | `_rescued_data` vacío en Bronze; tenor que no convierte; método, estado o control sin valor | DQ19–DQ29 |
| Coherencia | Conteos entre capas (DQ35: `fact_remision` = `silver.remisiones` + `silver.remisiones_bd_ordenes`); huérfanos de hechos contra dimensiones; estándar sin versión vigente | DQ30–DQ44 |
| Rango | Fechas en orden (hoja ≤ reporte, recepción ≤ reporte); intervalos SCD válidos y sin solape | DQ45–DQ50 |

| Severidad | Qué pasa con el registro que incumple |
|---|---|
| `ERROR` (26 reglas) | El modelo está roto (clave nula o repetida, capa que pierde filas, huérfano, intervalo SCD inválido). La última celda (`assert_true`) falla, la tarea `calidad` queda `FAILED` y el job termina en `FAILED` |
| `AVISO` (24 reglas) | El registro no se borra: sigue en Silver y en Gold y aparece en la vista `silver.cuarentena_determinaciones` con el código de la regla, para corregirlo en el origen |

Última ejecución: 26 reglas `ERROR`, todas cumplen. 15 de las 24 reglas `AVISO` encuentran filas. La cuarentena tiene 3.207 de las 30.338 determinaciones (351 con más de un motivo). Las causas principales son claves hoja + posición repetidas (1.896), filas sin posición (764) y controles sin clasificar (440): todas son de captura en el origen. Detalle por regla en `evidencias/calidad_resultados.txt`; en el dashboard, página "Calidad de datos".

## 9. Dashboard

Dashboard AI/BI "Analítica del laboratorio", conectado solo a Gold y creado por código desde `dashboard/dashboard_spec.json`. El generador admite parámetros de fecha (`parametros` en el dataset y el widget `filtro_parametro_fecha`).

| Página | Indicadores principales | Filtros |
|---|---|---|
| Gerencia | Tarjetas de un día: muestras recibidas, determinaciones analizadas y reportadas, % `EF-GRV` reportado en 30 h o menos (meta 90 %), horas por muestra (mediana) y horas a la primera entrega por remisión (promedio). Además: remisiones pendientes hoy y horas del último reporte a la analítica. Gráficos de tendencia: cumplimiento del plazo de 30 h (`EF-GRV`, en plazo y fuera de plazo) y su %, recibidas/analizadas/reportadas por día, muestras analizadas por mes y método, % en plazo por cliente, horas (mediana) por método | Día (parámetro, solo tarjetas), rango de fechas (solo gráficos), cliente, método |
| Operativo | Determinaciones, reportadas y sin reporte por semana, método, clase, tipo de muestra y cliente; tabla de remisiones pendientes | Fecha, cliente, método |
| Control de calidad | Controles, % que cumple y sin evaluar, por semana y clase | Semana, clase de control, origen del control |
| Calidad de datos | Reglas evaluadas, reglas que cumplen, filas que incumplen, tabla por regla | — |

En Gerencia hay dos controles de fecha. El **Día** mueve solo las tarjetas: por defecto es el último día con reportes. El **Rango de fechas** mueve solo los gráficos. Las muestras recibidas se cuentan en su día de recepción. Lo analizado, lo reportado y el tiempo de respuesta, en su día de reporte: así la tarjeta dice qué se entregó ese día y si salió a tiempo. Las tarjetas de pendientes y de actualidad no dependen del día.

Cómo se calcula cada indicador: [docs/modelo_datos.md](docs/modelo_datos.md), sección 5. Los porcentajes, promedios y medianas se calculan después de filtrar, sumando numerador y denominador o calculando sobre filas de detalle; nunca se promedian promedios. Las capturas del dashboard no están en el repositorio porque muestran nombres reales de clientes.

## 10. Componentes de la guía

| # | Componente | Dónde está | Evidencia |
|---|---|---|---|
| 1 | Bronze: ingesta y almacenamiento | `ddl/00_catalogo_esquemas.sql`, `tools/subir_fuentes.ps1`, `etl/01_bronze.sql` | Filas por tabla en esta página y en DQ19–DQ25 de `evidencias/calidad_resultados.txt`; muestra de datos en vivo en el workspace |
| 2 | Silver: transformación y limpieza | `etl/02_silver.sql` (RS01–RS12) | Conciliación 18.156 + 12.182 = 30.338 (DQ30); cuarentena por motivo en `evidencias/calidad_resultados.txt` |
| 3 | Gold: modelo dimensional y métricas | `etl/04_gold.sql`, `docs/modelo_datos.md` | Unicidad del grano y huérfanos (DQ11–DQ17, DQ34–DQ43) en `evidencias/calidad_resultados.txt` |
| 4 | SCD tipo 2 | `etl/03_dim_estandar_scd2.sql`, `demo/scd2_demostracion.sql` | `evidencias/scd2_demostracion.txt` (estándar inventado `STD-DEMO`: alta, cambio, historial, uso en el tiempo, cierre) |
| 5 | Calidad de datos | `calidad/05_calidad.sql` | `evidencias/calidad_resultados.txt` |
| 6 | Orquestación | `jobs/pipeline_laboratorio.json`, `jobs/prueba_fallo/`, `tools/desplegar_job.ps1`, `tools/ejecutar_job.ps1` | `evidencias/job_ejecucion_completa.txt` (5/5 `SUCCESS`), `evidencias/job_ejecucion_fallo.txt` (`FAILED` → `UPSTREAM_FAILED`), `evidencias/job_ejecucion_bronze.txt` |
| 7 | Optimización | `etl/04_gold.sql` (liquid clustering, `OPTIMIZE`, `ANALYZE TABLE`) | `evidencias/optimizacion.txt` |
| 8 | Dashboard y análisis de negocio | `dashboard/` | Dashboard publicado en el workspace (se muestra en la defensa); `dashboard/analitica_laboratorio.lvdash.json` |
| 9 | Documentación | `README.md`, `docs/arquitectura.png`, `docs/modelo_datos.md`, `docs/decisiones.md` | Este repositorio |

## 11. Principales decisiones técnicas

El detalle y las alternativas descartadas están en [docs/decisiones.md](docs/decisiones.md).

| Decisión | Por qué |
|---|---|
| Los Excel entran sin conversión a un volume (con `tools/subir_fuentes.ps1`) y Bronze los lee con SQL | Se conserva la estructura original y no hay un paso manual de exportar a CSV |
| Todo el pipeline en SQL; Python solo en herramientas | El warehouse lee Excel de forma nativa. Un solo lenguaje para todas las capas |
| Carga completa con `CREATE OR REPLACE` | Cada libro es una foto entera del origen; reejecutar da el mismo resultado |
| Ningún registro se borra | Cada registro es una muestra del laboratorio. Limpiar es transformar y marcar; la cuarentena es una vista |
| Constelación de hechos: `fact_determinacion` y `fact_remision` con `dim_fecha` y `dim_cliente` compartidas | Son dos procesos con granos distintos (analizar y recibir); se cruzan por las dimensiones, no por una FK entre hechos |
| La recepción sale del libro de recepción y, si falta, de BD ordenes (RS11, RG14) | El libro de recepción solo existe desde el 2026-06-30; la `Fecha` de BD ordenes coincide con él donde existen las dos |
| SCD tipo 2 en `dim_estandar`, con `MERGE` + `INSERT` y vigencia en hora de Colombia | Una lectura se juzga contra el valor de referencia vigente en su fecha |
| Parámetros del negocio en `silver.parametros` | Un plazo o un límite cambia en un solo lugar y queda con su fuente |
| Puerta de calidad con `assert_true` | Una regla `ERROR` deja el job en `FAILED` sin otra herramienta |
| Liquid clustering en `fact_determinacion`, no particiones | Las consultas filtran por fecha y cliente; con este volumen las particiones crearían archivos pequeños |
| Dashboard como código | Se puede recrear, revisar y versionar; cada consulta se valida antes de publicar |

## 12. Limitaciones

- Antes del 2026-06-30 no hay libro de recepción. Para esas remisiones la recepción es la primera `Fecha` de BD ordenes (RS11) y las muestras recibidas son los códigos de muestra registrados ahí. Una remisión que nunca llegó a BD ordenes no aparece.
- `bronze.muestras_digitales` sale de la hoja `Muestras_digital`, una copia que genera un script, y no de los libros de remisión digital que envía cada cliente.
- La carga es completa, no incremental, y no hay ingesta automática: los libros se suben corriendo `tools/subir_fuentes.ps1`.
- En retalla (`EF-RET`) los estándares y duplicados quedan sin evaluar: falta un dato en los libros de origen. El dashboard los muestra como "sin evaluar".
- No existe un catálogo maestro de clientes (limitación menor). `dim_cliente` toma solo los nombres que usan los hechos y unifica mayúsculas y espacios; hoy no quedan variantes sueltas, pero una variante nueva en el libro de recepción crearía otro cliente.
- `dim_fecha` cubre 2026. Datos de 2027 exigirán ampliar el rango (las reglas de huérfanos lo detectarían).
- La puerta de calidad corre después de Gold: un `ERROR` deja el job en `FAILED`, pero Gold ya quedó con la carga nueva.
- Las PK y FK son informativas: Databricks no las valida al escribir; la validación la hacen las reglas DQ.
- El dashboard se verificó por API y por consultas; la revisión visual de cada widget queda a cargo del autor.
- Diferencias declaradas frente al análisis de capacidad previo del laboratorio:

| Tema | Este proyecto | Análisis previo |
|---|---|---|
| Determinación reportada | Estado `Cumple` o `Repeticion` y no es control interno (RS08) | Además filtra por una lista de tipos de control y de tipos de muestra por cliente |
| Plazo | 30 h para todo `EF-GRV` | 168 h para un área de exploración; sin meta para `EF-RET` |
| Momento de recepción | Prioriza el libro de recepción; BD ordenes solo si la remisión no está ahí | Siempre la primera `Fecha` de la remisión en BD ordenes |

## 13. Mejoras siguientes

- Leer los libros de remisión digital de origen en lugar de la copia `Muestras_digital`.
- Carga incremental con `MERGE` cuando el volumen crezca.
- Validar antes de publicar: escribir Gold en tablas de trabajo y publicar solo si la puerta de calidad pasa.
- Un maestro de clientes para unificar variantes de escritura.
- Ingesta automática desde el almacenamiento del laboratorio y activar la programación diaria del job.
- Si el negocio lo decide, alinear las definiciones con el análisis de capacidad previo: filtros de tipo de control y de tipo de muestra por cliente, plazo por área y meta para `EF-RET`.
- Preguntas de prioridad 2 y 3 de la especificación (personal por día, humedad, entre otras).
