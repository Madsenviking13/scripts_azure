<#
.SYNOPSIS
    Relatório completo de utilização de memória em VMs Azure
.DESCRIPTION
    Analisa o uso de memória de todas as VMs em todas as subscriptions
    Gera relatório com VMs desligadas e com alto uso de memória
.NOTES
    Versão: 5.0 (Totalmente corrigida)
    Data: $(Get-Date -Format 'yyyy-MM-dd')
#>

# Configurações
$outputPath = "VMMemoryReport_$(Get-Date -Format 'yyyyMMdd_HHmmss').csv"
$errorLogPath = "VMMemoryErrors_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
$memoryThreshold = 90 # Limite para alerta de uso alto de memória (%)
$daysToAnalyze = 30 # Período de análise em dias
$timeoutPerSubscription = 300 # segundos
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

# Função corrigida para obter informações de tamanho da VM
function Get-VMSizeInfo {
    param (
        [string]$vmSizeName,
        [string]$vmLocation
    )
    
    try {
        $sku = Get-AzComputeResourceSku -Location $vmlocation | Where-Object {
            $_.ResourceType -eq 'virtualMachines' -and 
            #$_.Locations -contains $vmLocation -and
            $_.Name -eq $vmSizeName
        } | Select-Object -First 1

        if (-not $sku) {
            throw "SKU não encontrada"
        }

        $memoryGB = Write-Output ($sku.Capabilities | Where-Object { $_.Name -eq 'MemoryGB' }).value
        return [PSCustomObject]@{
                Name = $vmSizeName
                MemoryInMB = [math]::Round([double]::Parse($memoryGB.ToString()) * 1024, 2)
        }
        #$memoryMB = [math]::Round($memoryGB * 1024, 2)

        #return [PSCustomObject]@{
        #    Name = $vmSizeName
        #    MemoryInMB = $memoryMB
        #}
    }
    catch {
        Write-Host "  AVISO: Não foi possível obter memória para $vmSizeName em $vmLocation" -ForegroundColor Yellow
        return $null
    }
}

# Função para processar uma VM
function Process-VM {
    param (
        $vm,
        $subscription
    )
    
    $vmStartTime = Get-Date
    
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
                TotalMemoryMB = "VM DESLIGADA"
                AvailableMemoryMB = "VM DESLIGADA"
                MemoryUsagePercent = "VM DESLIGADA"
                AnalysisPeriod = "$daysToAnalyze days"
                Timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
                Observation = "VM desligada"
                ProcessingTime = "$((Get-Date) - $vmStartTime)"
            }
        }
        
        # Obter informações do tamanho da VM (forma corrigida)
        $vmSizeInfo = Get-VMSizeInfo -vmSizeName $vm.HardwareProfile.VmSize -vmLocation $vm.Location
        
        if (-not $vmSizeInfo) {
            throw "Não foi possível obter informações de memória para o tamanho da VM"
        }
        
        $totalMemoryMB = $vmSizeInfo.MemoryInMB
        
        # Obter métricas de memória disponível (em bytes)
        $metricsParams = @{
            ResourceId      = $vm.Id
            MetricName      = "Available Memory Bytes"
            TimeGrain       = [TimeSpan]::FromHours(1)
            StartTime       = (Get-Date).AddDays(-$daysToAnalyze).ToUniversalTime()
            EndTime         = (Get-Date).ToUniversalTime()
            WarningAction   = 'SilentlyContinue'
            ErrorAction     = 'Stop'
        }

        $metricsMem = Get-AzMetric @metricsParams -AggregationType Average
        
        # Converter memória disponível para MB e calcular média
        $availableMemoryMB = [math]::Round(($metricsMem.Data.Average | Measure-Object -Average).Average / 1MB, 2)
        
        # Calcular percentual de uso de memória
        if ($totalMemoryMB -gt 0) {
            $memoryUsagePercent = [math]::Round((($totalMemoryMB - $availableMemoryMB) / $totalMemoryMB * 100), 2)
        } else {
            $memoryUsagePercent = 0
        }
        
        # Determinar observação
        $observation = if ($memoryUsagePercent -gt $memoryThreshold) { 
            "Uso ALTO de memória ($memoryUsagePercent% > $memoryThreshold%)" 
        } elseif ($memoryUsagePercent -gt '40' -and $memoryUsagePercent -le $memoryThreshold ) { 
            "Uso normal de memória ($memoryUsagePercent%)" 
        } else { "Uso baixo da memória ($memoryUsagePercent%)" }
        
        return [PSCustomObject]@{
            SubscriptionName = $subscription.Name
            SubscriptionID = $subscription.Id
            VMName = $vm.Name
            VMID = $vm.Id
            ResourceGroup = $vm.ResourceGroupName
            Location = $vm.Location
            VMSize = $vm.HardwareProfile.VmSize
            Status = $status
            TotalMemoryMB = $totalMemoryMB
            AvailableMemoryMB = $availableMemoryMB
            MemoryUsagePercent = $memoryUsagePercent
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
            TotalMemoryMB = "ERRO"
            AvailableMemoryMB = "ERRO"
            MemoryUsagePercent = "ERRO"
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
        
        # Obter todas as VMs
        try {
            $vms = Get-AzVM -Status -ErrorAction Stop
        }
        catch {
            # Tentar alternativa se falhar
            $vms = Get-AzResource -ResourceType "Microsoft.Compute/virtualMachines" | 
                   Get-AzVM -Status -ErrorAction SilentlyContinue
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
            Write-Host "  Processando VM $($vm.Name) ($vmCount de $($vms.Count))" -ForegroundColor Gray
            
            $vmResult = Process-VM -vm $vm -subscription $subscription
            $subResults += $vmResult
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
        Location, VMSize, Status, TotalMemoryMB, AvailableMemoryMB, MemoryUsagePercent,
        Observation, ProcessingTime, Timestamp
    
    $reportData | Export-Csv -Path $outputPath -NoTypeInformation -Encoding UTF8
    
    # Log de erros
    if ($subscriptionErrors.Count -gt 0) {
        $subscriptionErrors | Export-Csv -Path $errorLogPath -NoTypeInformation -Encoding UTF8
    }
    
    # Resumo final
    $totalDuration = (Get-Date) - $scriptStartTime
    $stoppedVMs = ($globalResults | Where-Object { $_.Observation -eq "VM desligada" }).Count
    $highMemoryVMs = ($globalResults | Where-Object { $_.Observation -like "Uso ALTO*" }).Count
    $errorVMs = ($globalResults | Where-Object { $_.Observation -like "Erro:*" }).Count
    
    Write-Host "`nRELATÓRIO FINAL" -ForegroundColor Green
    Write-Host "Tempo total de execução: $($totalDuration.ToString('hh\:mm\:ss'))"
    Write-Host "Subscriptions processadas com sucesso: $successCount/$($subscriptions.Count)"
    Write-Host "Total de VMs analisadas: $totalVMsProcessed"
    Write-Host "- VMs desligadas: $stoppedVMs"
    Write-Host "- VMs com uso ALTO de memória (>$memoryThreshold%): $highMemoryVMs"
    Write-Host "- VMs com erro: $errorVMs"
    
    if ($subscriptionErrors.Count -gt 0) {
        Write-Host "`nERROS REGISTRADOS ($($subscriptionErrors.Count)):" -ForegroundColor Red
        $subscriptionErrors | Format-Table -AutoSize
        Write-Host "Log de erros salvo em: $errorLogPath" -ForegroundColor Yellow
    }
    
    Write-Host "Relatório principal salvo em: $outputPath" -ForegroundColor Cyan
    
    # Sugestão de ação para VMs com uso alto
    if ($highMemoryVMs -gt 0) {
        Write-Host "`nSUGESTÃO: Verifique as seguintes VMs com uso alto de memória:" -ForegroundColor Magenta
        $globalResults | Where-Object { $_.Observation -like "Uso ALTO*" } | 
            Select-Object SubscriptionName, SubscriptionID, VMName, VMID, ResourceGroup, MemoryUsagePercent, VMSize, Location | 
            Sort-Object MemoryUsagePercent -Descending | 
            Format-Table -AutoSize
    }
}