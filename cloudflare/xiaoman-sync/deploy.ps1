# Deploy the xiaoman-sync Cloudflare Worker (KV snapshot + read-only API).
# Requires:
#   $env:CLOUDFLARE_API_TOKEN  account API token (Workers Scripts/KV/Zone edit)
#   $env:XIAOMAN_SYNC_TOKEN    token the phone uses to upload the snapshot
#   $env:XIAOMAN_READ_TOKEN    token Muse uses to read data
param(
  [string]$AccountId = '190b35fa5d43d53dbe617ec2b1123fb2',
  [string]$ZoneId = '211eb7966c96c03bcf3570204aa7c9a0',
  [string]$ScriptName = 'xiaoman-sync',
  [string]$Hostname = 'xm.shijian.bond',
  [string]$KvTitle = 'xiaoman-sync',
  [string]$WorkerFile = (Join-Path $PSScriptRoot 'worker.js')
)

$ErrorActionPreference = 'Stop'
$token = $env:CLOUDFLARE_API_TOKEN
if (-not $token) { throw 'CLOUDFLARE_API_TOKEN is missing' }
if (-not $env:XIAOMAN_SYNC_TOKEN) { throw 'XIAOMAN_SYNC_TOKEN is missing' }
if (-not $env:XIAOMAN_READ_TOKEN) { throw 'XIAOMAN_READ_TOKEN is missing' }
if (-not (Test-Path $WorkerFile)) { throw "worker file not found: $WorkerFile" }

$base = "https://api.cloudflare.com/client/v4/accounts/$AccountId"
$h = @{ Authorization = "Bearer $token" }

function Invoke-CfJson($method, $uri, $bodyObj) {
  $params = @{
    Method = $method
    Uri = $uri
    Headers = $h
    TimeoutSec = 60
    ContentType = 'application/json'
  }
  if ($null -ne $bodyObj) {
    $params.Body = ($bodyObj | ConvertTo-Json -Depth 10 -Compress)
  }
  $r = Invoke-RestMethod @params
  if (-not $r.success) {
    $msg = ($r.errors | ForEach-Object { "$($_.code):$($_.message)" }) -join '; '
    throw "Cloudflare API failed ($method $uri): $msg"
  }
  return $r
}

# 1. KV namespace
$nsList = Invoke-CfJson 'GET' "$base/storage/kv/namespaces?per_page=100" $null
$ns = $nsList.result | Where-Object { $_.title -eq $KvTitle } | Select-Object -First 1
if (-not $ns) {
  $ns = (Invoke-CfJson 'POST' "$base/storage/kv/namespaces" @{ title = $KvTitle }).result
  Write-Output "Created KV namespace: $($ns.id)"
} else {
  Write-Output "Using KV namespace: $($ns.id)"
}
$nsId = $ns.id

# 2. Upload worker script with KV binding (multipart via curl.exe)
$metadata = @{
  main_module = 'worker.js'
  compatibility_date = '2025-01-01'
  bindings = @(@{
    type = 'kv_namespace'
    name = 'XIAOMAN_KV'
    namespace_id = $nsId
  })
} | ConvertTo-Json -Depth 8 -Compress
$metaPath = Join-Path $env:TEMP "$ScriptName.metadata.json"
[System.IO.File]::WriteAllText($metaPath, $metadata, (New-Object System.Text.UTF8Encoding($false)))

$uploadOut = & curl.exe -s -S -m 90 -X PUT `
  "$base/workers/scripts/$ScriptName" `
  -H "Authorization: Bearer $token" `
  -F "metadata=@$metaPath;type=application/json" `
  -F "worker.js=@$WorkerFile;type=application/javascript+module" 2>&1
$uploadText = ($uploadOut | Out-String)
if ($LASTEXITCODE -ne 0) { throw "worker upload failed: $uploadText" }
$upload = $uploadText | ConvertFrom-Json
if (-not $upload.success) {
  $msg = ($upload.errors | ForEach-Object { "$($_.code):$($_.message)" }) -join '; '
  throw "worker upload rejected: $msg"
}
Write-Output "Uploaded worker script: $ScriptName"

# 3. Secrets
foreach ($s in @(
  @{ name = 'SYNC_TOKEN'; text = $env:XIAOMAN_SYNC_TOKEN },
  @{ name = 'READ_TOKEN'; text = $env:XIAOMAN_READ_TOKEN }
)) {
  Invoke-CfJson 'PUT' "$base/workers/scripts/$ScriptName/secrets" @{
    name = $s.name
    text = $s.text
    type = 'secret_text'
  } | Out-Null
  Write-Output "Set secret: $($s.name)"
}

# 4. Custom domain (Workers Custom Domains API)
$domains = Invoke-CfJson 'GET' "$base/workers/domains" $null
$existing = $domains.result | Where-Object { $_.hostname -eq $Hostname -and $_.service -eq $ScriptName } | Select-Object -First 1
if (-not $existing) {
  try {
    $dom = (Invoke-CfJson 'POST' "$base/workers/domains" @{
      hostname = $Hostname
      service = $ScriptName
      environment = 'production'
      zone_id = $ZoneId
    }).result
    Write-Output "Attached custom domain: $Hostname"
  } catch {
    Write-Output "Workers Domains API failed: $($_.Exception.Message)"
    Write-Output "Falling back to DNS record + Worker route..."
    $dnsBase = "https://api.cloudflare.com/client/v4/zones/$ZoneId"
    $dnsList = Invoke-CfJson 'GET' "$dnsBase/dns_records?name=$Hostname" $null
    if (-not ($dnsList.result | Select-Object -First 1)) {
      Invoke-CfJson 'POST' "$dnsBase/dns_records" @{
        type = 'AAAA'
        name = $Hostname
        content = '100::'
        proxied = $true
        ttl = 1
      } | Out-Null
      Write-Output "Created proxied DNS record: $Hostname"
    }
    $routes = Invoke-CfJson 'GET' "$dnsBase/workers/routes" $null
    $routeExists = $routes.result | Where-Object { $_.pattern -eq "$Hostname/*" } | Select-Object -First 1
    if (-not $routeExists) {
      Invoke-CfJson 'POST' "$dnsBase/workers/routes" @{
        pattern = "$Hostname/*"
        script = $ScriptName
      } | Out-Null
      Write-Output "Created worker route: $Hostname/*"
    } else {
      Write-Output "Worker route already exists: $Hostname/*"
    }
  }
} else {
  Write-Output "Custom domain already attached: $Hostname"
}

Write-Output "Done. Worker URL: https://$Hostname"
