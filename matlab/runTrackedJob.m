function varargout = runTrackedJob(name, outputFolder, pipeline, varargin)
%RUNTRACKEDJOB Run pipeline(job, varargin{:}) and preserve its outputs and errors.
%   MathWorks onCleanup handles Ctrl+C when the function unwinds. The
%   dashboard handles exits that prevent MATLAB from running cleanup.
    job = JobStatus(name, outputFolder);
    cleanup = onCleanup(@() recordFailure(job, ...
        'MATLAB stopped the pipeline before it finished (for example, Ctrl+C).')); %#ok<NASGU>

    try
        [varargout{1:nargout}] = pipeline(job, varargin{:});
    catch failure
        recordFailure(job, failure.message);
        rethrow(failure)
    end
    job.complete();
end

function recordFailure(job, message)
    try
        job.failIfRunning(message);
    catch statusFailure
        % Keep the original pipeline error visible even if publishing fails.
        fprintf(2, 'Could not publish job failure: %s\n', statusFailure.message);
    end
end
