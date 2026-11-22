classdef JobStatus < handle
    % One status file per run. Create through runTrackedJob for failure handling.
    properties (Access = private)
        Snapshot
        File
    end

    methods
        function obj = JobStatus(name, outputFolder)
            root = getenv('MATLAB_JOB_STATUS_DIR');
            if isempty(root)
                root = fullfile(fileparts(fileparts(mfilename('fullpath'))), 'status');
            end
            [ok, message] = mkdir(root);
            if ~ok
                error('JobStatus:Folder', '%s', message);
            end

            process = System.Diagnostics.Process.GetCurrentProcess();
            cleanup = onCleanup(@() process.Dispose()); %#ok<NASGU>
            started = process.StartTime;
            created = started.ToFileTimeUtc();
            folder = java.io.File(char(outputFolder));
            id = char(java.util.UUID.randomUUID());
            obj.File = fullfile(root, [id '.json']);
            now = JobStatus.timestamp(datetime('now', 'TimeZone', 'UTC'));
            obj.Snapshot = struct( ...
                'version', 1, 'id', id, 'name', char(name), 'state', 'Running', ...
                'stage', 'Starting', 'started_at', now, 'updated_at', now, ...
                'finished_at', '', 'eta_at', '', 'progress', NaN, ...
                'output_folder', char(folder.getAbsolutePath()), ...
                'pid', double(process.Id), 'process_created', sprintf('%d', created), ...
                'error', '', 'logs', {{}});
            obj.report("Starting", Message="Job started.");
        end

        function report(obj, stage, options)
            arguments
                obj (1,1) JobStatus
                stage (1,1) string
                options.Progress (1,1) double {mustBeReal} = NaN
                options.Message (1,1) string = ""
                options.ETA (1,1) datetime = NaT
            end
            obj.requireRunning();
            progress = options.Progress;
            if ~isnan(progress) && (progress < 0 || progress > 100)
                error('JobStatus:Progress', 'Progress must be between 0 and 100 or NaN.');
            end

            next = obj.Snapshot;
            next.stage = char(stage);
            next.progress = progress;
            next.eta_at = '';
            if ~isnat(options.ETA)
                eta = options.ETA;
                if isempty(eta.TimeZone)
                    eta.TimeZone = 'local';
                end
                next.eta_at = JobStatus.timestamp(eta);
            end
            obj.publish(next, options.Message);
        end

        function complete(obj)
            obj.requireRunning();
            next = obj.Snapshot;
            next.state = 'Completed';
            next.progress = 100;
            next.eta_at = '';
            obj.publish(next, "Job completed.");
        end

        function failIfRunning(obj, message)
            if strcmp(obj.Snapshot.state, 'Running')
                next = obj.Snapshot;
                next.state = 'Failed';
                next.error = char(message);
                next.error = next.error(1:min(end, 2000));
                next.eta_at = '';
                obj.publish(next, next.error);
            end
        end
    end

    methods (Access = private)
        function requireRunning(obj)
            if ~strcmp(obj.Snapshot.state, 'Running')
                error('JobStatus:Finished', 'This job has already finished.');
            end
        end

        function publish(obj, next, message)
            next.updated_at = JobStatus.timestamp(datetime('now', 'TimeZone', 'UTC'));
            if ~strcmp(next.state, 'Running')
                next.finished_at = next.updated_at;
            end
            if strlength(string(message)) > 0
                line = char(message);
                next.logs{end + 1} = struct('time', next.updated_at, ...
                    'message', line(1:min(end, 2000)));
                next.logs = next.logs(max(1, end - 29):end);
            end

            target = java.io.File(obj.File);
            temp = java.io.File.createTempFile('job-', '.tmp', target.getParentFile());
            cleanup = onCleanup(@() temp.delete()); %#ok<NASGU>
            path = char(temp.getAbsolutePath());
            [file, problem] = fopen(path, 'wb');
            if file < 0
                error('JobStatus:Write', '%s', problem);
            end
            bytes = unicode2native(jsonencode(next), 'UTF-8');
            closeFile = onCleanup(@() fclose(file));
            count = fwrite(file, bytes, 'uint8');
            clear closeFile
            if count ~= numel(bytes)
                error('JobStatus:Write', 'Incomplete status write to %s.', path);
            end

            % Windows readers or antivirus can briefly hold the destination open.
            options = javaArray('java.nio.file.CopyOption', 1);
            options(1) = java.nio.file.StandardCopyOption.ATOMIC_MOVE;
            for attempt = 1:20
                try
                    java.nio.file.Files.move(temp.toPath(), target.toPath(), options);
                    obj.Snapshot = next;
                    return
                catch failure
                    if attempt == 20
                        rethrow(failure)
                    end
                    pause(0.05)
                end
            end
        end
    end

    methods (Static, Access = private)
        function value = timestamp(instant)
            instant.TimeZone = 'UTC';
            instant.Format = "uuuu-MM-dd'T'HH:mm:ss.SSS'Z'";
            value = char(instant);
        end
    end
end
