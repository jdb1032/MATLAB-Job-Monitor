function ensureJobDashboardRunning()
%ENSUREJOBDASHBOARDRUNNING Start or reuse the workstation's dashboard.
    monitor = fileparts(fileparts(mfilename('fullpath')));
    launcher = fullfile(monitor, 'Start-MatlabJobMonitor.ps1');
    command = sprintf('powershell.exe -NoProfile -NonInteractive -File "%s"', launcher);
    [status, output] = system(command);
    if status == 0
        fprintf('%s', output);
    else
        fprintf(2, 'Could not start job dashboard: %s\n', strtrim(output));
    end
end

