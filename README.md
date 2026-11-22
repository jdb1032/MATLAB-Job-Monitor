# MATLAB Job Monitor

A read-only dashboard for MATLAB pipelines on a Windows workstation. The browser refreshes every three seconds and shows each job's state, stage, start time, elapsed time, optional progress and ETA, output path, and latest status messages.

## Architecture

```mermaid
flowchart LR
    subgraph Desktop["Windows workstation"]
        EEG["MATLAB / EEG pipeline"] --> Helper["runTrackedJob + JobStatus.report"]
        Helper -->|"Atomic UTF-8 JSON snapshot per run"| Disk[("Local status folder")]
        Disk -->|"Read current snapshots"| Server["Python dashboard<br/>GET /api/jobs"]
        Win["Windows process identity"] -->|"Check PID and creation time"| Server
    end
    Phone["Phone browser"] -->|"Poll every 3 s over Wi-Fi"| Server
    Server -->|"Read-only status and dashboard assets"| Phone
```

Each run has a unique ID and writes its own JSON file. MATLAB closes a temporary file in the same directory, then atomically replaces the previous snapshot. The server reads finished snapshots only. If MATLAB exits without publishing a terminal state, Windows process identity lets the dashboard infer failure. Elapsed time is shown as of the last report in this case because the exact finish time may be unavailable.

| Approach | Fit for this workflow |
| --- | --- |
| **JSON snapshots** | One small file per run, easily inspected, with independent writers. MATLAB reporting continues when the dashboard is closed. |
| SQLite | Useful once you need retention policies, efficient history queries, or a larger catalog. Adds a database writer to integrate and maintain. |
| Local REST writes | Useful when several machines send status to one collector. Requires handling server downtime, authentication, and retries. |
| Event log | Useful for an audit trail or detailed stage timing. A reader reconstructs current state and manages log rotation. |

The status folder defaults to `status` alongside `dashboard.py`. Keep it on a local disk that supports atomic replacement, such as NTFS. The EEG outputs can be stored elsewhere. To override the status folder, set `MATLAB_JOB_STATUS_DIR` to the same absolute path in MATLAB and the server environment, or use Python's `--status-dir` together with MATLAB's `setenv`. Leave one writer in charge of each run.

## Start on Windows

Use Python 3.9+ and MATLAB for Windows with JVM and .NET support. The demo requires no Python packages or MATLAB toolboxes. The tracker was developed against MATLAB R2024b.

In a PowerShell terminal, start the dashboard for a desktop-only check.

```powershell
Set-Location -LiteralPath 'G:\MATLAB Projects\MATLAB Job Monitor'
python dashboard.py
```

Open <http://127.0.0.1:8765/>. The dashboard initially shows **Idle**. Keep the server terminal open. Ctrl+C stops the server, and restarting it reads the saved job history.

From MATLAB in VS Code, or the MATLAB Command Window, run:

```matlab
monitor = 'G:\MATLAB Projects\MATLAB Job Monitor';
addpath(fullfile(monitor, 'matlab'), fullfile(monitor, 'examples'));
demo_job("success");   % About 15 seconds, with no EEG data required
% demo_job("fail");   % Stops at AMICA and deliberately throws an error
% demo_job("quiet");  % Simulates a blocking AMICA call with unknown progress
```

The success demo creates `demo-output\demo-result.mat`. Job timestamps are stored in UTC and displayed in the phone or desktop browser's local time zone. The bounded log contains the latest 30 messages explicitly reported by MATLAB, including terminal errors. Ordinary MATLAB console output stays in the console unless you forward selected lines.

## View from a phone

1. On the PC, run `ipconfig` and find the **IPv4 Address** under **Wireless LAN adapter Wi-Fi**. Connect the phone to the same trusted Wi-Fi network.
2. Stop the desktop-only server and start it on that Wi-Fi address. Substitute your IPv4 address for the example.

   ```powershell
   python dashboard.py --bind 192.168.1.42
   ```
3. Open `http://192.168.1.42:8765/` on your phone, using the same address you passed to the server. The PC can also open this address.
4. If Windows Firewall blocks access, use an elevated PowerShell window for the following rule on a trusted **Private** network. Substitute the same Wi-Fi address. The rule is limited to the Wi-Fi address, Private profile, and local subnet.

   ```powershell
   New-NetFirewallRule -DisplayName "MATLAB Job Monitor (Wi-Fi)" -Direction Inbound -Action Allow -Protocol TCP -LocalPort 8765 -LocalAddress 192.168.1.42 -RemoteAddress LocalSubnet -InterfaceType Wireless -Profile Private
   ```

The dashboard uses plain HTTP and has no sign-in. Devices that can reach the bound address can read the reported job names, output paths, and messages. Use trusted Wi-Fi and omit participant identifiers or sensitive details from those fields. The server exposes the dashboard assets and the status API. EEG output files remain on disk.

If the phone cannot connect, compare the printed address and port, confirm the PC is awake, and check for guest Wi-Fi or client isolation. If DHCP changes the PC address, restart the server with the new address and update the firewall rule if you created it. If a run writes status but the dashboard stays Idle, compare the server's printed status directory with the MATLAB one. Keep the PC awake during processing.

## Wire in an EEG pipeline

Wrap your existing processing function with `runTrackedJob`. The wrapper passes it a job handle as the first argument, forwards additional arguments and return values, and records a MATLAB exception before rethrowing it in VS Code. Put the wrapper around the function that owns the whole run, including final output writes.

```matlab
result = runTrackedJob("EEG batch", outputFolder, @processBatch, files, outputFolder);

function result = processBatch(job, files, outputFolder)
    result = cell(size(files));
    for k = 1:numel(files)
        job.report("Preprocessing", Progress=100*(k-1)/numel(files), ...
            Message="Starting recording " + k + " of " + numel(files) + ".");
        result{k} = preprocessRecording(files{k}, outputFolder);
    end
end
```

`preprocessRecording` stands for your existing function. If this code is in a script, place the local function beneath the script statements. Use a separate output folder for each concurrent run when those jobs write overlapping filenames.

[The EEG integration example](examples/run_eeg_pipeline.m) shows stage reporting around synchronization, preprocessing, AMICA, source localization, and STUDY generation. Supply your own function handles.

```matlab
steps = struct('synchronize', @alignTriggers, 'preprocess', @cleanEEG, ...
    'amica', @fitAMICA, 'localize', @fitSources, 'study', @saveStudy);
result = run_eeg_pipeline(input, outputFolder, steps);
```

- Call `job.report("AMICA", Message="Starting AMICA.")` before a blocking call. Omit `Progress` and `ETA` for a stage without a reliable estimate. A living MATLAB process remains **Running** during a quiet stage. Use **Last report** to see when it last reported.
- Supply `Progress=...` on a 0–100 scale when you can measure whole-job progress, or `ETA=estimatedFinish` as a MATLAB `datetime`. Each report sets its own progress and ETA. For tight loops, publish at stage boundaries or after a few seconds of work.
- If your AMICA wrapper launches an external executable directly, check its exit code and required outputs before returning. Raise a MATLAB exception if either check fails. For a detached process or cluster job, wait for and validate its terminal result before your tracked function returns.
- A MATLAB exception or an interrupted function that unwinds records **Failed**. A process termination with no final write is displayed as **Failed** once the server observes that the original process is gone. A frozen MATLAB process still appears **Running**, because Windows can only confirm that the original process is present.

## Expansion

- **Concurrent jobs.** Each run already has a separate file and card. Give runs descriptive names. For parallel workers, have the parent aggregate results and publish status. Archive old terminal snapshots outside the live folder as history grows.
- **AMICA and other variable-length stages.** Add an adapter that reports iterations if your installed AMICA version exposes a stable log format. Use measured timing across comparable runs before estimating completion. Validate outputs on completion.
- **Batch EEG and STUDY.** Report completed recordings and total recordings during preprocessing and synchronization. Use separate stage or per-recording statuses for expensive branches, and report STUDY completion after all required files have been saved.
- **Multiple machines.** Run a local agent on each machine to check process state there. Feed a central LAN dashboard through an authenticated endpoint with stable machine and run IDs, local buffering, and retry. Consider SQLite at the collector for searchable history.
- **Notifications.** Add a workstation-side watcher that polls for terminal transitions, deduplicates by run ID, and persists sent state across restarts. Windows notifications can stay local. Email or phone push away from the LAN needs a reachable mail or notification service, such as a provider, VPN, or self-hosted relay.

[MATLAB JSON encoding](https://www.mathworks.com/help/matlab/ref/jsonencode.html) · [MATLAB function cleanup](https://www.mathworks.com/help/matlab/matlab_prog/cleaning-up-when-the-function-completes.html) · [Windows process times](https://learn.microsoft.com/en-us/windows/win32/api/processthreadsapi/nf-processthreadsapi-getprocesstimes) · [Windows Firewall rule syntax](https://learn.microsoft.com/en-us/powershell/module/netsecurity/new-netfirewallrule) · [EEGLAB AMICA guide](https://sccn.ucsd.edu/~jason/amica_help.html)
