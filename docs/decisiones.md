# Decisiones técnicas

Este archivo registra cada decisión técnica del proyecto, con su razón y la alternativa descartada.
Se lee para preparar la defensa y cuando haga falta recordar por qué algo se hizo así.

Marcas de fundamento: `[guía]` requisito de la entrega · `[curso]` patrón del bootcamp · `[dato]` medido en el workspace o en las tablas · `[negocio]` lo decidió el responsable del laboratorio · `[criterio]` criterio técnico.

Un número no se reasigna: las decisiones nuevas toman el siguiente número libre (T51 en adelante) y se ubican en la sección de su tema.

## 1. Plataforma

| # | Decisión | Por qué | Alternativa descartada | Fundamento |
|---|---|---|---|---|
| T01 | Databricks Free Edition, con cómputo serverless | Es la cuenta disponible y basta para el volumen: unas 40.000 filas de resultados en Bronze | Una cuenta de pago con clústeres propios | `[dato]` |
| T02 | Almacenamiento administrado por Databricks (catálogo y volume administrados) | Free Edition no admite ubicaciones de almacenamiento propias. Un bucket S3 propio queda como mejora | External Location sobre un bucket S3 del laboratorio | `[dato]` |
| T03 | Catálogo propio `laboratorio`, con esquemas `bronze`, `silver` y `gold`, creado por SQL | Separa el proyecto del catálogo por defecto y sigue la arquitectura medallion. Crear el catálogo por la CLI falla en Free Edition; por SQL funciona | Usar el catálogo `workspace` | `[curso]` `[dato]` |
| T04 | Todo el pipeline en SQL; Python solo en las herramientas (`tools/`, SDK de Databricks) y en el generador del dashboard | El warehouse lee Excel de forma nativa, así que no hace falta Python para la ingesta. Un solo lenguaje en las capas es más fácil de defender y de mantener | PySpark con pandas y `openpyxl` | `[dato]` `[criterio]` |

## 2. Ingesta (Bronze)

| # | Decisión | Por qué | Alternativa descartada | Fundamento |
|---|---|---|---|---|
| T05 | Los libros de Excel suben sin cambios a un volume | La guía pide conservar la estructura original. No hay un paso manual de exportar a CSV, que es justo el tipo de paso que el proyecto quiere eliminar | Exportar cada hoja a CSV | `[guía]` componente 1 |
| T06 | Bronze lee con `read_files` y formato `excel`, una tabla por hoja (7 tablas de 5 libros) | Funciona en el SQL warehouse de Free Edition con `.xlsx` y `.xlsm`; `dataAddress` permite leer una hoja o un rango de celdas | Auto Loader; un notebook de Python | `[dato]` |
| T07 | Carga completa con `CREATE OR REPLACE TABLE` en Bronze, Silver y Gold, sin checkpoint | Cada libro es una foto entera del origen. La carga es idempotente: reejecutar da el mismo resultado. Como se relee todo, no hace falta recordar qué archivos ya se procesaron | Carga incremental con `MERGE` o Auto Loader con checkpoint. Queda como mejora si el volumen crece | `[criterio]` |
| T51 | Los libros suben al volume con `tools/subir_fuentes.ps1` (`databricks fs cp --overwrite`); las rutas locales viven en `$global:FUENTES` dentro de `tools/entorno.local.ps1`, que no se versiona | Un solo comando sube los 5 libros con el nombre que espera Bronze y se detiene si falta un archivo. Las rutas del computador no quedan en el repositorio público. El volume es almacenamiento administrado (T02) | Copiar cada libro a mano con un comando por archivo; escribir las rutas en el script | `[criterio]` |
| T08 | Los nombres de columna quedan como en Excel (`delta.columnMapping.mode = name`) | Bronze no interpreta. El cambio a nombres limpios ocurre en Silver y queda a la vista | Renombrar en Bronze | `[guía]` componente 1 |
| T09 | Cada fila lleva archivo, hoja, número de fila, fecha del archivo, momento de ingesta y `_rescued_data` | Permite seguir cualquier cifra hasta su celda de origen. El número de fila además permite reconstruir el orden de la hoja (RS09). `_rescued_data` guarda lo que no encaja en su columna | Solo el momento de ingesta | `[curso]` |
| T10 | Entran solo los libros donde el dato nace. Las copias y los resúmenes no entran | Es el resultado de la especificación: una copia repite datos de un origen y un resumen muestra lo que el pipeline debe producir. Excepción declarada: `Muestras_digital` | Leer el libro que hoy funciona como "tabla gold" manual | `[negocio]` |

## 3. Limpieza (Silver)

| # | Decisión | Por qué | Alternativa descartada | Fundamento |
|---|---|---|---|---|
| T11 | Ningún registro se borra | Cada registro es una muestra del laboratorio. Limpiar es transformar, corregir y marcar | Descartar las filas con errores | `[negocio]` |
| T12 | El solape entre los dos libros de resultados se resuelve por fecha (RS01) | Los dos libros comparten filas y ninguno alimenta al otro. Desde el 2026-06-30 manda el libro activo. Concilia: 18.156 + 12.182 = 30.338 | Unir todo y deduplicar por clave: la clave de trabajo se repite y tiene vacíos | `[negocio]` `[dato]` |
| T13 | Cada regla tiene un código (RS01 a RS12, RG01 a RG14, DQ01 a DQ50) que aparece en el notebook, en la documentación y en la tabla de calidad | Una cifra se puede explicar regla por regla | Reglas sin identificador | `[criterio]` |
| T14 | El valor original se conserva junto al corregido (`metodo_original`, `remision_id_original`) | La corrección se puede auditar | Sobrescribir | `[criterio]` |
| T15 | Los parámetros del negocio viven en `silver.parametros` | Un plazo o un límite se cambia en un solo sitio y queda con su fuente. Hoy esas constantes están tecleadas en varias celdas de varios libros | Valores fijos dentro de cada consulta | `[negocio]` |
| T16 | Los casos dudosos se marcan con columnas booleanas (`tenor_invalido`, `sin_posicion`, `clave_repetida`, `es_reanalisis`) | La fila sigue disponible y el indicador decide si la usa | Corregir sin dejar rastro o excluir la fila | `[criterio]` |
| T52 | Las remisiones que no están en el libro de recepción se reconstruyen desde BD ordenes en `silver.remisiones_bd_ordenes` (RS11, 643 remisiones): recepción = primera `Fecha` (`fecha_hoja`), cliente = el nombre más frecuente (`mode`), muestras = códigos de muestra distintos. Gold usa el libro de recepción y, si falta, esta tabla (RG14) | La `Fecha` de BD ordenes es el momento en que la remisión se registró: lo indicó el responsable del laboratorio y donde existen las dos fuentes (18.144 filas) la diferencia tiene mediana 0 h y 16.793 filas difieren menos de 1 hora. Así las horas de respuesta cubren todo el año: 19.906 de 19.995 reportadas (antes 11.256). `fact_remision` pasa de 958 a 1.601 filas | Medir solo desde el 2026-06-30 (versión anterior); usar siempre la primera `Fecha` de BD ordenes, también cuando existe el libro de recepción, que es el registro oficial | `[negocio]` `[dato]` |

## 4. Modelo (Gold)

| # | Decisión | Por qué | Alternativa descartada | Fundamento |
|---|---|---|---|---|
| T17 | Constelación de hechos (galaxy schema): `fact_determinacion` y `fact_remision` comparten las dimensiones conformadas `dim_fecha` y `dim_cliente`; no hay clave foránea entre los dos hechos y `fact_determinacion.remision_id` es una dimensión degenerada | Son los dos procesos que las preguntas miden: analizar y recibir. Cada uno tiene su grano. Al compartir fecha y cliente, las cifras de los dos se comparan por día y por cliente sin unir un hecho con otro | Un solo hecho con granos mezclados; tratar `fact_remision` como dimensión de `fact_determinacion` con una FK | `[curso]` `[criterio]` |
| T18 | El grano de `fact_determinacion` es una determinación (muestra × método × hoja de trabajo) | Es la fila que el laboratorio registra. Las muestras se cuentan encima, y así las dos cifras salen del mismo dato | Grano por muestra: pierde las repeticiones y los métodos | `[negocio]` |
| T19 | Claves sustitutas: `IDENTITY` en `dim_estandar`; `row_number()` en las dimensiones que se reconstruyen en cada carga; `yyyyMMdd` en `dim_fecha`; la clave `0` es `Sin cliente` | `dim_estandar` conserva filas entre ejecuciones y necesita claves que no cambien. Las demás se recrean junto con los hechos en la misma ejecución, así que sus claves siempre cuadran | `IDENTITY` en todas las dimensiones; claves de negocio en los hechos | `[curso]` `[criterio]` |
| T20 | `dim_cliente` contiene solo los nombres que algún hecho usa (libro de recepción, remisión reconstruida de BD ordenes y, si la fila no tiene remisión, la fila) y los normaliza con `upper(trim())` y espacios simples. Quedan 5 filas: 4 clientes + `Sin cliente` | No existe un maestro de clientes. Antes la dimensión tomaba el nombre de todas las filas y dos variantes de escritura creaban clientes sin hechos (7 filas). Ahora una variante en una fila no entra si su remisión ya tiene el nombre | Un mapeo manual de variantes, sin fuente que lo respalde; tomar el nombre de todas las filas | `[dato]` `[criterio]` |
| T21 | El cliente de una determinación es el de su remisión: primero el libro de recepción y, si la remisión no está ahí, la remisión reconstruida de BD ordenes; sin remisión, el de la hoja (RG04) | La recepción es el registro oficial del cliente, pero solo existe desde el 2026-06-30 | Usar siempre el cliente escrito en la hoja de resultados | `[negocio]` |
| T22 | SCD tipo 2 sobre `dim_estandar` | El valor de referencia de un estándar puede cambiar con el lote. Una lectura se juzga contra el valor vigente en su fecha | SCD tipo 1: al sobrescribir el valor, las lecturas viejas cambiarían de veredicto | `[guía]` componente 4 |
| T23 | SCD tipo 2 con `MERGE` que cierra (RG01, RG02) e `INSERT` de la versión nueva (RG03), en ese orden, en un notebook y una tarea propios antes de Gold | Es el patrón del curso. Si se inserta primero, el cierre alcanza a la fila recién creada. Los hechos necesitan la versión vigente para juzgar los estándares (RG08), y la demostración reutiliza el mismo notebook con `%run` | Un solo `MERGE` con unión de filas duplicadas; SCD dentro de `04_gold` | `[curso]` semana 5 |
| T24 | `valid_from` y `valid_to` en hora de Colombia (`from_utc_timestamp(current_timestamp(), 'America/Bogota')`) | Las fechas del laboratorio se escriben en hora local. La vigencia y la fecha de una lectura se comparan en la misma hora | Guardar la vigencia en UTC: una lectura cerca de la medianoche caería en la versión equivocada | `[criterio]` |
| T25 | La primera versión vale desde 1900-01-01; la vigente cierra en 9999-12-31 con `is_current = true` | Así cubre las lecturas anteriores a la primera carga, y la unión por rango de fechas no necesita tratar nulos | `valid_from` igual al momento de carga (dejaría sin referencia el historial); `valid_to` nulo | `[criterio]` |
| T26 | Un estándar que sale del origen se cierra, no se borra (RG02) | Las lecturas que lo usaron conservan su referencia | Borrar la versión | `[criterio]` |
| T27 | Una vista de métricas por pregunta de negocio (`v_pre*`) | El dashboard lee de Gold y cada indicador tiene una sola definición | Calcular los indicadores con SQL escrito dentro del dashboard | `[guía]` componente 8 |
| T28 | Las vistas entregan conteos y sumas, no porcentajes | Un porcentaje se calcula después de filtrar, sumando numerador y denominador; así no se promedian porcentajes | Entregar porcentajes ya calculados por día | `[criterio]` |
| T29 | `bitacora_pipeline` agrega una fila por ejecución; es la única tabla que no se reemplaza | PRE-8 mide qué tan al día está la analítica, y eso necesita la historia de ejecuciones | Medirlo con el historial del job, fuera del modelo | `[criterio]` |
| T30 | PK y FK declaradas en Unity Catalog como informativas, recreadas en cada ejecución | Documentan el modelo para quien lo consulte. `CREATE OR REPLACE` las borra, por eso se agregan al final del notebook | No declararlas; esperar que Databricks las haga cumplir (no lo hace) | `[criterio]` |
| T53 | Dos tiempos de respuesta, desde la recepción y en horas corridas: por muestra (hasta el `Fecha reporte` de cada determinación reportada; indicador principal: % de `EF-GRV` en ≤ 30 h, meta 90 %) y por remisión (hasta el primer reporte, `horas_primera_entrega`, y hasta el último, `horas_entrega_completa`; todas las remisiones pesan igual) | Es la forma en que el análisis de capacidad previo del laboratorio mide el servicio. Por muestra mide cuánto espera cada resultado; por remisión mide cuándo el cliente recibe algo y cuándo recibe todo, sin que una remisión grande pese más | Un solo promedio de horas por determinación (versión anterior): una remisión de muchas muestras domina el promedio | `[negocio]` |

## 5. Calidad

| # | Decisión | Por qué | Alternativa descartada | Fundamento |
|---|---|---|---|---|
| T31 | 50 reglas en SQL (DQ01 a DQ50) de 5 tipos: nulos, unicidad, tipos, coherencia y rango, sobre las tres capas | Cubre lo que pide la guía y agrega rango (fechas en orden, intervalos SCD). Sin otra herramienta | Una librería de calidad de datos; expectations de Lakeflow Declarative Pipelines | `[guía]` componente 5 · `[curso]` semana 9 |
| T32 | Los resultados se agregan a `gold.calidad_resultados` (historial) y `gold.v_calidad_ultima` muestra la última ejecución | Deja historia de cada ejecución y alimenta la página "Calidad de datos" del dashboard | Solo imprimir el resultado en el notebook | `[criterio]` |
| T33 | Dos severidades: `ERROR` (el modelo está roto) y `AVISO` (el registro es dudoso) | No todo incumplimiento justifica detener el pipeline. Una clave repetida duplica cifras; un tenor ilegible solo afecta a una fila | Detener ante cualquier incumplimiento; o no detener nunca | `[criterio]` |
| T34 | La cuarentena es una vista (`silver.cuarentena_determinaciones`) con el motivo de cada fila | Coherente con T11: la fila sigue en Silver y Gold. La vista siempre refleja la última carga y no duplica datos | Una tabla de cuarentena que saca las filas de Silver | `[negocio]` `[criterio]` |
| T35 | Puerta de calidad: la última celda hace `assert_true(count_if(severidad = 'ERROR' AND NOT cumple) = 0, ...)` | Si falla, la celda falla, la tarea `calidad` queda `FAILED` y el job también. Es SQL puro y corre en el warehouse | Un notebook de Python con `raise`; solo registrar sin detener | `[criterio]` |
| T36 | La tarea de calidad corre al final, después de Gold | Varias reglas validan Gold (grano, huérfanos, SCD). Límite aceptado: un `ERROR` no impide que Gold quede con la carga nueva. Mejora: escribir Gold en tablas de trabajo y publicar solo si la puerta pasa | Una tarea de calidad entre cada capa | `[criterio]` |

## 6. Orquestación y optimización

| # | Decisión | Por qué | Alternativa descartada | Fundamento |
|---|---|---|---|---|
| T37 | Un Lakeflow Job con 5 tareas de notebook SQL encadenadas, en el SQL warehouse serverless | Respeta el orden de las capas y se detiene ante un fallo: las tareas siguientes quedan `UPSTREAM_FAILED` | Ejecutar los notebooks a mano | `[guía]` componente 6 |
| T38 | 1 reintento por tarea (a los 60 s), una sola ejecución a la vez, cola activada | Un fallo transitorio del warehouse no tumba el pipeline; dos cargas completas no se pisan | Sin reintentos; ejecuciones en paralelo | `[criterio]` |
| T39 | El job se despliega desde `jobs/pipeline_laboratorio.json` con `tools/desplegar_job.ps1` | La definición vive en el repositorio y el despliegue es idempotente (crea o reemplaza el job por nombre) | Crear el job a mano en la interfaz | `[criterio]` |
| T40 | La prueba de fallo usa un job aparte (`zz_prueba_fallo`) | Demuestra la detención sin romper las capas del proyecto | Romper a propósito una tarea del pipeline real | `[criterio]` |
| T41 | La programación diaria (18:00, America/Bogota) se entrega en pausa | Evita consumir la cuota de Free Edition sin querer. Se activa con un clic | Dejarla activa | `[criterio]` |
| T42 | Liquid clustering en `fact_determinacion` por (`fecha_reporte_sk`, `cliente_sk`), más `OPTIMIZE` y `ANALYZE TABLE` | Son los filtros del dashboard. Con 30.338 filas la tabla cabe en un archivo de 0,3 MB, por eso `OPTIMIZE` no reescribe nada (evidencia en `evidencias/optimizacion.txt`); la decisión prepara el crecimiento. `ANALYZE` da estadísticas al optimizador para los joins | Particionar por fecha: con este volumen genera muchos archivos pequeños | `[guía]` componente 7 · `[dato]` |
| T43 | Sin clustering en las dimensiones ni en `fact_remision` | Son tablas pequeñas (la mayor, `fact_remision`, tiene 1.601 filas); no hay nada que saltar | Clustering en todas las tablas de Gold | `[criterio]` |

## 7. Dashboard

| # | Decisión | Por qué | Alternativa descartada | Fundamento |
|---|---|---|---|---|
| T44 | Dashboard AI/BI creado por código desde `dashboard/dashboard_spec.json` con `dashboard/crear_dashboard.py`. El generador admite parámetros de fecha (`parametros` en el dataset y widget `filtro_parametro_fecha`) | Se puede recrear, revisar y versionar. El generador valida las columnas de cada dataset y que cada consulta corre antes de publicar, y actualiza el dashboard por nombre (idempotente) | Armarlo a mano en la interfaz | `[criterio]` |
| T45 | Las métricas de promedio, mediana y porcentaje leen datasets a nivel de fila: `g_dia_muestra`, `g_muestra` y `g_plazo` (una fila por determinación reportada, de `fact_determinacion`), `g_dia_remision` (una fila por remisión, de `fact_remision`) y `controles_evaluados` (una fila por control evaluado) | El cálculo se hace sobre las filas que quedan después de filtrar por fecha, cliente o método. Promediar valores ya agregados por día daría un promedio de promedios, y una mediana no se puede armar con sumas | Leer la vista agregada y promediar sus promedios | `[criterio]` |
| T46 | Una página por actor (Gerencia, Operativo, Control de calidad) y una de calidad de datos | Cada actor ve sus preguntas; la calidad de datos queda a la vista de todos | Una sola página con todo | `[negocio]` |
| T54 | La página Gerencia tiene dos controles de fecha. "Día" (parámetro `:dia`) mueve solo las tarjetas; por defecto es el último día con reportes. "Rango de fechas" mueve solo los gráficos. El tiempo de respuesta se ubica en el día de reporte | Lo pidió el responsable del laboratorio: las tarjetas sirven para revisar un día y los gráficos para ver la tendencia; con un solo control, uno de los dos usos se pierde. El día de reporte responde "qué se entregó ese día y si salió a tiempo" | Un selector "Fecha de corte" que mostraba el mes que termina ese día en tarjetas y gráficos, con el tiempo en el día de recepción (versión anterior) | `[negocio]` `[criterio]` |
| T55 | El método se corrige en Silver cuando el código de muestra trae una fracción de retalla (`+150` / `-150`) y el libro dice `EF-GRV` (RS12). Se guarda el valor original y una marca | 931 filas de 37 remisiones dejaban de medirse como retalla y entraban al plazo de 30 h; lo detectó el responsable del laboratorio al revisar el dashboard | Corregir a mano en el libro de origen antes de cargar (sigue siendo lo correcto, pero no se puede exigir para cada carga) | `[negocio]` `[dato]` |

## 8. Datos reales y repositorio

| # | Decisión | Por qué |
|---|---|---|
| T47 | El repositorio no contiene datos, credenciales, rutas locales ni capturas con nombres de cliente; el entorno local (`tools/entorno.local.ps1`, con el perfil, el warehouse y las rutas de los libros en `$global:FUENTES`) no se versiona | El repositorio es público |
| T48 | Las constantes del criterio de duplicados se leen de su celda de origen, no se escriben en el código | No quedan en el repositorio y siguen al laboratorio cuando cambien |
| T49 | La demostración del SCD tipo 2 usa un estándar inventado (`STD-DEMO`) | Demuestra el mecanismo sin tocar ni mostrar un estándar real |
| T50 | Las evidencias contienen solo conteos, estados, tiempos y metadatos | Prueban la ejecución sin exponer muestras ni resultados |
