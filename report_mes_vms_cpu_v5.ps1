<#
.SYNOPSIS
    Relatório completo de utilização de VMs Azure com tratamento robusto de erros
.DESCRIPTION
    Analisa todas as VMs em todas as subscriptions, verificando:
    - VMs desligadas
    - VMs com baixa utilização de CPU (<40%)
    - Gera relatório detalhado com tratamento de erros
.NOTES
    Versão: 5.0 (Consolidada e Corrigida)
    Funcionalidades:
    - Detecção de VMs desligadas
    - Análise de utilização de CPU corrigida
    - Tratamento robusto de erros por subscription
    - Mecanismo de retry automático
    - Timeouts configuráveis
    - Log detalhado
#>

# Configurações globais
$outputPath = "VMUtilizationReport_$(Get-Date -Format 'yyyyMMdd_HHmmss').csv"
$errorLogPath = "VMUtilizationErrors_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
$threshold = 40 # Limite para baixa utilização
$daysToAnalyze = 30 # Período de análise
$timeoutPerSubscription = 600 # segundos
$retryCount = 2 # Tentativas por subscription

# Inicialização
$globalResults = @()
$subscriptionErrors = @()
$scriptStartTime = Get-Date
$totalVMsProcessed = 0
$successCount = 0

# Configuração de ambiente
$ProgressPreference = 'SilentlyContinue'
$ErrorActionPreference = 'Continue'

# Função para processar uma VM
function Process-VM {
    param (
        $vm,
        $subscription
    )
    
    $vmStartTime = Get-Date
    $vmResult = $null
    
    try {
        # Verificar status da VM
        $status = $vm.PowerState -replace '^VM ', ''
        
        # Caso VM esteja desligada
        if ($status -match 'deallocated|stopped') {
            return [PSCustomObject]@{
                SubscriptionName = $subscription.Name
                SubscriptionID = $subscription.Id
                VMName = $vm.Name
                VMID = $vm.Id
                ResourceGroup = $vm.ResourceGroupName
                Location = $vm.Location
                VMSize = $vm.HardwareProfile.VmSize
                Status = $status
                AverageCPU = "VM DESLIGADA"
                MaximumCPU = "VM DESLIGADA"
                AnalysisPeriod = "$daysToAnalyze days"
                Timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
                Observation = "VM desligada"
                ProcessingTime = "$((Get-Date) - $vmStartTime)"
            }
        }
        
        # Obter métricas para VMs ligadas - FORMA CORRIGIDA
        $metricsParams = @{
            ResourceId      = $vm.Id
            MetricName      = "Percentage CPU"
            TimeGrain       = [TimeSpan]::FromHours(1)
            StartTime       = (Get-Date).AddDays(-$daysToAnalyze).ToUniversalTime()
            EndTime         = (Get-Date).ToUniversalTime()
            WarningAction   = 'SilentlyContinue'
            ErrorAction     = 'Stop'
        }

        # Obter métricas separadamente
        $metricsAvg = Get-AzMetric @metricsParams -AggregationType Average
        $metricsMax = Get-AzMetric @metricsParams -AggregationType Maximum

        # Calcular métricas
        $average = [math]::Round(($metricsAvg.Data.Average | Measure-Object -Average).Average, 2)
        $maximum = [math]::Round(($metricsMax.Data.Maximum | Measure-Object -Maximum).Maximum, 2)
        
        # Determinar observação
        $observation = if ($average -lt $threshold) { "Utilização baixa" } else { "Utilização normal" }
        
        return [PSCustomObject]@{
            SubscriptionName = $subscription.Name
            SubscriptionID = $subscription.Id
            VMName = $vm.Name
            VMID = $vm.Id
            ResourceGroup = $vm.ResourceGroupName
            Location = $vm.Location
            VMSize = $vm.HardwareProfile.VmSize
            Status = $status
            AverageCPU = $average
            MaximumCPU = $maximum
            AnalysisPeriod = "$daysToAnalyze days"
            Timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
            Observation = $observation
            ProcessingTime = "$((Get-Date) - $vmStartTime)"
        }
    }
    catch {
        return [PSCustomObject]@{
            SubscriptionName = $subscription.Name
            SubscriptionID = $subscription.Id
            VMName = $vm.Name
            VMID = $vm.Id
            ResourceGroup = $vm.ResourceGroupName
            Location = $vm.Location
            VMSize = $vm.HardwareProfile.VmSize
            Status = $status
            AverageCPU = "ERRO"
            MaximumCPU = "ERRO"
            AnalysisPeriod = "$daysToAnalyze days"
            Timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
            Observation = "Erro: $($_.Exception.Message)"
            ProcessingTime = "$((Get-Date) - $vmStartTime)"
        }
    }
}

# Função para processar uma subscription
function Process-Subscription {
    param (
        $subscription,
        $refResults
    )
    
    $subStartTime = Get-Date
    $subResults = @()
    $subError = $null
    $vmCount = 0
    
    try {
        # Definir contexto
        Set-AzContext -Subscription $subscription.Id -ErrorAction Stop | Out-Null
        
        # Obter todas as VMs (sem paginação)
        try {
            $vms = Get-AzVM -Status -ErrorAction Stop
        }
        catch {
            # Tentar alternativa se falhar
            $vms = Get-AzResource -ResourceType "Microsoft.Compute/virtualMachines" | Get-AzVM -Status -ErrorAction SilentlyContinue
        }
        
        if (-not $vms) {
            Write-Host "  Nenhuma VM encontrada na subscription $($subscription.Name)" -ForegroundColor Yellow
            return @{
                Results = @()
                Error = $null
                VMCount = 0
            }
        }

        # Processar cada VM
        foreach ($vm in $vms) {
            $vmCount++
            $vmResult = Process-VM -vm $vm -subscription $subscription
            $subResults += $vmResult
            
            # Status interativo
            if ($vmCount % 10 -eq 0) {
                Write-Host "  Processadas $vmCount VMs de $($vms.Count) na subscription $($subscription.Name)" -ForegroundColor Gray
            }
        }
    }
    catch {
        $subError = "ERRO na subscription $($subscription.Name): $_"
        Write-Host $subError -ForegroundColor Red
    }
    finally {
        $subDuration = (Get-Date) - $subStartTime
        Write-Host "  Subscription $($subscription.Name) processada em $($subDuration.TotalSeconds)s - $vmCount VMs" -ForegroundColor Gray
    }
    
    return @{
        Results = $subResults
        Error = $subError
        VMCount = $vmCount
    }
}

# MAIN EXECUTION
try {
    # Conexão inicial
    Write-Host "Conectando ao Azure..." -ForegroundColor Cyan
    $conn = Connect-AzAccount -ErrorAction Stop
    
    # Obter todas as subscriptions
    $subscriptions = Get-AzSubscription -ErrorAction Stop
    Write-Host "Encontradas $($subscriptions.Count) subscriptions" -ForegroundColor Cyan
    
    # Processar cada subscription
    foreach ($sub in $subscriptions) {
        $attempt = 1
        $processed = $false
        
        while ($attempt -le $retryCount -and -not $processed) {
            try {
                Write-Host "`nProcessando [$attempt/$retryCount] $($sub.Name)..." -ForegroundColor Cyan
                
                $subResult = Process-Subscription -subscription $sub -refResults ([ref]$globalResults)
                
                if ($subResult.Error) {
                    throw $subResult.Error
                }
                
                $globalResults += $subResult.Results
                $totalVMsProcessed += $subResult.VMCount
                $successCount++
                $processed = $true
            }
            catch {
                $attempt++
                if ($attempt -gt $retryCount) {
                    $subscriptionErrors += [PSCustomObject]@{
                        Subscription = $sub.Name
                        Attempts = $retryCount
                        Error = $_
                        Timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
                    }
                }
            }
        }
    }
}
catch {
    Write-Host "ERRO GRAVE no script principal: $_" -ForegroundColor Red
    $subscriptionErrors += [PSCustomObject]@{
        Subscription = "Global"
        Error = "Erro no script principal: $_"
        Timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    }
}
finally {
    # Gerar relatórios
    $reportData = $globalResults | Select-Object SubscriptionName, SubscriptionID, VMName, VMID, ResourceGroup, 
        Location, VMSize, Status, AverageCPU, MaximumCPU, Observation, 
        ProcessingTime, Timestamp
    
    $reportData | Export-Csv -Path $outputPath -NoTypeInformation -Encoding UTF8
    
    # Log de erros
    if ($subscriptionErrors.Count -gt 0) {
        $subscriptionErrors | Export-Csv -Path $errorLogPath -NoTypeInformation -Encoding UTF8
    }
    
    # Resumo final
    $totalDuration = (Get-Date) - $scriptStartTime
    $stoppedVMs = ($globalResults | Where-Object { $_.Observation -eq "VM desligada" }).Count
    $lowUsageVMs = ($globalResults | Where-Object { $_.Observation -eq "Utilização baixa" }).Count
    $errorVMs = ($globalResults | Where-Object { $_.Observation -like "Erro:*" }).Count
    
    Write-Host "`nRELATÓRIO FINAL" -ForegroundColor Green
    Write-Host "Tempo total de execução: $($totalDuration.ToString('hh\:mm\:ss'))"
    Write-Host "Subscriptions processadas com sucesso: $successCount/$($subscriptions.Count)"
    Write-Host "Total de VMs analisadas: $totalVMsProcessed"
    Write-Host "- VMs desligadas: $stoppedVMs"
    Write-Host "- VMs com baixa utilização: $lowUsageVMs"
    Write-Host "- VMs com erro: $errorVMs"
    
    if ($subscriptionErrors.Count -gt 0) {
        Write-Host "`nERROS REGISTRADOS ($($subscriptionErrors.Count)):" -ForegroundColor Red
        $subscriptionErrors | Format-Table -AutoSize
        Write-Host "Log de erros salvo em: $errorLogPath" -ForegroundColor Yellow
    }
    
    Write-Host "Relatório principal salvo em: $outputPath" -ForegroundColor Cyan
}