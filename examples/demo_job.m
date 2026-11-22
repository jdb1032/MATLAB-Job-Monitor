function demo_job(mode)
%DEMO_JOB Exercise the monitor without EEGLAB or EEG data.
    arguments
        mode (1,1) string {mustBeMember(mode, ["success", "fail", "quiet"])} = "success"
    end

    root = fileparts(fileparts(mfilename('fullpath')));
    outputFolder = fullfile(root, 'demo-output');
    runTrackedJob("EEG pipeline demo", outputFolder, @processDemo, mode, outputFolder);
end

function processDemo(job, mode, outputFolder)
    stages = ["Synchronization", "Preprocessing", "AMICA", ...
        "Source localization", "STUDY generation"];
    for k = 1:numel(stages)
        progress = 100 * (k - 1) / numel(stages);
        if k == 3 && mode == "quiet"
            job.report(stages(k), Message="Waiting for a simulated blocking AMICA call.");
            pause(45)
        else
            eta = datetime('now', 'TimeZone', 'UTC') + seconds(3 * (numel(stages) - k + 1));
            job.report(stages(k), Progress=progress, ETA=eta, ...
                Message="Starting " + stages(k) + ".");
            pause(3)
        end
        if k == 3 && mode == "fail"
            error('Demo:AMICA', 'Simulated AMICA failure for dashboard testing.');
        end
    end
    [ok, message] = mkdir(outputFolder);
    if ~ok
        error('Demo:Folder', '%s', message);
    end
    save(fullfile(outputFolder, 'demo-result.mat'), 'stages');
end
