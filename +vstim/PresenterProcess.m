classdef PresenterProcess < handle
    %PRESENTERPROCESS Run the Python presenter (python/vstim_present) as a child.
    %   Uses java.lang.ProcessBuilder so MATLAB can exchange line-oriented
    %   JSON messages over the child's stdin/stdout without blocking, keep
    %   the GUI responsive while a stimulus runs, and always terminate the
    %   child. The child's stderr (PsychoPy warnings, tracebacks) goes to
    %   LogFile and is attached to error messages and saved runs.
    %
    %   Messages from Python are stdout lines starting with MessagePrefix;
    %   anything else it prints is kept only as diagnostic output.

    properties (Constant)
        MessagePrefix = "@@VSTIM "
    end

    properties (SetAccess = private)
        LogFile string = ""
        CommandLine string = ""
        OtherOutput string = strings(0, 1)
    end

    properties (Access = private)
        Process
        Stream
        Pending uint8 = uint8.empty(1, 0)
        Drained logical = false
        Writer
        InputClosed logical = false
    end

    methods
        function obj = PresenterProcess(pythonExecutable, arguments, logFile)
            if ~usejava('jvm')
                error('vstim:JavaRequired', ...
                    ['MATLAB must run with Java (the default) to start the ' ...
                     'PsychoPy presenter.'])
            end
            pythonRoot = vstim.presenterPythonRoot();
            command = [cellstr(string(pythonExecutable)), ...
                {'-u', '-m', 'vstim_present'}, cellstr(string(arguments))];
            obj.CommandLine = strjoin(string(command), " ");
            obj.LogFile = string(logFile);

            builder = java.lang.ProcessBuilder(command);
            builder.directory(java.io.File(char(pythonRoot)));
            environment = builder.environment();
            environment.put('PYTHONUNBUFFERED', '1');
            environment.put('PYTHONIOENCODING', 'utf-8');
            existing = environment.get('PYTHONPATH');
            if isempty(existing)
                environment.put('PYTHONPATH', char(pythonRoot));
            else
                environment.put('PYTHONPATH', [char(pythonRoot) pathsep char(existing)]);
            end
            builder.redirectError(java.io.File(char(logFile)));
            try
                obj.Process = builder.start();
            catch startError
                error('vstim:PresenterStartFailed', ...
                    'Could not start the Python presenter:\n  %s\n%s', ...
                    obj.CommandLine, startError.message)
            end
            % Bytes are read directly: InputStreamReader.ready() does not
            % report data waiting in a Windows process pipe from MATLAB.
            obj.Stream = obj.Process.getInputStream();
            obj.Writer = java.io.BufferedWriter(java.io.OutputStreamWriter( ...
                obj.Process.getOutputStream(), 'UTF-8'));
        end

        function messages = readMessages(obj)
            %READMESSAGES Decode every complete message available now.
            messages = {};
            prefix = obj.MessagePrefix;
            for line = obj.availableLines()
                text = line;
                if startsWith(text, prefix)
                    try
                        messages{end+1} = jsondecode( ...
                            char(extractAfter(text, strlength(prefix)))); %#ok<AGROW>
                    catch
                        obj.OtherOutput(end+1, 1) = "Undecodable: " + text;
                    end
                elseif strlength(text) > 0
                    obj.OtherOutput(end+1, 1) = text;
                    if numel(obj.OtherOutput) > 200
                        obj.OtherOutput = obj.OtherOutput(end-199:end);
                    end
                end
            end
        end

        function sent = send(obj, message)
            %SEND Write one JSON command line; false if the child is gone.
            sent = false;
            if obj.InputClosed
                return
            end
            try
                obj.Writer.write([char(jsonencode(message)) newline]);
                obj.Writer.flush();
                sent = true;
            catch
                obj.InputClosed = true;
            end
        end

        function closeInput(obj)
            if ~obj.InputClosed
                try
                    obj.Writer.close();
                catch
                end
                obj.InputClosed = true;
            end
        end

        function running = isRunning(obj)
            running = ~isempty(obj.Process) && obj.Process.isAlive();
        end

        function code = exitCode(obj)
            code = NaN;
            if ~isempty(obj.Process) && ~obj.Process.isAlive()
                code = double(obj.Process.exitValue());
            end
        end

        function exited = waitForExit(obj, timeoutSec)
            started = tic;
            while obj.isRunning() && toc(started) < timeoutSec
                pause(0.05);
            end
            exited = ~obj.isRunning();
        end

        function terminate(obj, graceSec)
            %TERMINATE Close stdin (the presenter then stops cleanly and
            % lowers the TTL), wait, and kill the process if still running.
            if nargin < 2
                graceSec = 5;
            end
            obj.closeInput();
            if obj.waitForExit(graceSec)
                return
            end
            obj.Process.destroy();
            if ~obj.waitForExit(2)
                obj.Process.destroyForcibly();
                obj.waitForExit(2);
            end
        end

        function text = logTail(obj, maxCharacters)
            %LOGTAIL The end of the presenter's stderr log.
            if nargin < 2
                maxCharacters = 4000;
            end
            text = "";
            if strlength(obj.LogFile) > 0 && isfile(obj.LogFile)
                text = string(fileread(obj.LogFile));
                if strlength(text) > maxCharacters
                    text = "..." + extractAfter(text, ...
                        strlength(text) - maxCharacters);
                end
            end
        end

        function delete(obj)
            if obj.isRunning()
                obj.terminate(1);
            end
        end
    end

    methods (Access = private)
        function lines = availableLines(obj)
            %AVAILABLELINES Complete lines that can be read without blocking.
            lines = strings(1, 0);
            exited = ~obj.Process.isAlive();
            try
                count = obj.Stream.available();
            catch
                count = 0;            % stream closed
            end
            if exited && ~obj.Drained
                % The child has exited, so reading to end-of-stream cannot
                % block; available() may report 0 for a closed pipe.
                obj.Drained = true;
                received = zeros(1, 0, 'uint8');
                try
                    value = obj.Stream.read();
                    while value >= 0
                        received(end+1) = uint8(value); %#ok<AGROW>
                        value = obj.Stream.read();
                    end
                catch
                end
                obj.Pending = [obj.Pending, received, uint8(10)];
            elseif count > 0
                received = zeros(1, count, 'uint8');
                for k = 1:count
                    value = obj.Stream.read();
                    if value < 0
                        received = received(1:k-1);
                        break
                    end
                    received(k) = uint8(value);
                end
                obj.Pending = [obj.Pending, received];
            end
            breaks = find(obj.Pending == 10);
            if isempty(breaks)
                return
            end
            complete = obj.Pending(1:breaks(end));
            obj.Pending = obj.Pending(breaks(end)+1:end);
            text = string(native2unicode(complete, 'UTF-8'));
            lines = split(text, newline)';
            lines = strip(lines(1:end-1), 'right', char(13));
        end
    end
end
