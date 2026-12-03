# Despliega el job de Lakeflow Jobs del pipeline del laboratorio.
#
#   1. Importa (sobrescribiendo) los notebooks de ddl, etl y calidad al workspace:
#      /Workspace/Users/<usuario>/proyecto-final-bootcamp/<carpeta>/<notebook>
#   2. Lee jobs/pipeline_laboratorio.json y reemplaza los marcadores
#      __RUTA_WORKSPACE__ y __WAREHOUSE_ID__.
#   3. Busca el job por nombre: si existe lo reemplaza (jobs reset); si no, lo crea (jobs create).
#      Ejecutarlo dos veces deja el mismo job (idempotente).
#
# Uso (desde la raiz del proyecto):
#   .\tools\desplegar_job.ps1                          # job completo: 5 tareas
#   .\tools\desplegar_job.ps1 -Tareas bronze,silver    # version reducida, solo esas tareas
#
# Con -Tareas, si una tarea depende de otra que queda fuera, hereda las dependencias de esta,
# de modo que el orden de la cadena se respeta.

param(
    [string[]]$Tareas,
    [string]$Definicion = (Join-Path $PSScriptRoot '..\jobs\pipeline_laboratorio.json'),
    [string[]]$Carpetas = @('ddl', 'etl', 'calidad', 'demo')
)

$ErrorActionPreference = 'Stop'
$raiz = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
. (Join-Path $PSScriptRoot 'entorno.local.ps1')
if (-not $env:DBX_WAREHOUSE_ID) { throw 'Falta la variable DBX_WAREHOUSE_ID (tools\entorno.local.ps1).' }

# Ejecuta el CLI y devuelve su salida estandar como un solo texto. Falla si el CLI falla.
function Invoke-Dbx {
    $ErrorActionPreference = 'Continue'
    $salida = & databricks @args
    if ($LASTEXITCODE -ne 0) { throw ('Fallo el comando: databricks ' + ($args[0..1] -join ' ')) }
    return ($salida -join "`n")
}

# Escribe un JSON en un archivo temporal UTF-8 sin BOM y devuelve su ruta.
function Write-JsonTemporal([object]$Objeto) {
    $ruta = [System.IO.Path]::GetTempFileName()
    $texto = $Objeto | ConvertTo-Json -Depth 30
    [System.IO.File]::WriteAllText($ruta, $texto, (New-Object System.Text.UTF8Encoding $false))
    return $ruta
}

# --- 1. Carpeta del proyecto en el workspace ---
$usuario = (Invoke-Dbx current-user me -o json | ConvertFrom-Json).userName
$base = "/Workspace/Users/$usuario/proyecto-final-bootcamp"
Invoke-Dbx workspace mkdirs $base | Out-Null

# --- 2. Importar notebooks (formato fuente; la extension .sql se quita al importar) ---
foreach ($carpeta in $Carpetas) {
    $local = Join-Path $raiz $carpeta
    if (-not (Test-Path $local)) { Write-Warning "No existe la carpeta local '$carpeta'; se omite."; continue }
    $destino = "$base/" + ($carpeta -replace '\\', '/')
    Invoke-Dbx workspace mkdirs $destino | Out-Null
    Invoke-Dbx workspace import-dir $local $destino --overwrite | Out-Null
    $n = @(Get-ChildItem $local -Recurse -File).Count
    Write-Host "Importada la carpeta '$carpeta' ($n archivos)."
}

# --- 3. Definicion del job con los marcadores reemplazados ---
$texto = Get-Content $Definicion -Raw -Encoding UTF8
$texto = $texto.Replace('__RUTA_WORKSPACE__', $base).Replace('__WAREHOUSE_ID__', $env:DBX_WAREHOUSE_ID)
$job = $texto | ConvertFrom-Json

# --- 4. Version reducida (-Tareas) ---
if ($Tareas) {
    $Tareas = @($Tareas | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $todas = @{}
    foreach ($t in $job.tasks) { $todas[$t.task_key] = $t }
    $desconocidas = @($Tareas | Where-Object { -not $todas.ContainsKey($_) })
    if ($desconocidas.Count -gt 0) {
        throw ('Tareas desconocidas: ' + ($desconocidas -join ', ') + '. Validas: ' + (@($job.tasks.task_key) -join ', '))
    }
    # Dependencias efectivas: si una dependencia queda fuera, se usan las suyas (recursivo).
    function Get-Dependencias([string]$Clave) {
        $resultado = @()
        $t = $todas[$Clave]
        if ($t.PSObject.Properties['depends_on']) {
            foreach ($d in $t.depends_on) {
                if ($Tareas -contains $d.task_key) { $resultado += $d.task_key }
                else { $resultado += Get-Dependencias $d.task_key }
            }
        }
        return $resultado
    }
    $seleccion = @($job.tasks | Where-Object { $Tareas -contains $_.task_key })
    foreach ($t in $seleccion) {
        $deps = @(Get-Dependencias $t.task_key | Select-Object -Unique)
        if ($t.PSObject.Properties['depends_on']) { $t.PSObject.Properties.Remove('depends_on') }
        if ($deps.Count -gt 0) {
            $lista = @($deps | ForEach-Object { [pscustomobject]@{ task_key = $_ } })
            $t | Add-Member -NotePropertyName depends_on -NotePropertyValue $lista
        }
    }
    $job.tasks = $seleccion
}

# Cada tarea debe tener su notebook en el proyecto local.
foreach ($t in $job.tasks) {
    $relativa = $t.notebook_task.notebook_path.Substring($base.Length + 1)
    $archivo = Join-Path $raiz (($relativa -replace '/', '\') + '.sql')
    if (-not (Test-Path $archivo)) {
        throw "La tarea '$($t.task_key)' usa '$relativa.sql', que no existe. Despliega con -Tareas solo las que ya existen."
    }
}

# --- 5. Crear o reemplazar el job (busqueda por nombre) ---
$lista = Invoke-Dbx jobs list --name $job.name -o json
$existentes = @()
# ForEach-Object desarma el arreglo: en PowerShell 5.1 ConvertFrom-Json devuelve '[]' como un solo objeto.
if ($lista.Trim()) { $existentes = @($lista | ConvertFrom-Json | ForEach-Object { $_ } | Where-Object { $_.job_id }) }
if ($existentes.Count -gt 1) { Write-Warning "Hay $($existentes.Count) jobs llamados '$($job.name)'; se actualiza el primero." }

$tmp = $null
try {
    if ($existentes.Count -ge 1) {
        $jobId = $existentes[0].job_id
        $tmp = Write-JsonTemporal ([pscustomobject]@{ job_id = $jobId; new_settings = $job })
        Invoke-Dbx jobs reset --json "@$tmp" | Out-Null
        $accion = 'actualizado (jobs reset)'
    } else {
        $tmp = Write-JsonTemporal $job
        $jobId = (Invoke-Dbx jobs create --json "@$tmp" -o json | ConvertFrom-Json).job_id
        $accion = 'creado (jobs create)'
    }
} finally {
    if ($tmp) { Remove-Item $tmp -ErrorAction SilentlyContinue }
}

Write-Host ''
Write-Host "Job '$($job.name)' $accion. job_id = $jobId  (en la interfaz: /jobs/$jobId)"
Write-Host ('Tareas: ' + (@($job.tasks | ForEach-Object {
    $d = if ($_.PSObject.Properties['depends_on']) { ' <- ' + (@($_.depends_on.task_key) -join ',') } else { '' }
    $_.task_key + $d
}) -join ' | '))
if ($job.PSObject.Properties['schedule']) {
    Write-Host ('Programacion: ' + $job.schedule.quartz_cron_expression + ' ' + $job.schedule.timezone_id + ' (' + $job.schedule.pause_status + ')')
}
