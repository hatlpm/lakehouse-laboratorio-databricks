# Lanza una ejecucion de un job por nombre, espera a que termine y muestra el estado de cada tarea.
#
# Uso (desde la raiz del proyecto):
#   .\tools\ejecutar_job.ps1                                   # job pipeline_laboratorio
#   .\tools\ejecutar_job.ps1 -Nombre zz_prueba_fallo
#   .\tools\ejecutar_job.ps1 -Salida evidencias\ejecucion.txt  # ademas guarda el informe en un archivo
#
# Codigo de salida: 0 si la ejecucion termina en SUCCESS; 1 en cualquier otro caso.
# El informe muestra solo estados, tiempos y mensajes de error; nunca filas de datos.

param(
    [string]$Nombre = 'pipeline_laboratorio',
    [int]$TimeoutMin = 60,
    [int]$IntervaloSeg = 10,
    [string]$Salida
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'entorno.local.ps1')

function Invoke-Dbx {
    $ErrorActionPreference = 'Continue'
    $salidaCli = & databricks @args
    if ($LASTEXITCODE -ne 0) { throw ('Fallo el comando: databricks ' + ($args[0..1] -join ' ')) }
    return ($salidaCli -join "`n")
}

function Format-Hora([long]$Ms) {
    if ($Ms -le 0) { return '-' }
    return [DateTimeOffset]::FromUnixTimeMilliseconds($Ms).ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss')
}

function Format-Duracion([long]$Inicio, [long]$Fin) {
    if ($Inicio -le 0 -or $Fin -le 0) { return '-' }
    $s = [math]::Round(($Fin - $Inicio) / 1000)
    return ('{0}m {1:00}s' -f [math]::Floor($s / 60), ($s % 60))
}

function Get-Estado($Objeto) {
    $r = $Objeto.state.result_state
    if ($r) { return $r } else { return $Objeto.state.life_cycle_state }
}

# --- 1. Buscar el job por nombre ---
$lista = Invoke-Dbx jobs list --name $Nombre -o json
$existentes = @()
if ($lista.Trim()) { $existentes = @($lista | ConvertFrom-Json | ForEach-Object { $_ } | Where-Object { $_.job_id }) }
if ($existentes.Count -eq 0) { throw "No existe un job llamado '$Nombre'. Despliegalo primero con tools\desplegar_job.ps1." }
$jobId = $existentes[0].job_id

# --- 2. Lanzar la ejecucion sin esperar ---
$runId = (Invoke-Dbx jobs run-now $jobId --no-wait -o json | ConvertFrom-Json).run_id
Write-Host "Ejecucion lanzada: job '$Nombre' (job_id $jobId), run_id $runId. En la interfaz: /jobs/$jobId/runs/$runId"

# --- 3. Esperar a que termine ---
$finales = @('TERMINATED', 'SKIPPED', 'INTERNAL_ERROR')
$limite = (Get-Date).AddMinutes($TimeoutMin)
do {
    Start-Sleep -Seconds $IntervaloSeg
    $run = Invoke-Dbx jobs get-run $runId -o json | ConvertFrom-Json
    $avance = @($run.tasks | Sort-Object start_time | ForEach-Object { $_.task_key + '=' + (Get-Estado $_) }) -join '  '
    Write-Host ((Get-Date).ToString('HH:mm:ss') + '  ' + $run.state.life_cycle_state + '  ' + $avance)
    if ((Get-Date) -gt $limite) { throw "La ejecucion no termino en $TimeoutMin minutos (run_id $runId)." }
} while ($finales -notcontains $run.state.life_cycle_state)

# --- 4. Informe por tarea ---
$filas = foreach ($t in @($run.tasks)) {
    $mensaje = ''
    if ((Get-Estado $t) -notin @('SUCCESS')) {
        $mensaje = [string]$t.state.state_message
        if ($t.state.result_state -eq 'FAILED') {
            try {
                $out = Invoke-Dbx jobs get-run-output $t.run_id -o json | ConvertFrom-Json
                if ($out.error) { $mensaje = [string]$out.error }
            } catch { }
        }
        $mensaje = ($mensaje -replace '\s+', ' ').Trim()
        if ($mensaje.Length -gt 160) { $mensaje = $mensaje.Substring(0, 160) + '...' }
    }
    [pscustomobject]@{
        tarea      = $t.task_key
        depende_de = (@($t.depends_on | ForEach-Object { $_.task_key }) -join ',')
        ciclo      = $t.state.life_cycle_state
        resultado  = $t.state.result_state
        intento    = $t.attempt_number
        inicio     = Format-Hora $t.start_time
        duracion   = Format-Duracion $t.start_time $t.end_time
        mensaje    = $mensaje
    }
}
$filas = @($filas | Sort-Object { if ($_.inicio -eq '-') { 'z' } else { $_.inicio } }, tarea)

$global = Get-Estado $run
$informe = @()
$informe += "Job: $Nombre (job_id $jobId)   Ejecucion: run_id $runId   Interfaz: /jobs/$jobId/runs/$runId"
$informe += 'Inicio: ' + (Format-Hora $run.start_time) + '   Fin: ' + (Format-Hora $run.end_time) + '   Duracion total: ' + (Format-Duracion $run.start_time $run.end_time)
$informe += ''
$informe += ($filas | Format-Table -AutoSize -Wrap | Out-String -Width 250).Trim("`r", "`n")
$informe += ''
$informe += "RESULTADO GLOBAL: $global" + $(if ($run.state.state_message) { ' - ' + $run.state.state_message } else { '' })

$informe | ForEach-Object { Write-Host $_ }
if ($Salida) {
    $rutaSalida = if ([System.IO.Path]::IsPathRooted($Salida)) { $Salida } else { Join-Path (Get-Location) $Salida }
    $carpetaSalida = Split-Path $rutaSalida -Parent
    if (-not (Test-Path $carpetaSalida)) { New-Item -ItemType Directory -Path $carpetaSalida | Out-Null }
    [System.IO.File]::WriteAllText($rutaSalida,(($informe -join "`r`n") + "`r`n"), (New-Object System.Text.UTF8Encoding $false))
    Write-Host "Informe guardado en $Salida"
}

if ($global -eq 'SUCCESS') { exit 0 } else { exit 1 }
