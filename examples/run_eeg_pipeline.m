function result = run_eeg_pipeline(input, outputFolder, steps)
%RUN_EEG_PIPELINE Example wiring for existing pipeline functions.
%   The first four handles receive (data, outputFolder) and return data.
%   The study handle receives the same arguments and returns the saved result.
    result = runTrackedJob("EEG pipeline", outputFolder, ...
        @processEEG, input, outputFolder, steps);
end

function result = processEEG(job, input, outputFolder, steps)
    [ok, message] = mkdir(outputFolder);
    if ~ok
        error('EEGPipeline:Folder', '%s', message);
    end

    job.report("Synchronization", Message="Aligning EEG and external triggers.");
    eeg = steps.synchronize(input, outputFolder);

    job.report("Preprocessing", Message="Filtering and rejecting artifacts.");
    eeg = steps.preprocess(eeg, outputFolder);

    job.report("AMICA", Message="Waiting for AMICA and validating its outputs.");
    eeg = steps.amica(eeg, outputFolder);

    job.report("Source localization", Message="Fitting source models.");
    eeg = steps.localize(eeg, outputFolder);

    job.report("STUDY generation", Message="Building and saving the STUDY.");
    result = steps.study(eeg, outputFolder);
end
