classdef o1board < handle
    %O1BOARD  Connection to a T3 Gemstone O1 over SSH: commands, files, running models, run on boot.
    %
    %   o = o1board                      gemstone@192.168.7.2 with the key ~/.ssh/id_ed25519 (defaults of o1_names)
    %   o = o1board(ip, user, keyfile)   another address, user or key; [] keeps the default
    %   o = o1board(..., 'Port', 22, 'ConnectTimeout', 5, 'BuildFolder', '/home/<user>/o1-simulink-build',
    %               'Connect', true)
    %
    %   The constructor logs in once to check the link and to read hostAddress; 'Connect', false skips that. Every call
    %   runs the computer's own ssh or scp client (macOS, Linux, Windows 10 or later) with key-based login only.
    %
    %   Commands and files
    %     out = system(o, cmd)              run cmd in sh on the board; error if it fails (output: stdout and stderr)
    %     [out, status] = system(o, cmd)    no error; status is the exit status
    %     out = system(o, cmd, 'sudo')      run cmd as root through sudo -n
    %     putFile(o, local, remote)         copy a file or folder to the board (remote: default the home folder)
    %     getFile(o, remote, local)         copy files from the board (local: default the current folder; * and ?)
    %     deleteFile(o, remote)             delete files on the board (* and ?; folders are left alone)
    %     openShell(o)                      terminal window with an SSH login to the board
    %     reboot(o, 'Confirm', true)        stop the running models, then reboot the board
    %
    %   Models (programs built for the O1 with o1_prepare_model or o1_codegen)
    %     t = listModels(o)                 running models: name, pid, user, start time, policy, priority, files, unit
    %     tf = isModelRunning(o, name)
    %     runModel(o, name)                 start the newest build of model `name` from BuildFolder
    %     stopModel(o, name)                SIGTERM, then SIGKILL after 'Timeout' s; the safe-stop guardian then sets
    %                                       the PWM and digital outputs to their safe values
    %     txt = getLog(o, name)             the program's <executable>.log
    %
    %   Run on boot (systemd unit o1-model-<name>.service; needs passwordless sudo on the board)
    %     addRunOnBoot(o, name), removeRunOnBoot(o, name), t = getRunOnBoot(o)
    %
    %   See also o1_check_board, o1_connect, o1_prepare_model.
    %
    %   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

    properties (SetAccess = private)
        ip                      % board address
        user                    % login on the board
        keyfile                 % private key on this computer ('' = ssh's own defaults and agent)
        port = 22               % SSH port
        hostAddress = ''        % address the board sees for this computer (first field of SSH_CLIENT)
    end

    properties
        buildFolder             % remote build folder that coder.make.configureToolchainForRemoteBuild uses
        connectTimeout = 5      % seconds to wait for the board to answer
    end

    properties (Hidden)
        % Commands used on this computer and on the board. Tests replace them (a fake ssh, a fake unit folder).
        sshCommand = 'ssh'
        scpCommand = 'scp'
        sudoCommand = 'sudo -n'
        systemctlCommand = 'systemctl'
        unitFolder = '/etc/systemd/system'
    end

    methods
        function o = o1board(ip, user, keyfile, opts)
            arguments
                ip = ''
                user = ''
                keyfile = ''
                opts.Port (1,1) double {mustBeInteger, mustBePositive} = 22
                opts.ConnectTimeout (1,1) double {mustBePositive} = 5
                opts.BuildFolder = ''
                opts.Connect (1,1) logical = true
                opts.SSHCommand = 'ssh'     % for tests
                opts.SCPCommand = 'scp'     % for tests
            end
            n = o1_names();
            if isempty(ip), ip = n.default_ip; end
            if isempty(user), user = n.default_user; end
            ip = char(ip); user = char(user); keyfile = char(keyfile);
            if isempty(regexp(ip, '^[A-Za-z0-9.:-]+$', 'once')) || startsWith(ip, '-')
                error('o1board:address', 'Board address "%s" is not a host name or an IP address.', ip);
            end
            if isempty(regexp(user, '^[A-Za-z_][A-Za-z0-9_.-]*$', 'once'))
                error('o1board:user', 'User name "%s" is not a valid Linux user name.', user);
            end
            if isempty(keyfile)
                home = getenv('HOME');
                if isempty(home), home = getenv('USERPROFILE'); end      % Windows
                k = fullfile(home, '.ssh', 'id_ed25519');
                if isfile(k), keyfile = k; end                          % else ssh's own defaults and agent
            elseif ~isfile(keyfile)
                error('o1board:key', 'Key file %s does not exist.', keyfile);
            end
            o.ip = ip;
            o.user = user;
            o.keyfile = keyfile;
            o.port = opts.Port;
            o.connectTimeout = opts.ConnectTimeout;
            o.sshCommand = char(opts.SSHCommand);
            o.scpCommand = char(opts.SCPCommand);
            if isempty(opts.BuildFolder)
                o.buildFolder = ['/home/' user '/o1-simulink-build'];
            else
                o.buildFolder = char(opts.BuildFolder);
            end
            if opts.Connect
                out = o.call('printf ''O1HELLO|%s|%s\n'' "${SSH_CLIENT%% *}" "$(uname -r)"', 'o1board:connect');
                tok = regexp(out, 'O1HELLO\|([^|\n]*)\|', 'tokens', 'once');
                if isempty(tok)
                    error('o1board:connect', 'Unexpected answer from %s:\n%s', o.target(), out);
                end
                o.hostAddress = strtrim(tok{1});
            end
        end

        function set.buildFolder(o, f)
            f = char(f);
            if isempty(regexp(f, '^/[A-Za-z0-9_./+-]*$', 'once'))
                error('o1board:path', ['Build folder "%s" must be an absolute path of letters, digits and / . _ + - ' ...
                       '(it is written into systemd units and remote commands).'], f);
            end
            o.buildFolder = f;
        end

        % ---------------------------------------------------------------------------------- commands and files
        function [out, status] = system(o, cmd, how)
            %SYSTEM  Run a command in sh on the board.
            %   out = system(o, cmd)            output (stdout and stderr); error if the exit status is not 0
            %   [out, status] = system(o, cmd)  no error; status is the exit status
            %   ... = system(o, cmd, 'sudo')    as root through sudo -n (passwordless sudo needed)
            %   cmd goes to the board unchanged: no shell on this computer sees it, so $, quotes and backslashes
            %   mean what they mean in sh on the board. Its stdin is /dev/null.
            arguments
                o (1,1) o1board
                cmd {mustBeTextScalar}
                how {mustBeMember(how, {'', 'sudo'})} = ''
            end
            cmd = char(cmd);
            if strcmp(how, 'sudo')
                body = sprintf('%s sh -c %s', o.sudoCommand, o1board.remoteQuote(cmd));
            else
                body = cmd;
            end
            [status, out] = o.run(sprintf('{\n%s\n} < /dev/null\n', body));
            if strcmp(how, 'sudo') && status ~= 0 && contains(out, 'sudo: ')
                error('o1board:sudo', '%s', o.sudoMessage(out));
            end
            if nargout < 2 && status ~= 0
                error('o1board:command', 'Command failed on %s (exit status %d):\n%s', o.target(), status, out);
            end
        end

        function putFile(o, localSource, remoteDestination)
            %PUTFILE  Copy a file or folder (or files matched by * and ?) from this computer to the board.
            %   putFile(o, local)           into the home folder of the user
            %   putFile(o, local, remote)   to a remote file or folder (a folder must exist)
            arguments
                o (1,1) o1board
                localSource {mustBeTextScalar}
                remoteDestination {mustBeTextScalar} = ''
            end
            remote = o1board.checkRemotePath(char(remoteDestination), false);
            d = dir(char(localSource));
            d = d(~ismember({d.name}, {'.', '..'}));
            if isfolder(char(localSource))
                files = {char(localSource)};
            elseif isempty(d)
                error('o1board:notFound', 'No file %s on this computer.', localSource);
            else
                files = fullfile({d.folder}, {d.name});
            end
            args = cellfun(@(f) o1board.localQuote(f), files, 'UniformOutput', false);
            o.scp([{'-r'}, args, {o1board.localQuote(o.remoteSpec(remote))}]);
        end

        function getFile(o, remoteSource, localDestination)
            %GETFILE  Copy files from the board to this computer.
            %   getFile(o, remote)          into the current folder; * and ? match several files
            %   getFile(o, remote, local)   to a local file or folder
            arguments
                o (1,1) o1board
                remoteSource {mustBeTextScalar}
                localDestination {mustBeTextScalar} = pwd
            end
            remote = o1board.checkRemotePath(char(remoteSource), true);
            if isempty(remote)
                error('o1board:path', 'Give the remote file to copy.');
            end
            o.scp({o1board.localQuote(o.remoteSpec(remote)), o1board.localQuote(char(localDestination))});
        end

        function n = deleteFile(o, remoteFile)
            %DELETEFILE  Delete files on the board; * and ? match several. Folders are not deleted.
            %   n = deleteFile(o, remote) returns the number of files deleted.
            arguments
                o (1,1) o1board
                remoteFile {mustBeTextScalar}
            end
            pat = o1board.remoteQuote(char(remoteFile), true);
            body = sprintf(['set -- %s\n' ...
                'if [ ! -e "$1" ] && [ ! -L "$1" ]; then echo "O1DEL none"; exit 0; fi\n' ...
                '_n=0\n' ...
                'for _f in "$@"; do\n' ...
                '  if [ -d "$_f" ] && [ ! -L "$_f" ]; then echo "O1DEL folder $_f"; continue; fi\n' ...
                '  rm -f -- "$_f" && _n=$((_n + 1))\n' ...
                'done\n' ...
                'echo "O1DEL removed $_n"\n'], pat);
            out = o.call(body);
            if contains(out, 'O1DEL none')
                warning('o1board:notFound', 'No file %s on the board.', remoteFile);
            end
            for f = regexp(out, 'O1DEL folder ([^\n]*)', 'tokens')
                warning('o1board:folder', '%s is a folder; not deleted.', f{1}{1});
            end
            tok = regexp(out, 'O1DEL removed (\d+)', 'tokens', 'once');
            n = 0;
            if ~isempty(tok), n = str2double(tok{1}); end
        end

        function cmd = openShell(o, opts)
            %OPENSHELL  Open a terminal window with an SSH login to the board.
            %   openShell(o)   Terminal on macOS, a console window on Windows, the desktop's terminal on Linux
            %   cmd = openShell(o, 'Open', false) returns the command without running it.
            arguments
                o (1,1) o1board
                opts.Open (1,1) logical = true
                opts.Platform {mustBeMember(opts.Platform, {'mac', 'win', 'linux'})} = o1board.platform()
            end
            if strcmp(opts.Platform, 'win'), style = 'cmd'; else, style = 'sh'; end
            line = strjoin([o.sshArgs(false, style), {o1board.localQuote(o.target(), style)}], ' ');
            switch opts.Platform
                case 'win'
                    cmd = ['start "O1 shell" ' line];
                case 'mac'
                    f = [tempname '.command'];
                    cmd = ['open ' o1board.localQuote(f, 'sh')];
                case 'linux'
                    f = [tempname '.sh'];
                    term = 'x-terminal-emulator';
                    if opts.Open
                        term = o1board.linuxTerminal();
                    end
                    if strcmp(term, 'gnome-terminal')
                        cmd = sprintf('gnome-terminal -- sh %s &', o1board.localQuote(f, 'sh'));
                    else
                        cmd = sprintf('%s -e sh %s &', term, o1board.localQuote(f, 'sh'));
                    end
            end
            if ~opts.Open
                return
            end
            if ~strcmp(opts.Platform, 'win')
                % a small script removes itself and then runs ssh: no quoting through the terminal program
                o1board.writeText(f, sprintf('#!/bin/sh\nrm -f "$0"\nexec %s\n', line));
                builtin('system', ['chmod 700 ' o1board.localQuote(f, 'sh')]);
            end
            [st, out] = builtin('system', cmd);
            if st ~= 0
                error('o1board:shell', 'Could not open a terminal (%s):\n%s', cmd, out);
            end
        end

        function reboot(o, opts)
            %REBOOT  Reboot the board. Does nothing unless called as reboot(o, 'Confirm', true).
            %   Running models are stopped first (their safe-stop guardians set the outputs); models with run on
            %   boot start again when the board is up. 'Wait', true (default) waits until the board answers again
            %   (at most 'Timeout' s, default 180).
            arguments
                o (1,1) o1board
                opts.Confirm (1,1) logical = false
                opts.Wait (1,1) logical = true
                opts.Timeout (1,1) double {mustBePositive} = 180
            end
            if ~opts.Confirm
                error('o1board:reboot', ['reboot(o) alone does not reboot. Call reboot(o, ''Confirm'', true) to ' ...
                       'stop the running models and reboot %s.'], o.target());
            end
            o.requireSudo('Reboot');
            t = o.listModels();
            for k = 1:height(t)
                if strlength(t.service(k)) == 0
                    o.stopModel(t.executable(k));
                end
            end
            [st, out] = o.run(sprintf('{\n%s %s reboot\n} < /dev/null\n', o.sudoCommand, o.systemctlCommand), true);
            if st ~= 0 && st ~= 255
                error('o1board:reboot', 'Reboot failed on %s:\n%s', o.target(), out);
            end
            fprintf('%s is rebooting\n', o.target());
            if ~opts.Wait
                return
            end
            t0 = tic;
            pause(10);
            while toc(t0) < opts.Timeout
                [st, ~] = o.run(sprintf('{\ntrue\n} < /dev/null\n'), true);
                if st == 0
                    fprintf('%s answers again after %.0f s\n', o.target(), toc(t0));
                    return
                end
                pause(3);
            end
            error('o1board:noAnswer', 'No answer from %s within %g s after the reboot.', o.target(), opts.Timeout);
        end

        % ---------------------------------------------------------------------------------------------- models
        function t = listModels(o)
            %LISTMODELS  Simulink programs built for the O1 that run on the board now.
            %   t = listModels(o) returns a table: name, pid, user, started (board clock), policy, priority,
            %   executable, log, service (systemd unit when it runs on boot). The safe-stop guardian of each program
            %   is not listed. Without an output argument the list is printed.
            arguments
                o (1,1) o1board
            end
            out = o.call(o.withLib('o1_list'));
            t = o1board.parseModels(out);
            if nargout == 0
                o.printModels(t);
                clear t
            end
        end

        function tf = isModelRunning(o, name)
            %ISMODELRUNNING  True if a program of model `name` (or with this executable path) runs on the board.
            arguments
                o (1,1) o1board
                name {mustBeTextScalar}
            end
            tf = any(o1board.matchModel(o.listModels(), name));
        end

        function pid = runModel(o, name, opts)
            %RUNMODEL  Start a model that was built for the O1 (slbuild after o1_prepare_model, or o1_codegen) on the board.
            %   runModel(o, name)           the newest executable called `name` in BuildFolder
            %   runModel(o, '/path/exe')    this executable
            %   pid = runModel(..., 'Wait', 1) checks after 'Wait' seconds that it still runs.
            %   It starts as Simulink starts it: setcap for real-time priority and locked memory (sudo -n), output
            %   to <executable>.log, and in its own session so that it keeps running after this call. A model built
            %   with external mode waits until Simulink connects; build with ExtMode 'off' to run on its own.
            arguments
                o (1,1) o1board
                name {mustBeTextScalar}
                opts.Wait (1,1) double {mustBeNonnegative} = 1
            end
            [exe, kind] = o.findExecutable(name);
            if ~contains(kind, 'o1')
                error('o1board:notModel', ['%s is not a program built with o1_prepare_model (its executable does ' ...
                       'not contain the real-time main of this package).'], exe);
            end
            running = o.listModels();
            if any(running.executable == exe)
                error('o1board:running', 'Model %s already runs on the board (pid %d). Stop it with stopModel.', ...
                      o1board.modelName(exe), running.pid(find(running.executable == exe, 1)));
            end
            out = o.call(o.withLib(sprintf('o1_start %s %g', o1board.remoteQuote(exe), opts.Wait)));
            tok = regexp(out, 'O1RUN pid (\d+)', 'tokens', 'once');
            if isempty(tok)
                error('o1board:start', 'Could not start %s:\n%s', exe, out);
            end
            pid = str2double(tok{1});
            if contains(out, 'O1RUN ended')
                error('o1board:start', 'Model %s ended within %g s. Its log %s.log:\n%s', ...
                      o1board.modelName(exe), opts.Wait, exe, o.call(sprintf('tail -n 30 %s', ...
                      o1board.remoteQuote([exe '.log']))));
            end
            fprintf('started %s on %s (pid %d); log %s.log\n', o1board.modelName(exe), o.target(), pid, exe);
            if contains(kind, 'extmode')
                fprintf(['  built with external mode: it waits until Simulink connects (to run on its own, ' ...
                         'build it with ExtMode ''off'')\n']);
            end
            if nargout == 0
                clear pid
            end
        end

        function result = stopModel(o, name, opts)
            %STOPMODEL  Stop a running model on the board.
            %   stopModel(o, name)   SIGTERM to the program, which then ends its step loop and runs the model's
            %                        terminate function; SIGKILL if it still runs after 'Timeout' s (default 5).
            %                        The program's safe-stop guardian is never signaled: when the program has
            %                        ended, in either way, it sets the PWM and digital outputs to their safe values.
            %   A model started by its run-on-boot unit is stopped with systemctl stop, so that the unit does not
            %   restart it. result: 'terminated', 'killed', 'not running' (or a cell array for several programs).
            arguments
                o (1,1) o1board
                name {mustBeTextScalar}
                opts.Timeout (1,1) double {mustBePositive} = 5
            end
            t = o.listModels();
            rows = find(o1board.matchModel(t, name));
            if isempty(rows)
                fprintf('%s is not running on %s\n', name, o.target());
                result = 'not running';
                if nargout == 0, clear result; end
                return
            end
            res = cell(1, numel(rows));
            for k = 1:numel(rows)
                r = t(rows(k), :);
                if strlength(r.service) > 0
                    o.requireSudo('Stopping a model started by its run-on-boot unit');
                    o.call(sprintf('%s %s stop %s', o.sudoCommand, o.systemctlCommand, r.service));
                    res{k} = 'terminated';
                    fprintf('stopped %s (pid %d) with systemctl stop %s\n', r.name, r.pid, r.service);
                else
                    out = o.call(o.withLib(sprintf('o1_stop %d %d', r.pid, round(10 * opts.Timeout))), ...
                                 'o1board:stop', true);
                    if contains(out, 'O1STOP denied')
                        error('o1board:stop', ['Cannot signal %s (pid %d, user %s): it runs as another user and ' ...
                               'sudo -n is not allowed.'], r.name, r.pid, r.user);
                    elseif contains(out, 'O1STOP alive')
                        error('o1board:stop', '%s (pid %d) still runs after SIGKILL.', r.name, r.pid);
                    elseif contains(out, 'O1STOP killed')
                        res{k} = 'killed';
                    else
                        res{k} = 'terminated';
                    end
                    g = regexp(out, 'guardian-running (\d+)', 'tokens', 'once');
                    note = '';
                    if ~isempty(g)
                        note = sprintf('; its guardian (pid %s) still runs', g{1});
                    end
                    fprintf('stopped %s (pid %d): %s%s\n', r.name, r.pid, res{k}, note);
                end
                summary = regexp(o.call(sprintf('tail -n 5 %s 2>/dev/null; true', ...
                                 o1board.remoteQuote(char(r.log)))), '[^\n]*steps \d+[^\n]*', 'match', 'once');
                if ~isempty(summary)
                    fprintf('  %s\n', summary);
                end
            end
            if nargout > 0
                result = res;
                if isscalar(res), result = res{1}; end
            end
        end

        function txt = getLog(o, name, opts)
            %GETLOG  The program's log, <executable>.log, of a running model or of the newest build of `name`.
            %   txt = getLog(o, name)              the whole file
            %   txt = getLog(o, name, 'Tail', n)   its last n lines
            arguments
                o (1,1) o1board
                name {mustBeTextScalar}
                opts.Tail (1,1) double {mustBeNonnegative} = Inf
            end
            t = o.listModels();
            rows = find(o1board.matchModel(t, name), 1);
            if isempty(rows)
                log = [o.findExecutable(name) '.log'];
            else
                log = char(t.log(rows));
            end
            if isinf(opts.Tail)
                body = sprintf('cat -- %s', o1board.remoteQuote(log));
            else
                body = sprintf('tail -n %d -- %s', opts.Tail, o1board.remoteQuote(log));
            end
            [out, st] = o.system(body);
            if st ~= 0
                error('o1board:notFound', 'No log %s on the board.', log);
            end
            if nargout == 0
                fprintf('%s', out);
                clear txt
            else
                txt = out;
            end
        end

        % ---------------------------------------------------------------------------------------- run on boot
        function addRunOnBoot(o, name, opts)
            %ADDRUNONBOOT  Start model `name` at every boot of the board (systemd unit o1-model-<name>.service).
            %   addRunOnBoot(o, name)                 the newest build of `name` in BuildFolder
            %   addRunOnBoot(..., 'Restart', 'no')    'no' (default): a program that ends or crashes stays stopped,
            %                                         with its outputs at their safe values; 'on-failure': started
            %                                         again 2 s after a crash or an error exit, at most 5 times a
            %                                         minute; 'always': also after a normal end
            %   addRunOnBoot(..., 'StartNow', true)   also start it now
            %   addRunOnBoot(..., 'Executable', path) this executable instead
            %   The model must be built without external mode (ExtMode 'off'). The unit runs it as the SSH user with the rights a
            %   start from Simulink gives it (CAP_SYS_NICE, CAP_IPC_LOCK), or as root for models with the TIDL block.
            %   Output goes to <executable>.log; when the program ends, its last 20 lines go to the journal
            %   (journalctl -u o1-model-<name>). Needs passwordless sudo on the board (sudo -n).
            arguments
                o (1,1) o1board
                name {mustBeTextScalar}
                opts.Restart {mustBeMember(opts.Restart, {'no', 'on-failure', 'always'})} = 'no'
                opts.StartNow (1,1) logical = false
                opts.Executable {mustBeTextScalar} = ''
            end
            o.requireSudo('Run on boot');
            if strlength(opts.Executable) > 0
                [exe, kind] = o.findExecutable(opts.Executable);
            else
                [exe, kind] = o.findExecutable(name);
            end
            model = o1board.modelName(exe);
            if ~contains(kind, 'o1')
                error('o1board:notModel', '%s is not a program built with o1_prepare_model.', exe);
            end
            if contains(kind, 'extmode')
                error('o1board:extmode', ['%s was built with external mode: at boot it would wait for Simulink. ' ...
                       'Build it without external mode, then add it again:\n  set_param(''%s'', ''ExtMode'', ' ...
                       '''off''); o1_prepare_model(''%s''); slbuild(''%s'')'], exe, model, model, model);
            end
            unit = o1board.runOnBootUnit(model, exe, o.user, 'Restart', opts.Restart, ...
                                         'NeedsRoot', contains(kind, 'root'));
            file = [o.unitFolder '/o1-model-' model '.service'];
            sudo = o.sudoCommand; sc = o.systemctlCommand; u = ['o1-model-' model '.service'];
            body = sprintf(['_t=$(mktemp) || exit 4\n' ...
                'cat > "$_t" <<''O1_UNIT_END''\n%sO1_UNIT_END\n' ...
                'if ! %s install -m 0644 "$_t" %s; then rm -f "$_t"; echo "O1RB install-failed"; exit 4; fi\n' ...
                'rm -f "$_t"\n' ...
                '%s %s daemon-reload && %s %s enable %s || { echo "O1RB enable-failed"; exit 5; }\n' ...
                '%s\n' ...
                'if command -v systemd-analyze >/dev/null 2>&1; then\n' ...
                '  _v=$(systemd-analyze verify %s 2>&1) || printf "O1RB verify %%s\\n" "$_v"\n' ...
                'fi\n' ...
                'echo "O1RB ok"\n'], unit, sudo, o1board.remoteQuote(file), sudo, sc, sudo, sc, u, ...
                o1board.ternary(opts.StartNow, sprintf('%s %s restart %s', sudo, sc, u), ':'), ...
                o1board.remoteQuote(file));
            out = o.call(body, 'o1board:runOnBoot', true);
            if ~contains(out, 'O1RB ok')
                error('o1board:runOnBoot', 'Could not install %s on %s:\n%s', u, o.target(), out);
            end
            v = regexp(out, 'O1RB verify ([^\n]*(\n(?!O1RB)[^\n]*)*)', 'tokens', 'once');
            if ~isempty(v)
                warning('o1board:verify', 'systemd-analyze verify %s reported:\n%s', file, v{1});
            end
            fprintf(['%s runs at boot: unit %s (Restart=%s)%s\n  executable %s\n  log %s.log; ' ...
                     'journal: journalctl -u %s\n'], model, u, opts.Restart, ...
                    o1board.ternary(opts.StartNow, ', started now', ''), exe, exe, u);
        end

        function removeRunOnBoot(o, name)
            %REMOVERUNONBOOT  Remove the run-on-boot unit of model `name`; stops the program if the unit runs it.
            arguments
                o (1,1) o1board
                name {mustBeTextScalar}
            end
            model = o1board.checkModelName(name);
            u = ['o1-model-' model '.service'];
            file = [o.unitFolder '/' u];
            o.requireSudo('Run on boot');
            sudo = o.sudoCommand; sc = o.systemctlCommand;
            body = sprintf(['if [ ! -f %s ]; then echo "O1RM none"; exit 0; fi\n' ...
                '%s %s disable --now %s\n' ...
                '%s rm -f %s && %s %s daemon-reload && echo "O1RM removed"\n'], ...
                o1board.remoteQuote(file), sudo, sc, u, sudo, o1board.remoteQuote(file), sudo, sc);
            out = o.call(body, 'o1board:runOnBoot', true);
            if contains(out, 'O1RM none')
                fprintf('%s has no run-on-boot unit on %s\n', model, o.target());
            elseif contains(out, 'O1RM removed')
                fprintf('removed %s from %s; %s no longer starts at boot\n', u, o.target(), model);
            else
                error('o1board:runOnBoot', 'Could not remove %s:\n%s', u, out);
            end
        end

        function t = getRunOnBoot(o)
            %GETRUNONBOOT  Models that start at boot: table of model, unit, enabled, active, user, restart,
            %   executable. Without an output argument the list is printed.
            arguments
                o (1,1) o1board
            end
            out = o.call(o.withLib(sprintf('o1_units %s %s', o1board.remoteQuote(o.unitFolder), ...
                                           o.systemctlCommand)));
            tok = regexp(out, '(?m)^O1U\|([^|]*)\|([^|]*)\|([^|]*)\|([^|]*)\|([^|]*)\|([^\n]*)$', 'tokens');
            t = table('Size', [numel(tok) 7], 'VariableTypes', repmat({'string'}, 1, 7), ...
                      'VariableNames', {'model', 'unit', 'enabled', 'active', 'user', 'restart', 'executable'});
            for k = 1:numel(tok)
                v = string(strtrim(tok{k}));
                t(k, :) = {erase(extractBefore(v(1), '.service'), 'o1-model-'), v(1), v(2), v(3), v(4), v(5), v(6)};
            end
            if nargout == 0
                if isempty(tok)
                    fprintf('no model starts at boot on %s\n', o.target());
                else
                    disp(t);
                end
                clear t
            end
        end
    end

    % -------------------------------------------------------------------------------------- static helpers
    methods (Static)
        function q = localQuote(s, style)
            %LOCALQUOTE  Quote one argument for the shell that MATLAB's system() uses on this computer.
            %   style 'sh' (macOS, Linux: sh, bash, zsh, dash) or 'cmd' (Windows cmd.exe, then the C runtime's
            %   argument parser of ssh.exe/scp.exe); default: the style of this computer.
            %   sh:  plain if only letters, digits and _ . / : @ , + - (not starting with -); else in single quotes,
            %        with ' written as '\''.
            %   cmd: plain if only letters, digits and _ . / \ : @ + -; else in double quotes, with trailing
            %        backslashes doubled. ", %, ! and control characters cannot be passed safely through cmd.exe
            %        and give an error.
            arguments
                s {mustBeTextScalar}
                style {mustBeMember(style, {'sh', 'cmd'})} = o1board.ternary(ispc, 'cmd', 'sh')
            end
            s = char(s);
            if any(s < 32 | s == 127)
                error('o1board:quote', 'Argument "%s" contains control characters.', s);
            end
            if strcmp(style, 'sh')
                if ~isempty(s) && ~isempty(regexp(s, '^[A-Za-z0-9_./:@,+][A-Za-z0-9_./:@,+-]*$', 'once'))
                    q = s;
                else
                    q = ['''' strrep(s, '''', '''\''''') ''''];
                end
            else
                if any(ismember(s, '"%!'))
                    error('o1board:quote', ['Argument "%s" contains ", %% or !, which cannot be passed through ' ...
                           'cmd.exe safely. Rename the file or folder.'], s);
                end
                if ~isempty(s) && ~isempty(regexp(s, '^[A-Za-z0-9_./\\:@+][A-Za-z0-9_./\\:@+-]*$', 'once'))
                    q = s;
                else
                    nb = numel(s) - numel(regexprep(s, '\\+$', ''));
                    q = ['"' s repmat('\', 1, nb) '"'];
                end
            end
        end

        function q = remoteQuote(s, glob)
            %REMOTEQUOTE  Quote a string for sh on the board (single quotes; ' written as '\'').
            %   remoteQuote(s, true) leaves * and ? unquoted so that sh expands them, and a leading ~ or ~/ becomes
            %   "$HOME".
            arguments
                s {mustBeTextScalar}
                glob (1,1) logical = false
            end
            s = char(s);
            one = @(x) ['''' strrep(x, '''', '''\''''') ''''];
            if ~glob
                q = one(s);
                return
            end
            pre = '';
            if strcmp(s, '~') || startsWith(s, '~/')
                pre = '"$HOME"';
                s = s(2:end);
            end
            parts = regexp(s, '[*?]|[^*?]+', 'match');
            for k = 1:numel(parts)
                if ~any(strcmp(parts{k}, {'*', '?'}))
                    parts{k} = one(parts{k});
                end
            end
            q = [pre parts{:}];
            if isempty(q), q = ''''''; end
        end

        function txt = runOnBootUnit(model, exe, user, opts)
            %RUNONBOOTUNIT  Text of the systemd unit that addRunOnBoot installs (no board needed).
            %   txt = o1board.runOnBootUnit(model, exe, user, 'Restart', 'no', 'NeedsRoot', false)
            arguments
                model {mustBeTextScalar}
                exe {mustBeTextScalar}
                user {mustBeTextScalar}
                opts.Restart {mustBeMember(opts.Restart, {'no', 'on-failure', 'always'})} = 'no'
                opts.NeedsRoot (1,1) logical = false
            end
            model = o1board.checkModelName(model);
            exe = char(exe); user = char(user);
            if isempty(regexp(exe, '^/[A-Za-z0-9_./+-]+$', 'once'))
                error('o1board:path', ['Executable path "%s" must be absolute and use only letters, digits and ' ...
                       '/ . _ + - to go into a systemd unit.'], exe);
            end
            if isempty(regexp(user, '^[A-Za-z_][A-Za-z0-9_.-]*$', 'once'))
                error('o1board:user', 'User name "%s" is not a valid Linux user name.', user);
            end
            dirName = exe(1:find(exe == '/', 1, 'last') - 1);
            if isempty(dirName), dirName = '/'; end
            L = {
                sprintf('# o1-simulink: starts the Simulink model %s at boot. Written by o1board.addRunOnBoot;', model)
                sprintf('# remove it with removeRunOnBoot(o, ''%s'').', model)
                '[Unit]'
                sprintf('Description=o1-simulink model %s', model)
                'Wants=network-online.target'
                'After=network-online.target'};
            if ~strcmp(opts.Restart, 'no')
                L = [L; {'StartLimitIntervalSec=60'; 'StartLimitBurst=5'}];
            end
            L = [L; {''; '[Service]'; 'Type=simple'}];
            if opts.NeedsRoot
                L = [L; {
                    '# The model uses a block that needs root (TIDL); a start from Simulink runs it as root too.'
                    'User=root'
                    sprintf('WorkingDirectory=%s', dirName)
                    sprintf('# The log stays owned by %s, so that a later start from Simulink can overwrite it.', user)
                    sprintf('ExecStartPre=/bin/sh -c '': > "$$0.log" && chown %s: "$$0.log"'' %s', user, exe)}];
            else
                L = [L; {
                    sprintf('User=%s', user)
                    sprintf('WorkingDirectory=%s', dirName)
                    '# The rights a start from Simulink gives with setcap: SCHED_FIFO priority and locked memory.'
                    'AmbientCapabilities=CAP_SYS_NICE CAP_IPC_LOCK'}];
            end
            L = [L; {
                '# Output to <executable>.log, as for a start from Simulink; its last lines go to the journal at the end.'
                sprintf('ExecStart=/bin/sh -c ''exec "$$0" > "$$0.log" 2>&1 < /dev/null'' %s', exe)
                sprintf('ExecStopPost=-/usr/bin/tail -n 20 %s.log', exe)
                '# Stop: SIGTERM to the program only, SIGKILL to it after 5 s. Its safe-stop guardian is not signaled;'
                '# it sets the outputs to their safe values when the program has ended, then exits by itself.'
                'KillMode=process'
                'TimeoutStopSec=5'}];
            switch opts.Restart
                case 'no'
                    L = [L; {'# A program that ends or crashes stays stopped, with its outputs at their safe values.'
                             'Restart=no'}];
                case 'on-failure'
                    L = [L; {'# Started again 2 s after a crash or an error exit, at most 5 times in 60 s.'
                             'Restart=on-failure'; 'RestartSec=2'}];
                case 'always'
                    L = [L; {'# Started again 2 s after it ends in any way, at most 5 times in 60 s.'
                             'Restart=always'; 'RestartSec=2'}];
            end
            L = [L; {''; '[Install]'; 'WantedBy=multi-user.target'}];
            txt = [strjoin(L, newline) newline];
        end

        function [id, msg] = sshProblem(status, err)
            %SSHPROBLEM  Classify an error of the ssh or scp client from its exit status and stderr text.
            %   [id, msg] = o1board.sshProblem(status, err): id is '' when the text shows no SSH-level problem.
            arguments
                status (1,1) double
                err {mustBeTextScalar}
            end
            err = char(err);
            id = ''; msg = '';
            rules = {
                'REMOTE HOST IDENTIFICATION HAS CHANGED|Host key verification failed', 'o1board:hostKey', ...
                    ['The board''s SSH host key differs from the one this computer has stored (a new board image ' ...
                     'has a new key). If the board was reflashed, forget the old key with: ssh-keygen -R %IP%']
                'Permission denied \((publickey|password|keyboard)|Too many authentication failures', 'o1board:auth', ...
                    ['The board did not accept the key. Copy the public key to the board once (it asks for the ' ...
                     'password): ssh-copy-id -i %KEY%.pub %TARGET%']
                'Connection refused', 'o1board:refused', ...
                    ['%IP% refused the SSH connection: the board is up but its SSH server is not running yet (wait ' ...
                     'until the boot has finished) or listens on another port.']
                'timed out|Operation timed out|No route to host|Network is unreachable|Host is down', ...
                    'o1board:noAnswer', ['No answer from %IP%. Check the cable or network and the address (USB ' ...
                     'network: 192.168.7.2) and that the board has finished booting.']
                'Could not resolve hostname|Name or service not known|nodename nor servname', 'o1board:resolve', ...
                    'Host name %IP% is unknown to this computer.'
                'not recognized as an internal or external command|ssh: command not found|scp: command not found', ...
                    'o1board:noSSH', ['No ssh client found on this computer. macOS and Linux have one; on Windows 10 ' ...
                     'or later add "OpenSSH Client" under Settings > System > Optional features.']
                };
            if status == 0
                return
            end
            for k = 1:size(rules, 1)
                if ~isempty(regexp(err, rules{k, 1}, 'once'))
                    id = rules{k, 2}; msg = rules{k, 3};
                    return
                end
            end
            if status == 127 || status == 9009
                id = 'o1board:noSSH'; msg = rules{end, 3};
            elseif status == 255 && ~isempty(strtrim(err))
                id = 'o1board:ssh'; msg = 'SSH to %TARGET% failed.';
            end
        end
    end

    % ------------------------------------------------------------------------------------- private helpers
    methods (Access = private)
        function s = target(o)
            s = [o.user '@' o.ip];
        end

        function s = remoteSpec(o, path)
            % user@host:path for scp (IPv6 addresses in brackets)
            h = o.ip;
            if contains(h, ':'), h = ['[' h ']']; end
            s = [o.user '@' h ':' path];
        end

        function a = sshArgs(o, batch, style)
            % ssh client and its options; batch: no terminal, no password prompt
            if nargin < 3, style = o1board.ternary(ispc, 'cmd', 'sh'); end
            a = {o.sshCommand};
            if batch
                a = [a, {'-T', '-o', 'BatchMode=yes'}];
            end
            a = [a, o.commonOptions(style), {'-p', sprintf('%d', o.port)}];
        end

        function a = commonOptions(o, style)
            if nargin < 2, style = o1board.ternary(ispc, 'cmd', 'sh'); end
            a = {'-o', sprintf('ConnectTimeout=%d', ceil(o.connectTimeout)), '-o', 'StrictHostKeyChecking=accept-new', ...
                 '-o', 'LogLevel=ERROR', '-o', 'ServerAliveInterval=5', '-o', 'ServerAliveCountMax=3'};
            if ~isempty(o.keyfile)
                a = [a, {'-i', o1board.localQuote(o.keyfile, style), '-o', 'IdentitiesOnly=yes'}];
            end
        end

        function [status, out] = run(o, script, quiet)
            % Send a script to sh on the board through ssh's stdin: no shell on this computer sees its text.
            % stderr of the board side is merged into out; ssh's own messages go to a file and are classified.
            if nargin < 3, quiet = false; end
            f = [tempname '.sh'];
            e = [tempname '.txt'];
            cleanup = onCleanup(@() o1board.deleteQuietly({f, e}));
            o1board.writeText(f, sprintf('exec 2>&1\n%s', char(script)));
            [status, out] = o1board.shellRun(o.sshLine(f, e));
            out = strrep(out, sprintf('\r\n'), newline);
            err = '';
            if isfile(e), err = fileread(e); end
            [id, msg] = o1board.sshProblem(status, err);
            if ~isempty(id) && ~(quiet && status == 255)
                error(id, '%s\n(ssh: %s)', o.fillIn(msg), strtrim(err));
            end
            clear cleanup
        end

        function out = call(o, body, errId, allowStatus)
            % run a body wrapped with stdin from /dev/null; error if it fails (unless allowStatus)
            if nargin < 3, errId = 'o1board:command'; end
            if nargin < 4, allowStatus = false; end
            [st, out] = o.run(sprintf('{\n%s\n} < /dev/null\n', body));
            if st ~= 0 && ~allowStatus
                error(errId, 'Command failed on %s (exit status %d):\n%s', o.target(), st, out);
            end
        end

        function s = withLib(o, line)
            % the board-side helper functions (private/o1_models.sh), then one call
            lib = fileread(fullfile(fileparts(mfilename('fullpath')), 'private', 'o1_models.sh'));
            s = sprintf('O1_SUDO=%s\n%s\n%s', o1board.remoteQuote(o.sudoCommand), lib, line);
        end

        function scp(o, args)
            if ispc, style = 'cmd'; else, style = 'sh'; end
            e = [tempname '.txt'];
            cleanup = onCleanup(@() o1board.deleteQuietly({e}));
            [st, out] = o1board.shellRun(o.scpLine(args, e, style));
            err = '';
            if isfile(e), err = fileread(e); end
            [id, msg] = o1board.sshProblem(st, err);
            if ~isempty(id)
                error(id, '%s\n(scp: %s)', o.fillIn(msg), strtrim(err));
            end
            if st ~= 0
                error('o1board:copy', 'Copy failed (scp exit status %d):\n%s%s', st, err, out);
            end
            clear cleanup
        end

        function s = fillIn(o, msg)
            key = o.keyfile;
            if isempty(key), key = '~/.ssh/id_ed25519'; end
            s = strrep(strrep(strrep(msg, '%IP%', o.ip), '%TARGET%', o.target()), '%KEY%', key);
        end

        function requireSudo(o, what)
            [st, out] = o.run(sprintf('{\n%s true\n} < /dev/null\n', o.sudoCommand));
            if st ~= 0
                error('o1board:sudo', '%s needs passwordless sudo on the board. %s', what, o.sudoMessage(out));
            end
        end

        function m = sudoMessage(o, out)
            m = sprintf(['sudo -n said: %s\nAllow it for user %s: on the board run "sudo visudo -f ' ...
                         '/etc/sudoers.d/o1-simulink" and add the line\n  %s ALL=(ALL) NOPASSWD: ALL'], ...
                        strtrim(out), o.user, o.user);
        end

        function [exe, kind] = findExecutable(o, name)
            % the newest executable called `name` in the build folder, or the given absolute path
            name = char(name);
            if startsWith(name, '/')
                exe = name;
                body = sprintf('[ -f %s ] && [ -x %s ] && echo "O1EXE %s" && o1_kind %s', ...
                               o1board.remoteQuote(exe), o1board.remoteQuote(exe), 'found', o1board.remoteQuote(exe));
            else
                model = o1board.checkModelName(name);
                body = sprintf(['_e=$(o1_find %s %s)\n' ...
                                'if [ -n "$_e" ]; then printf ''O1EXE %%s\\n'' "$_e"; o1_kind "$_e"; fi'], ...
                               model, o1board.remoteQuote(o.buildFolder));
            end
            out = o.call(o.withLib(body), 'o1board:command', true);
            tok = regexp(out, 'O1EXE ([^\n]*)\n([^\n]*)', 'tokens', 'once');
            if isempty(tok)
                if startsWith(name, '/')
                    error('o1board:notFound', 'No executable %s on the board.', name);
                end
                error('o1board:notFound', ['No build of %s in %s on the board. Build it first: ' ...
                       'o1_prepare_model(''%s''); slbuild(''%s'')'], name, o.buildFolder, name, name);
            end
            if ~startsWith(name, '/')
                exe = strtrim(tok{1});
            end
            kind = strtrim(tok{2});
        end

        function printModels(o, t)
            if isempty(t)
                fprintf('no models running on %s\n', o.target());
                return
            end
            for k = 1:height(t)
                fprintf('%-24s pid %-7d %-10s %s %-3d since %s%s\n  %s\n', t.name(k), t.pid(k), t.user(k), ...
                        t.policy(k), t.priority(k), char(t.started(k)), ...
                        o1board.ternary(strlength(t.service(k)) > 0, ['  (' char(t.service(k)) ')'], ''), ...
                        t.executable(k));
            end
        end
    end

    methods (Hidden)
        function cmd = sshLine(o, scriptFile, errFile, style)
            % local command that runs scriptFile in sh on the board: ssh ... user@ip sh -s < script 2> err
            if nargin < 4, style = o1board.ternary(ispc, 'cmd', 'sh'); end
            cmd = sprintf('%s %s sh -s < %s 2> %s', strjoin(o.sshArgs(true, style), ' '), ...
                          o1board.localQuote(o.target(), style), o1board.localQuote(scriptFile, style), ...
                          o1board.localQuote(errFile, style));
        end

        function cmd = scpLine(o, args, errFile, style)
            % local scp command; args are already quoted in this style
            if nargin < 4, style = o1board.ternary(ispc, 'cmd', 'sh'); end
            cmd = sprintf('%s -q -B -P %d %s %s 2> %s', o.scpCommand, o.port, strjoin(o.commonOptions(style), ' '), ...
                          strjoin(args, ' '), o1board.localQuote(errFile, style));
        end
    end

    methods (Static, Hidden)
        function t = parseModels(out)
            % rows printed by o1_list (private/o1_models.sh) as a table
            tok = regexp(out, '(?m)^O1M\|(\d+)\|(\d+)\|([^|]*)\|(\d+)\|(\d+)\|(\d+)\|([^|]*)\|([^\n]*)$', 'tokens');
            names = {'name', 'pid', 'user', 'started', 'policy', 'priority', 'executable', 'log', 'service'};
            types = {'string', 'double', 'string', 'datetime', 'string', 'double', 'string', 'string', 'string'};
            t = table('Size', [0 9], 'VariableTypes', types, 'VariableNames', names);
            if isempty(tok)
                return
            end
            v = vertcat(tok{:});
            pids = str2double(v(:, 1));
            keep = ~ismember(str2double(v(:, 2)), pids);       % a copy of a listed program is its guardian
            v = v(keep, :);
            policies = containers.Map({'0', '1', '2', '3', '5', '6'}, ...
                {'SCHED_OTHER', 'SCHED_FIFO', 'SCHED_RR', 'SCHED_BATCH', 'SCHED_IDLE', 'SCHED_DEADLINE'});
            pol = v(:, 5);
            for k = 1:numel(pol)
                if isKey(policies, pol{k}), pol{k} = policies(pol{k}); end
            end
            exe = string(strtrim(v(:, 8)));
            t = table(o1board.modelName(exe), str2double(v(:, 1)), string(v(:, 3)), ...
                      datetime(str2double(v(:, 4)), 'ConvertFrom', 'posixtime', 'TimeZone', 'local', ...
                               'Format', 'yyyy-MM-dd HH:mm:ss'), ...
                      string(pol), str2double(v(:, 6)), exe, exe + ".log", string(v(:, 7)), 'VariableNames', names);
        end

        function tf = matchModel(t, name)
            name = string(name);
            if startsWith(name, "/")
                tf = t.executable == name;
            else
                tf = t.name == name;
            end
        end

        function n = modelName(exe)
            % model name = file name of the executable
            n = regexprep(string(exe), '^.*/', '');
            if ischar(exe), n = char(n); end
        end

        function name = checkModelName(name)
            name = char(name);
            if isempty(regexp(name, '^[A-Za-z][A-Za-z0-9_]{0,62}$', 'once'))
                error('o1board:name', '"%s" is not a Simulink model name.', name);
            end
        end

        function p = checkRemotePath(p, allowGlob)
            % remote paths for scp: legacy scp hands them to the board's shell, newer scp (SFTP) does not; a path
            % of these characters means the same in both
            if allowGlob, extra = '*?'; else, extra = ''; end
            if ~isempty(p) && (startsWith(p, '-') || isempty(regexp(p, ['^[A-Za-z0-9_./~+,@=:' extra '-]+$'], 'once')))
                error('o1board:path', ['Remote path "%s" may use only letters, digits and / . _ - + , @ = ~ : %s ' ...
                       '(scp versions treat other characters differently). Use system() to move such files.'], ...
                      p, o1board.ternary(allowGlob, '* ?', ''));
            end
        end

        function p = platform()
            if ispc
                p = 'win';
            elseif ismac
                p = 'mac';
            else
                p = 'linux';
            end
        end

        function [status, out] = shellRun(cmd)
            % system() without MATLAB's "Signal N" message for exit codes above 128 (ssh uses 255): on macOS and
            % Linux the shell writes the exit status to a file and itself ends with 0
            if ispc
                [status, out] = builtin('system', cmd);
                return
            end
            sf = [tempname '.st'];
            [status, out] = builtin('system', sprintf('%s; echo $? > %s', cmd, o1board.localQuote(sf, 'sh')));
            if isfile(sf)
                status = str2double(fileread(sf));
                delete(sf);
            end
        end

        function term = linuxTerminal()
            for c = {'x-terminal-emulator', 'gnome-terminal', 'konsole', 'xfce4-terminal', 'xterm'}
                if builtin('system', ['command -v ' c{1} ' > /dev/null 2>&1']) == 0
                    term = c{1};
                    return
                end
            end
            error('o1board:shell', 'No terminal program found (x-terminal-emulator, gnome-terminal, konsole, xterm).');
        end

        function writeText(f, txt)
            fid = fopen(f, 'w', 'n', 'UTF-8');
            if fid < 0
                error('o1board:file', 'Cannot write %s.', f);
            end
            fwrite(fid, char(txt), 'char');
            fclose(fid);
        end

        function deleteQuietly(files)
            for k = 1:numel(files)
                if isfile(files{k}), delete(files{k}); end
            end
        end

        function o = ternary(c, a, b)
            if c, o = a; else, o = b; end
        end
    end
end
