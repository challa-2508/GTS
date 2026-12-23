[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)]
  [ValidateSet('I CONFIRM THIS IS A DISPOSABLE LOCAL DATABASE')]
  [string]$ConfirmDisposableDatabase
)

$ErrorActionPreference = 'Stop'
$databaseUrl = $env:GTS_BOOTSTRAP_TEST_DATABASE_URL
if ([string]::IsNullOrWhiteSpace($databaseUrl)) {
  throw 'Set GTS_BOOTSTRAP_TEST_DATABASE_URL without printing it.'
}

try {
  $databaseUri = [System.Uri]::new($databaseUrl)
} catch {
  throw 'GTS_BOOTSTRAP_TEST_DATABASE_URL is not a valid PostgreSQL URL.'
}

if ($databaseUri.Scheme -notin @('postgres', 'postgresql') -or
    $databaseUri.DnsSafeHost -ne '127.0.0.1' -or
    -not [string]::IsNullOrWhiteSpace($databaseUri.Query) -or
    -not [string]::IsNullOrWhiteSpace($databaseUri.Fragment)) {
  throw 'Use the configured local Supabase PostgreSQL endpoint without URL options.'
}

$databaseName = [System.Uri]::UnescapeDataString(
  $databaseUri.AbsolutePath.TrimStart('/')
)
if ($databaseName -ne 'postgres') {
  throw 'The concurrency test only accepts the local Supabase postgres database.'
}

$configPath = [System.IO.Path]::GetFullPath(
  (Join-Path $PSScriptRoot '..\..\config.toml')
)
if (-not (Test-Path -LiteralPath $configPath)) {
  throw 'The workspace Supabase config is missing; database identity cannot be verified.'
}
$configText = Get-Content -Raw -LiteralPath $configPath
$projectMatch = [regex]::Match(
  $configText,
  '(?m)^\s*project_id\s*=\s*"([A-Za-z0-9_-]+)"\s*$'
)
if (-not $projectMatch.Success) {
  throw 'The workspace Supabase project ID cannot be verified.'
}
$projectId = $projectMatch.Groups[1].Value
if ($projectId -ne 'gts-bootstrap-disposable') {
  throw 'Refusing to run: the Supabase project ID must be exactly gts-bootstrap-disposable.'
}

$expectedDatabasePort = 54322
$databaseSection = [regex]::Match(
  $configText,
  '(?ms)^\[db\]\s*(.*?)(?=^\[|\z)'
)
if ($databaseSection.Success) {
  $portMatch = [regex]::Match(
    $databaseSection.Groups[1].Value,
    '(?m)^\s*port\s*=\s*(\d+)\s*$'
  )
  if ($portMatch.Success) {
    $expectedDatabasePort = [int]$portMatch.Groups[1].Value
  }
}
if ($databaseUri.Port -ne $expectedDatabasePort) {
  throw 'The URL port does not match the workspace local database port.'
}

$dockerCommand = Get-Command docker -ErrorAction SilentlyContinue
if ($null -eq $dockerCommand) {
  throw 'Docker is required to verify the local Supabase database container.'
}
$dockerPath = $dockerCommand.Source
$dockerContextName = & $dockerPath context show 2>$null
if ($LASTEXITCODE -ne 0 -or $null -eq $dockerContextName) {
  throw 'The active Docker context cannot be verified.'
}
$dockerContextName = (($dockerContextName | Out-String).Trim())
$dockerContextEndpoint = & $dockerPath context inspect `
  --format '{{.Endpoints.docker.Host}}' `
  $dockerContextName 2>$null
if ($LASTEXITCODE -ne 0 -or $null -eq $dockerContextEndpoint) {
  throw 'The active Docker endpoint cannot be verified.'
}
$dockerContextEndpoint = (($dockerContextEndpoint | Out-String).Trim())
$localDockerEndpointPattern = '^npipe:/{2,4}\./pipe/[A-Za-z0-9._-]+$'
if ($dockerContextEndpoint -notmatch $localDockerEndpointPattern -or
    (-not [string]::IsNullOrWhiteSpace($env:DOCKER_HOST) -and
      $env:DOCKER_HOST -ne $dockerContextEndpoint)) {
  throw 'Only the verified local Windows Docker Desktop endpoint is allowed.'
}
$databaseContainer = 'supabase_db_' + $projectId
$dockerInspectFormat = '{{.Id}}|{{.Image}}|{{.State.Running}}|{{.Config.Image}}|{{range .NetworkSettings.Networks}}{{.IPAddress}},{{end}}|{{range $binding := index .NetworkSettings.Ports "5432/tcp"}}{{$binding.HostIp}}:{{$binding.HostPort}},{{end}}'
$containerDetails = & $dockerPath inspect `
  --format $dockerInspectFormat `
  $databaseContainer 2>$null
if ($LASTEXITCODE -ne 0 -or $null -eq $containerDetails) {
  throw 'The workspace Supabase database container could not be verified.'
}
$containerFields = (($containerDetails | Out-String -Width 4096).Trim()).Split('|')
if ($containerFields.Count -ne 6 -or
    $containerFields[0] -notmatch '^(sha256:)?[0-9a-f]{64}$' -or
    $containerFields[1] -notmatch '^sha256:[0-9a-f]{64}$' -or
    $containerFields[2].ToLowerInvariant() -ne 'true' -or
    $containerFields[3] -notmatch '(^|/)supabase/postgres(:|@)') {
  throw 'The expected running Supabase PostgreSQL container identity was not verified.'
}
$databaseContainerId = $containerFields[0]
$databaseImageId = $containerFields[1]
$databaseImageReference = $containerFields[3]
$expectedPortBindingPattern =
  '^(127\.0\.0\.1|0\.0\.0\.0):' + [regex]::Escape([string]$expectedDatabasePort) + '$'
$localPortBindings = @(
  $containerFields[5].Split(',') |
    Where-Object { $_ -match $expectedPortBindingPattern }
)
if ($localPortBindings.Count -eq 0) {
  throw 'The configured local database port is not published by the verified container.'
}
$localDatabaseAddresses = @(
  $containerFields[4].Split(',') |
    Where-Object { $_ -match '^[0-9a-fA-F:.]+$' -and $_ -ne '' }
)
if ($localDatabaseAddresses.Count -eq 0) {
  throw 'The local database container has no verifiable network address.'
}
$quotedLocalAddresses = (
  $localDatabaseAddresses |
    ForEach-Object { "'" + $_.Replace("'", "''") + "'" }
) -join ','
$identityCheckSql =
  'do $verify_local_database$ begin ' +
  'if inet_server_addr() is null or inet_server_addr()::text not in (' +
  $quotedLocalAddresses +
  ') then raise exception using errcode = ''55000'', ' +
  'message = ''database identity does not match the local Supabase container''; ' +
  'end if; end $verify_local_database$;'

$psqlCommand = Get-Command psql -ErrorAction SilentlyContinue
if ($null -eq $psqlCommand) {
  throw 'psql is required to run the optional concurrency test.'
}
$psqlPath = $psqlCommand.Source

$environmentNames = @(
  'PGHOST', 'PGHOSTADDR', 'PGPORT', 'PGDATABASE', 'PGUSER', 'PGPASSWORD',
  'PGSSLMODE', 'PGCONNECT_TIMEOUT', 'PGAPPNAME', 'PGSERVICE',
  'PGSERVICEFILE', 'PGOPTIONS', 'PGTARGETSESSIONATTRS'
)
$previousEnvironment = @{}
foreach ($name in $environmentNames) {
  $previousEnvironment[$name] =
    [System.Environment]::GetEnvironmentVariable($name, 'Process')
}

$tempDirectory = Join-Path `
  ([System.IO.Path]::GetTempPath()) `
  ('gts-admin-bootstrap-' + [guid]::NewGuid().ToString('N'))
$tempFiles = New-Object System.Collections.Generic.List[string]
$firstProcess = $null
$secondProcess = $null
$controllerProcess = $null
$controllerStarted = $false
$controllerStdoutTask = $null
$controllerStderrTask = $null
$cleanupHelpersReady = $false
$testSucceeded = $false
$firstUserId = $null
$secondUserId = $null
$runId = [guid]::NewGuid().ToString('N').Substring(0, 12)
$gateLockNamespace = 1196573005
$gateLockId = [int][Convert]::ToUInt32($runId.Substring(0, 7), 16)
$firstGateReached = $false

try {
  $env:PGHOST = '127.0.0.1'
  $env:PGHOSTADDR = '127.0.0.1'
  $env:PGPORT = [string]$expectedDatabasePort
  $env:PGDATABASE = $databaseName
  $env:PGSSLMODE = 'disable'
  $env:PGCONNECT_TIMEOUT = '5'
  foreach ($name in @(
      'PGSERVICE', 'PGSERVICEFILE', 'PGOPTIONS', 'PGTARGETSESSIONATTRS'
    )) {
    [System.Environment]::SetEnvironmentVariable($name, $null, 'Process')
  }

  if (-not [string]::IsNullOrWhiteSpace($databaseUri.UserInfo)) {
    $separator = $databaseUri.UserInfo.IndexOf(':')
    if ($separator -lt 0) {
      $env:PGUSER = [System.Uri]::UnescapeDataString($databaseUri.UserInfo)
      $env:PGPASSWORD = ''
    } else {
      $env:PGUSER = [System.Uri]::UnescapeDataString(
        $databaseUri.UserInfo.Substring(0, $separator)
      )
      $env:PGPASSWORD = [System.Uri]::UnescapeDataString(
        $databaseUri.UserInfo.Substring($separator + 1)
      )
    }
  }
  function Assert-LocalDatabaseContainer {
    $currentDockerContext = & $dockerPath context show 2>$null
    if ($LASTEXITCODE -ne 0 -or $null -eq $currentDockerContext -or
        (($currentDockerContext | Out-String).Trim()) -ne $dockerContextName) {
      throw 'The active Docker context changed during the test.'
    }

    $currentDockerEndpoint = & $dockerPath context inspect `
      --format '{{.Endpoints.docker.Host}}' `
      $dockerContextName 2>$null
    if ($LASTEXITCODE -ne 0 -or $null -eq $currentDockerEndpoint -or
        (($currentDockerEndpoint | Out-String).Trim()) -ne $dockerContextEndpoint -or
        $dockerContextEndpoint -notmatch $localDockerEndpointPattern -or
        (-not [string]::IsNullOrWhiteSpace($env:DOCKER_HOST) -and
          $env:DOCKER_HOST -ne $dockerContextEndpoint)) {
      throw 'The local Docker endpoint changed or is not verifiably local.'
    }

    $details = & $dockerPath inspect `
      --format $dockerInspectFormat `
      $databaseContainer 2>$null
    if ($LASTEXITCODE -ne 0 -or $null -eq $details) {
      throw 'The local database container identity could not be re-verified.'
    }

    $fields = (($details | Out-String -Width 4096).Trim()).Split('|')
    if ($fields.Count -ne 6 -or
        $fields[0] -ne $databaseContainerId -or
        $fields[1] -ne $databaseImageId -or
        $fields[2].ToLowerInvariant() -ne 'true' -or
        $fields[3] -ne $databaseImageReference) {
      throw 'The local database container identity changed during the test.'
    }

    $currentAddresses = @(
      $fields[4].Split(',') |
        Where-Object { $_ -match '^[0-9a-fA-F:.]+$' -and $_ -ne '' } |
        Sort-Object -Unique
    )
    $addressDifference = Compare-Object `
      -ReferenceObject @($localDatabaseAddresses | Sort-Object -Unique) `
      -DifferenceObject $currentAddresses
    $currentPortBindings = @(
      $fields[5].Split(',') |
        Where-Object { $_ -match $expectedPortBindingPattern }
    )
    if ($addressDifference -or $currentPortBindings.Count -eq 0) {
      throw 'The local database network address or port binding changed during the test.'
    }
  }

  function Close-GateController {
    if ($null -eq $controllerProcess -or -not $controllerStarted) {
      return $true
    }

    if (-not $controllerProcess.HasExited) {
      $controllerPid = $controllerProcess.Id
      try {
        $controllerProcess.StandardInput.WriteLine(
          "select pg_catalog.pg_advisory_unlock($gateLockNamespace, $gateLockId);"
        )
        $controllerProcess.StandardInput.WriteLine('\q')
        $controllerProcess.StandardInput.Close()
      } catch {
        Write-Warning "The advisory-lock controller (PID $controllerPid) could not be signaled normally; its connection will be stopped."
      }

      if (-not $controllerProcess.HasExited) {
        [void]$controllerProcess.WaitForExit(5000)
      }
      if (-not $controllerProcess.HasExited) {
        try {
          Stop-Process -Id $controllerPid -Force -ErrorAction Stop
          [void]$controllerProcess.WaitForExit(5000)
        } catch {
          Write-Warning "The advisory-lock controller (PID $controllerPid) could not be force-stopped; its advisory-lock status is unknown."
        }
      }
      if (-not $controllerProcess.HasExited) {
        try {
          Stop-Process -Id $controllerPid -Force -ErrorAction Stop
          [void]$controllerProcess.WaitForExit(5000)
        } catch {
          Write-Warning "The advisory-lock controller (PID $controllerPid) could not be terminated after retry; do not assume the advisory lock is released."
        }
      }
    }

    return $controllerProcess.HasExited
  }

  function Stop-TrackedProcess {
    param(
      [System.Diagnostics.Process]$Process,
      [string]$ProcessLabel
    )

    if ($null -eq $Process -or $Process.HasExited) {
      return $true
    }

    $processPid = $Process.Id
    try {
      Stop-Process -Id $processPid -Force -ErrorAction Stop
      [void]$Process.WaitForExit(5000)
      if (-not $Process.HasExited) {
        Write-Warning "$ProcessLabel (PID $processPid) could not be confirmed stopped."
        return $false
      }
      return $true
    } catch {
      Write-Warning "$ProcessLabel (PID $processPid) could not be confirmed stopped."
      return $false
    }
  }

  function Invoke-PsqlValue {
    param([string]$Sql)

    Assert-LocalDatabaseContainer
    $commandText = $identityCheckSql + "`n" + $Sql
    $value = & $psqlPath -X -A -t -q -w -v ON_ERROR_STOP=1 -c $commandText 2>$null
    if ($LASTEXITCODE -ne 0) {
      throw 'A local database identity, preflight, or verification check failed.'
    }
    return (($value | Out-String).Trim())
  }

  $cleanupHelpersReady = $true
  if ([string]::IsNullOrWhiteSpace($env:PGUSER)) {
    throw 'The local database URL or PGUSER must identify the database operator.'
  }

  if ((Invoke-PsqlValue 'select current_user') -ne 'postgres') {
    throw 'Connect as the trusted local postgres database role.'
  }
  if ((Invoke-PsqlValue 'select current_database()') -ne 'postgres') {
    throw 'The database identity does not match the expected local database.'
  }

  $preflight = Invoke-PsqlValue @"
set role gts_rpc_owner;
select
  (select count(*) from public.staff_profiles where role = 'admin')::text
  || '|'
  || (
    select count(*)
    from private.admin_audit_events
    where action = 'staff_profile_created'
      and target_type = 'staff_profile'
      and metadata ->> 'bootstrap_source' = 'initial_admin_bootstrap'
  )::text;
reset role;
"@
  if ($preflight -ne '0|0') {
    throw 'The disposable database already contains Admin or bootstrap audit data.'
  }

  $firstUserId = [guid]::NewGuid().ToString()
  $secondUserId = [guid]::NewGuid().ToString()
  $firstEmail = 'bootstrap-concurrency-a-' + [guid]::NewGuid().ToString('N') + '@example.test'
  $secondEmail = 'bootstrap-concurrency-b-' + [guid]::NewGuid().ToString('N') + '@example.test'

  [System.IO.Directory]::CreateDirectory($tempDirectory) | Out-Null
  $firstSqlPath = Join-Path $tempDirectory 'first.sql'
  $secondSqlPath = Join-Path $tempDirectory 'second.sql'
  $firstOutPath = Join-Path $tempDirectory 'first.out'
  $firstErrPath = Join-Path $tempDirectory 'first.err'
  $secondOutPath = Join-Path $tempDirectory 'second.out'
  $secondErrPath = Join-Path $tempDirectory 'second.err'
  $controllerOutPath = Join-Path $tempDirectory 'controller.out'
  $tempFiles.AddRange(@(
    $firstSqlPath, $secondSqlPath, $firstOutPath, $firstErrPath,
    $secondOutPath, $secondErrPath, $controllerOutPath
  ))

  $controllerApplicationName = 'gts-bootstrap-' + $runId + '-controller'
  $firstApplicationName = 'gts-bootstrap-' + $runId + '-first'
  $secondApplicationName = 'gts-bootstrap-' + $runId + '-second'
  $firstSql = @"
$identityCheckSql
begin;
insert into auth.users (
  id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
)
values (
  '$firstUserId', 'authenticated', 'authenticated', '$firstEmail', '',
  now(), '{}'::jsonb, '{}'::jsonb, now(), now()
);
set local role gts_rpc_owner;
select private.bootstrap_initial_gts_admin('$firstUserId'::uuid);
select pg_catalog.pg_advisory_lock($gateLockNamespace, $gateLockId);
commit;
"@
  $secondSql = @"
$identityCheckSql
begin;
insert into auth.users (
  id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
)
values (
  '$secondUserId', 'authenticated', 'authenticated', '$secondEmail', '',
  now(), '{}'::jsonb, '{}'::jsonb, now(), now()
);
set local role gts_rpc_owner;
select private.bootstrap_initial_gts_admin('$secondUserId'::uuid);
commit;
"@
  [System.IO.File]::WriteAllText($firstSqlPath, $firstSql, [System.Text.Encoding]::ASCII)
  [System.IO.File]::WriteAllText($secondSqlPath, $secondSql, [System.Text.Encoding]::ASCII)

  Assert-LocalDatabaseContainer
  $controllerStartInfo = New-Object System.Diagnostics.ProcessStartInfo
  $controllerStartInfo.FileName = $psqlPath
  $controllerStartInfo.Arguments =
    '-X -w -q -t -A -v ON_ERROR_STOP=1 -o "{0}"' -f $controllerOutPath
  $controllerStartInfo.UseShellExecute = $false
  $controllerStartInfo.CreateNoWindow = $true
  $controllerStartInfo.RedirectStandardInput = $true
  $controllerStartInfo.RedirectStandardOutput = $true
  $controllerStartInfo.RedirectStandardError = $true
  $controllerProcess = New-Object System.Diagnostics.Process
  $controllerProcess.StartInfo = $controllerStartInfo
  $env:PGAPPNAME = $controllerApplicationName
  if (-not $controllerProcess.Start()) {
    throw 'The local advisory-lock controller could not be started.'
  }
  $controllerStarted = $true
  $controllerStdoutTask = $controllerProcess.StandardOutput.ReadToEndAsync()
  $controllerStderrTask = $controllerProcess.StandardError.ReadToEndAsync()
  $controllerProcess.StandardInput.WriteLine($identityCheckSql)
  $controllerProcess.StandardInput.WriteLine(
    "select pg_catalog.pg_advisory_lock($gateLockNamespace, $gateLockId);"
  )
  $controllerProcess.StandardInput.Flush()
  $env:PGAPPNAME = 'gts-bootstrap-' + $runId + '-observer'

  $controllerLockSql = @"
select exists (
select 1
from pg_catalog.pg_stat_activity as a
join pg_catalog.pg_locks as l on l.pid = a.pid
where a.application_name = '$controllerApplicationName'
  and l.database = (
    select d.oid
    from pg_catalog.pg_database as d
    where d.datname = current_database()
  )
  and l.locktype = 'advisory'
  and l.mode = 'ExclusiveLock'
  and l.granted
  and l.objsubid = 2
  and l.classid = ${gateLockNamespace}::oid
  and l.objid = ${gateLockId}::oid
);
"@
  $controllerLockAcquired = $false
  $lockDeadline = [datetime]::UtcNow.AddSeconds(15)
  while ([datetime]::UtcNow -lt $lockDeadline) {
    if ($controllerProcess.HasExited) {
      throw 'The advisory-lock controller exited before acquiring its gate lock.'
    }
    if ((Invoke-PsqlValue $controllerLockSql) -eq 't') {
      $controllerLockAcquired = $true
      break
    }
    Start-Sleep -Milliseconds 200
  }
  if (-not $controllerLockAcquired) {
    throw 'The advisory-lock controller did not acquire its gate lock.'
  }

  $env:PGAPPNAME = $firstApplicationName
  $firstArguments = '-X -w -v ON_ERROR_STOP=1 -f "{0}"' -f $firstSqlPath
  $firstProcess = Start-Process `
    -FilePath $psqlPath `
    -ArgumentList $firstArguments `
    -NoNewWindow `
    -PassThru `
    -RedirectStandardOutput $firstOutPath `
    -RedirectStandardError $firstErrPath
  $env:PGAPPNAME = 'gts-bootstrap-' + $runId + '-observer'

  $firstGateWaitSql = @"
select exists (
  select 1
  from pg_catalog.pg_stat_activity as first_session
  join pg_catalog.pg_locks as bootstrap_lock
    on bootstrap_lock.pid = first_session.pid
  join pg_catalog.pg_locks as gate_wait
    on gate_wait.pid = first_session.pid
  join pg_catalog.pg_stat_activity as controller
    on controller.application_name = '$controllerApplicationName'
  join pg_catalog.pg_locks as controller_gate
    on controller_gate.pid = controller.pid
  where first_session.application_name = '$firstApplicationName'
    and first_session.state = 'active'
    and first_session.wait_event_type = 'Lock'
    and first_session.wait_event = 'advisory'
    and bootstrap_lock.database = (
      select d.oid
      from pg_catalog.pg_database as d
      where d.datname = current_database()
    )
    and bootstrap_lock.locktype = 'advisory'
    and bootstrap_lock.mode = 'ExclusiveLock'
    and bootstrap_lock.granted
    and bootstrap_lock.objsubid = 1
    and bootstrap_lock.classid = (
      (pg_catalog.hashtextextended('gts:initial-admin-bootstrap', 0) >> 32)
        & 4294967295
    )::oid
    and bootstrap_lock.objid = (
      pg_catalog.hashtextextended('gts:initial-admin-bootstrap', 0)
        & 4294967295
    )::oid
    and gate_wait.database = bootstrap_lock.database
    and gate_wait.locktype = 'advisory'
    and gate_wait.mode = 'ExclusiveLock'
    and not gate_wait.granted
    and gate_wait.objsubid = 2
    and gate_wait.classid = ${gateLockNamespace}::oid
    and gate_wait.objid = ${gateLockId}::oid
    and controller_gate.database = gate_wait.database
    and controller_gate.locktype = 'advisory'
    and controller_gate.mode = 'ExclusiveLock'
    and controller_gate.granted
    and controller_gate.objsubid = 2
    and controller_gate.classid = ${gateLockNamespace}::oid
    and controller_gate.objid = ${gateLockId}::oid
);
"@
  $firstGateReached = $false
  $lockDeadline = [datetime]::UtcNow.AddSeconds(15)
  while ([datetime]::UtcNow -lt $lockDeadline) {
    if ($firstProcess.HasExited) {
      throw 'The first bootstrap session exited before reaching the test gate.'
    }
    if ((Invoke-PsqlValue $firstGateWaitSql) -eq 't') {
      $firstGateReached = $true
      break
    }
    Start-Sleep -Milliseconds 200
  }
  if (-not $firstGateReached) {
    throw 'The first session did not hold the bootstrap lock while waiting at the gate.'
  }

  Assert-LocalDatabaseContainer
  $env:PGAPPNAME = $secondApplicationName
  $secondArguments = '-X -w -v ON_ERROR_STOP=1 -f "{0}"' -f $secondSqlPath
  $secondProcess = Start-Process `
    -FilePath $psqlPath `
    -ArgumentList $secondArguments `
    -NoNewWindow `
    -PassThru `
    -RedirectStandardOutput $secondOutPath `
    -RedirectStandardError $secondErrPath
  $env:PGAPPNAME = 'gts-bootstrap-' + $runId + '-observer'

  $secondWaitSql = @"
select exists (
  select 1
  from pg_catalog.pg_stat_activity as waiter
  join pg_catalog.pg_locks as requested_lock
    on requested_lock.pid = waiter.pid
  join pg_catalog.pg_stat_activity as holder
    on holder.application_name = '$firstApplicationName'
  join pg_catalog.pg_locks as held_lock
    on held_lock.pid = holder.pid
    and held_lock.database = requested_lock.database
    and held_lock.locktype = requested_lock.locktype
    and held_lock.objsubid = requested_lock.objsubid
    and held_lock.classid = requested_lock.classid
    and held_lock.objid = requested_lock.objid
  where waiter.application_name = '$secondApplicationName'
    and waiter.state = 'active'
    and waiter.wait_event_type = 'Lock'
    and waiter.wait_event = 'advisory'
    and waiter.query like '%private.bootstrap_initial_gts_admin%'
    and requested_lock.database = (
      select d.oid
      from pg_catalog.pg_database as d
      where d.datname = current_database()
    )
    and requested_lock.locktype = 'advisory'
    and requested_lock.mode = 'ExclusiveLock'
    and not requested_lock.granted
    and requested_lock.objsubid = 1
    and requested_lock.classid = (
      (pg_catalog.hashtextextended('gts:initial-admin-bootstrap', 0) >> 32)
        & 4294967295
    )::oid
    and requested_lock.objid = (
      pg_catalog.hashtextextended('gts:initial-admin-bootstrap', 0)
        & 4294967295
    )::oid
    and held_lock.locktype = 'advisory'
    and held_lock.mode = 'ExclusiveLock'
    and held_lock.granted
);
"@
  $secondWaitObserved = $false
  $waitDeadline = [datetime]::UtcNow.AddSeconds(10)
  while ([datetime]::UtcNow -lt $waitDeadline) {
    if ($secondProcess.HasExited) {
      throw 'The second session exited before an advisory-lock wait was observed.'
    }
    if ((Invoke-PsqlValue $secondWaitSql) -eq 't') {
      $secondWaitObserved = $true
      break
    }
    Start-Sleep -Milliseconds 250
  }
  if (-not $secondWaitObserved) {
    throw 'The second session was not observed waiting on the first session''s bootstrap lock.'
  }

  if (-not (Close-GateController)) {
    throw 'The advisory-lock controller could not be closed to release the gate.'
  }
  if ($controllerProcess.ExitCode -ne 0) {
    throw 'The advisory-lock controller failed while releasing the gate.'
  }
  if ((Invoke-PsqlValue $controllerLockSql) -ne 'f') {
    throw 'The advisory-lock controller gate remained held after release.'
  }
  if (-not $firstProcess.WaitForExit(20000) -or
      -not $secondProcess.WaitForExit(20000)) {
    throw 'A bootstrap concurrency session did not finish within the expected time.'
  }
  if ($firstProcess.ExitCode -ne 0) {
    throw 'The first bootstrap session failed.'
  }
  if ($secondProcess.ExitCode -eq 0) {
    throw 'Both concurrent bootstrap attempts succeeded; expected exactly one winner.'
  }

  $secondError = ''
  if (Test-Path -LiteralPath $secondErrPath) {
    $secondError = Get-Content -Raw -LiteralPath $secondErrPath
  }
  if ($secondError -notmatch 'initial Admin bootstrap has already been completed') {
    throw 'The second session failed for an unexpected reason.'
  }

  $finalCounts = Invoke-PsqlValue @"
set role gts_rpc_owner;
select
  (select count(*) from public.staff_profiles where role = 'admin')::text
  || '|'
  || (
    select count(*)
    from private.admin_audit_events
    where action = 'staff_profile_created'
      and target_type = 'staff_profile'
      and metadata ->> 'bootstrap_source' = 'initial_admin_bootstrap'
  )::text
  || '|'
  || (
    select count(*)
    from public.staff_profiles
    where user_id = '$firstUserId'::uuid and role = 'admin' and is_active
  )::text
  || '|'
  || (
    select count(*)
    from public.staff_profiles
    where user_id = '$secondUserId'::uuid
  )::text;
reset role;
"@
  if ($finalCounts -ne '1|1|1|0') {
    throw 'Global verification did not find exactly one Admin, one bootstrap audit event, and no losing profile.'
  }

  $testSucceeded = $true
  Write-Output 'PASS: the first session won; the second waited on its advisory lock and was denied.'
  Write-Output 'The winning synthetic Auth user, active Admin profile, and bootstrap audit event remain in this disposable database.'
  Write-Output 'The losing Auth fixture rolls back with its transaction; cleanup removes any remaining unprofiled fixtures.'
} finally {
  if ($cleanupHelpersReady) {
    $sessionsStopped = $true
    $controllerStopped = $true
    $backendsStopped = -not (
      $controllerStarted -or $null -ne $firstProcess -or $null -ne $secondProcess
    )

    if (-not $testSucceeded) {
      if (-not (Stop-TrackedProcess $firstProcess 'The first psql session')) {
        $sessionsStopped = $false
      }
      if (-not (Stop-TrackedProcess $secondProcess 'The second psql session')) {
        $sessionsStopped = $false
      }

      if ($null -ne $firstProcess -and -not $firstProcess.HasExited) {
        $sessionsStopped = $false
      }
      if ($null -ne $secondProcess -and -not $secondProcess.HasExited) {
        $sessionsStopped = $false
      }

      if ($sessionsStopped -and
          ($controllerStarted -or $null -ne $firstProcess -or $null -ne $secondProcess)) {
        try {
          $backendCheckSql = @"
select not exists (
  select 1
  from pg_catalog.pg_stat_activity
  where application_name in (
    '$firstApplicationName',
    '$secondApplicationName'
  )
);
"@
          $backendDeadline = [datetime]::UtcNow.AddSeconds(5)
          $backendsStopped = $false
          while ([datetime]::UtcNow -lt $backendDeadline) {
            if ((Invoke-PsqlValue $backendCheckSql) -eq 't') {
              $backendsStopped = $true
              break
            }
            Start-Sleep -Milliseconds 200
          }
        } catch {
          $backendsStopped = $false
          $firstPid = if ($null -ne $firstProcess) { $firstProcess.Id } else { 'not started' }
          $secondPid = if ($null -ne $secondProcess) { $secondProcess.Id } else { 'not started' }
          Write-Warning "Database backend rollback could not be verified against the local container. Inspect only the remaining test processes: first psql PID $firstPid and second psql PID $secondPid."
        }
      }

      if (-not $backendsStopped) {
        $firstPid = if ($null -ne $firstProcess) { $firstProcess.Id } else { 'not started' }
        $secondPid = if ($null -ne $secondProcess) { $secondProcess.Id } else { 'not started' }
        Write-Warning "Failed test rollback could not be confirmed; database fixture cleanup was skipped. Inspect the disposable database, then identify only the remaining test first psql PID $firstPid or second psql PID $secondPid and stop only that identified process if it remains."
      } else {
        $controllerStopped = Close-GateController
        if ($controllerStopped) {
          try {
            if ((Invoke-PsqlValue $controllerLockSql) -ne 'f') {
              $controllerStopped = $false
            }
          } catch {
            $controllerStopped = $false
          }
        }
        if (-not $controllerStopped) {
          $sessionsStopped = $false
          $controllerPid = if ($null -ne $controllerProcess) { $controllerProcess.Id } else { 'unknown' }
          Write-Warning "Failed test sessions rolled back, but the advisory-lock controller (PID $controllerPid) could not be confirmed closed; do not assume the advisory lock is released. Database fixture cleanup was skipped. Inspect the disposable database and this identified controller process only; stop it by PID if it remains."
        }
      }
    } else {
      if ($null -ne $firstProcess -and -not $firstProcess.HasExited) {
        $sessionsStopped = $false
      }
      if ($null -ne $secondProcess -and -not $secondProcess.HasExited) {
        $sessionsStopped = $false
      }
      if ($controllerStarted -and
          $null -ne $controllerProcess -and
          -not $controllerProcess.HasExited) {
        $sessionsStopped = $false
      }

      $anyTestSessionStarted =
        $controllerStarted -or $null -ne $firstProcess -or $null -ne $secondProcess
      if ($sessionsStopped -and $controllerStopped -and $anyTestSessionStarted) {
        try {
          $backendCheckSql = @"
select not exists (
  select 1
  from pg_catalog.pg_stat_activity
  where application_name in (
    '$controllerApplicationName',
    '$firstApplicationName',
    '$secondApplicationName'
  )
);
"@
          $backendDeadline = [datetime]::UtcNow.AddSeconds(5)
          $backendsStopped = $false
          while ([datetime]::UtcNow -lt $backendDeadline) {
            if ((Invoke-PsqlValue $backendCheckSql) -eq 't') {
              $backendsStopped = $true
              break
            }
            Start-Sleep -Milliseconds 200
          }
        } catch {
          $backendsStopped = $false
          $firstPid = if ($null -ne $firstProcess) { $firstProcess.Id } else { 'not started' }
          $secondPid = if ($null -ne $secondProcess) { $secondProcess.Id } else { 'not started' }
          $controllerPid = if ($null -ne $controllerProcess) { $controllerProcess.Id } else { 'not started' }
          Write-Warning "Database session cleanup could not be verified against the local container. Inspect only test PIDs: first psql $firstPid, second psql $secondPid, controller $controllerPid."
        }
      }
    }

    if ($testSucceeded) {
      if (-not $sessionsStopped -or -not $controllerStopped -or -not $backendsStopped) {
        $firstPid = if ($null -ne $firstProcess) { $firstProcess.Id } else { 'not started' }
        $secondPid = if ($null -ne $secondProcess) { $secondProcess.Id } else { 'not started' }
        $controllerPid = if ($null -ne $controllerProcess) { $controllerProcess.Id } else { 'not started' }
        Write-Warning "Database fixture cleanup was skipped because every test session could not be confirmed closed. Inspect the disposable database and only these test PIDs: first psql $firstPid, second psql $secondPid, controller $controllerPid."
      } elseif ($null -ne $firstUserId -and $null -ne $secondUserId) {
        try {
          $cleanupSql = @"
begin;
set local role gts_rpc_owner;
delete from private.admin_audit_events as a
where a.target_id in ('$firstUserId'::uuid, '$secondUserId'::uuid)
  and a.action = 'staff_profile_created'
  and a.target_type = 'staff_profile'
  and a.metadata ->> 'bootstrap_source' = 'initial_admin_bootstrap'
  and not exists (
    select 1
    from public.staff_profiles as p
    where p.user_id = a.target_id
  );
reset role;
delete from auth.users as u
where u.id in ('$firstUserId'::uuid, '$secondUserId'::uuid)
  and not exists (
    select 1
    from public.staff_profiles as p
    where p.user_id = u.id
  );
commit;
"@
          [void](Invoke-PsqlValue $cleanupSql)
        } catch {
          Write-Warning 'Synthetic fixture cleanup could not be verified; inspect only this disposable database.'
        }
      }
    } elseif ($backendsStopped -and $controllerStopped) {
      if ($null -ne $firstUserId -and $null -ne $secondUserId) {
        try {
          $cleanupSql = @"
begin;
set local role gts_rpc_owner;
delete from private.admin_audit_events as a
where a.target_id in ('$firstUserId'::uuid, '$secondUserId'::uuid)
  and a.action = 'staff_profile_created'
  and a.target_type = 'staff_profile'
  and a.metadata ->> 'bootstrap_source' = 'initial_admin_bootstrap'
  and not exists (
    select 1
    from public.staff_profiles as p
    where p.user_id = a.target_id
  );
reset role;
delete from auth.users as u
where u.id in ('$firstUserId'::uuid, '$secondUserId'::uuid)
  and not exists (
    select 1
    from public.staff_profiles as p
    where p.user_id = u.id
  );
commit;
"@
          [void](Invoke-PsqlValue $cleanupSql)
        } catch {
          Write-Warning 'Synthetic fixture cleanup could not be verified; inspect only this disposable database.'
        }
      }
    }
  }

  foreach ($file in $tempFiles) {
    if (Test-Path -LiteralPath $file) {
      try {
        [System.IO.File]::Delete($file)
      } catch {
        Write-Warning 'A temporary test file could not be removed.'
      }
    }
  }
  if (Test-Path -LiteralPath $tempDirectory) {
    try {
      [System.IO.Directory]::Delete($tempDirectory, $false)
    } catch {
      Write-Warning 'A temporary test directory could not be removed.'
    }
  }

  foreach ($name in $environmentNames) {
    [System.Environment]::SetEnvironmentVariable(
      $name,
      $previousEnvironment[$name],
      'Process'
    )
  }
}
