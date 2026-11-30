BeforeAll {
    . (Join-Path $env:SCOOP_HOME 'lib/manifest.ps1')
    . (Join-Path $env:SCOOP_HOME 'lib/install.ps1')
    $manifestJson = Get-Content (Join-Path $PSScriptRoot '../bucket/sctl.json') -Raw -Encoding UTF8
    $manifest = $manifestJson | ConvertFrom-Json

    function Invoke-SctlLifecycle {
        if ($cmd -ne 'install') {
            $dir = Join-Path $appDirectory $old_version
            Invoke-HookScript -HookType pre_uninstall -Manifest $old_manifest -Arch $architecture
        }
        if ($cmd -ne 'uninstall') {
            $dir = Join-Path $appDirectory 'next'
            Invoke-HookScript -HookType pre_install -Manifest $manifest -Arch $architecture
            $dir = Join-Path $appDirectory 'current'
            Invoke-HookScript -HookType post_install -Manifest $manifest -Arch $architecture
        }
    }
}

Describe 'sctl service lifecycle' {
    BeforeEach {
        $cmd = 'update'
        $architecture = '64bit'
        $old_version = '0.4.1'
        $old_manifest = $manifestJson | ConvertFrom-Json
        $appDirectory = Join-Path $TestDrive 'sctl'
        $serviceOptions = '--listen-address 127.0.0.1:9876 --data-dir "C:\Service Data" --log-level warn'
        $registeredTask = [pscustomobject]@{
            State = 'Running'
            Settings = @{ Enabled = $true }
            Actions = @(@{ Execute = "$appDirectory\current\sctl.exe"; Arguments = "$serviceOptions serve --service" })
        }
        $launches = [System.Collections.Generic.List[string]]::new()
        Mock Get-ScheduledTask { $registeredTask }
        Mock Start-Process {
            $launches.Add("$FilePath | $ArgumentList")
            [pscustomobject]@{ ExitCode = 0 }
        }
    }

    It 'stops once and restores the registered options when updating <Generation>' -TestCases @(
        @{ Generation = 'the legacy manifest'; StopFrom = 'next' }
        @{ Generation = 'a manifest with hooks'; StopFrom = '0.4.1' }
    ) {
        param($Generation, $StopFrom)
        if ($StopFrom -eq 'next') { $old_manifest = [pscustomobject]@{ bin = 'sctl.exe' } }
        else { $registeredTask.Actions[0].Execute = "$appDirectory\$old_version\sctl.exe" }
        Invoke-SctlLifecycle
        $launches.Count | Should -Be 2
        $launches[0] | Should -Be "$appDirectory\$StopFrom\sctl.exe | service stop"
        $launches[1] | Should -Be "$appDirectory\current\sctl.exe | $serviceOptions service install"
    }

    It 'does not start or stop anything for <Scenario>' -TestCases @(
        @{ Scenario = 'stopped' }, @{ Scenario = 'disabled' }, @{ Scenario = 'not registered' },
        @{ Scenario = 'another installation' }, @{ Scenario = 'fresh install' }, @{ Scenario = 'uninstall' }
    ) {
        param($Scenario)
        switch ($Scenario) {
            'stopped'              { $registeredTask.State = 'Ready' }
            'disabled'             { $registeredTask.Settings.Enabled = $false }
            'not registered'       { Mock Get-ScheduledTask { Write-Error 'No matching task' -ErrorId CmdletizationQuery_NotFound -ErrorAction Stop } }
            'another installation' { $registeredTask.Actions[0].Execute = 'C:\Other\sctl.exe' }
            'fresh install'        { $cmd = 'install'; $old_manifest = $null }
            'uninstall'            { $cmd = 'uninstall' }
        }
        Invoke-SctlLifecycle
        $launches.Count | Should -Be 0
    }

    It 'aborts the update if stopping fails' {
        Mock Start-Process { [pscustomobject]@{ ExitCode = 3 } }
        { Invoke-SctlLifecycle } | Should -Throw '*service stop failed*'
        Should -Invoke Start-Process -Times 1 -Exactly
    }
}
