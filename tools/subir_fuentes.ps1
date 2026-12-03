# Sube los libros de Excel del laboratorio al volume de Unity Catalog (zona de aterrizaje).
# Es el primer paso de la ingesta: los archivos se copian tal cual, sin abrirlos ni modificarlos.
# El segundo paso es etl/01_bronze.sql, que los lee con read_files(format => 'excel').
#
# Uso (PowerShell, desde la raiz del repositorio):
#     . .\tools\entorno.local.ps1
#     .\tools\subir_fuentes.ps1
#
# Las rutas locales NO estan en el repositorio. Se definen en tools\entorno.local.ps1 (archivo local,
# excluido por .gitignore) como una tabla: nombre en el volume -> ruta local del libro.
#
#     $global:FUENTES = [ordered]@{
#         'captura_remisiones.xlsx'         = '<carpeta>\<libro de recepcion>.xlsx'
#         'bd_ordenes_activo.xlsm'          = '<carpeta>\<libro de resultados activo>.xlsm'
#         'bd_ordenes_anterior.xlsm'        = '<carpeta>\<libro de resultados anterior>.xlsm'
#         'grafico_control_2026.xlsx'       = '<carpeta>\<libro del grafico de control>.xlsx'
#         'duplicados_laboratorio_2026.xlsx' = '<carpeta>\<libro de duplicados>.xlsx'
#     }
#
# Los nombres del volume son fijos: son los que espera etl/01_bronze.sql.

param(
    [string]$Volumen = 'dbfs:/Volumes/laboratorio/bronze/landing'
)

$ErrorActionPreference = 'Stop'

if (-not $global:FUENTES -or $global:FUENTES.Count -eq 0) {
    throw 'Falta $global:FUENTES. Definela en tools\entorno.local.ps1 (ver el encabezado de este script).'
}

& databricks fs mkdir $Volumen   # no falla si la carpeta ya existe

foreach ($destino in $global:FUENTES.Keys) {
    $origen = $global:FUENTES[$destino]
    if (-not (Test-Path -LiteralPath $origen)) {
        throw "No existe el archivo local para '$destino'."
    }
    $tamano = [math]::Round((Get-Item -LiteralPath $origen).Length / 1MB, 1)
    & databricks fs cp $origen "$Volumen/$destino" --overwrite
    if ($LASTEXITCODE -ne 0) {
        throw "Fallo la subida de '$destino' (codigo $LASTEXITCODE)."
    }
    Write-Host ("Subido: {0}  ({1} MB)" -f $destino, $tamano)
}

Write-Host ''
Write-Host "Contenido de $Volumen :"
& databricks fs ls $Volumen
