% Host test of o1_codegen (no board): MATLAB functions that use the package's System objects are built by the route
% used for the board (MATLAB Coder code, o1_rt_main.c through the generated o1_coder_main.c, the generated Makefile),
% here with this computer's make and compiler, and run. MATLAB (udpport) receives what they send.
%  1. Periodic, fixed count: o1_coder_host_fn sends [n; Task Statistics steps; IMU acceleration, rate and status;
%     PWM status] each call; Period 2 ms, Steps 500. All 500 datagrams arrive with n = 1..500 in order; steps = n - 1
%     (the function reads the main's counters through o1_rt_stats); IMU zeros and IMU/PWM status -1 (driver stubs off
%     Linux); the program's summary says 500 steps in about 1 s. The PWM brings o1_safe.c, so O1_HAS_SAFE is defined.
%  2. Periodic until stopped: the same function without Steps. While it runs it has one child process (the
%     safe-stop guardian); SIGTERM after about 1 s ends it through its normal exit (summary, exit status 0) and the
%     guardian ends too.
%  3. Once (no Period): o1_coder_once_fn loops by itself (5 datagrams 20 ms apart, then a printed line) and the
%     program ends after that one call.
%  4. Refusals: a function with an output, an input that is not a coder.Constant, Steps without Period.
% Timing on the computer says nothing about the board.
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'));
old = pwd;
work = tempname; mkdir(work); cd(work);
restore = onCleanup(@() finishCoderHost(old, work));
port = 25140;

writeFunction(fullfile(work, 'o1_coder_host_fn.m'), {
    'function o1_coder_host_fn(port) %#codegen'
    '% one datagram per call: [n; Task Statistics steps; IMU acceleration (3); rate (3); IMU status; PWM status]'
    'persistent tx imu stats pwm n'
    'if isempty(tx)'
    '    tx = o1.UDPSend(''RemoteAddress'', ''127.0.0.1'', ''RemotePort'', port);'
    '    imu = o1.IMU();'
    '    stats = o1.TaskStatistics();'
    '    pwm = o1.PWM(''Pin'', ''GPIO12'', ''Frequency'', 50, ''SafeDuty'', 0.1);'
    '    n = 0;'
    'end'
    'n = n + 1;'
    'steps = stats();'
    '[acc, rate, ~, imuStatus] = imu();'
    'pwmStatus = pwm(0.25);'
    'tx([n; steps; acc; rate; double(imuStatus); double(pwmStatus)]);'
    'end'});
writeFunction(fullfile(work, 'o1_coder_once_fn.m'), {
    'function o1_coder_once_fn(port) %#codegen'
    '% runs once and loops by itself, as a function deployed to a Raspberry Pi does'
    'tx = o1.UDPSend(''RemoteAddress'', ''127.0.0.1'', ''RemotePort'', port);'
    'for k = 1:5'
    '    tx(k);'
    '    pause(0.02);'
    'end'
    'fprintf(''o1_coder_once_fn sent %d datagrams\n'', int32(5));'
    'end'});
writeFunction(fullfile(work, 'o1_coder_out_fn.m'), {
    'function y = o1_coder_out_fn() %#codegen'
    'y = 1;'
    'end'});

u = udpport('datagram', 'LocalPort', port, 'Timeout', 0.05);

%% 1. periodic, 500 calls
exe = o1_codegen('o1_coder_host_fn', {coder.Constant(port)}, 'Build', 'host', 'Period', 0.002, 'Steps', 500);
main = fileread(fullfile(fileparts(exe), 'o1_coder_main.c'));
assert(contains(main, '#define O1_HAS_SAFE') && contains(main, '#define O1_STOP_TICKS 500') && ...
       contains(main, '#define O1_STEP_NS 2000000'), 'o1_coder_main.c lacks a definition:\n%s', main);
logf = fullfile(work, 'run1.log');
system(sprintf('"%s" > "%s" 2>&1 &', exe, logf));
G = receive(u, @() contains(readIfThere(logf), 'run time'), 30);
out = fileread(logf);
fprintf('%s\n', strtrim(out));
fprintf('received %d datagrams\n', size(G, 1));
assert(size(G, 1) == 500 && size(G, 2) == 10, 'expected 500 datagrams of 10 doubles, got %d x %d', size(G));
assert(isequal(G(:, 1)', 1:500), 'call numbers not 1..500 in order');
assert(isequal(G(:, 2), G(:, 1) - 1), 'Task Statistics steps differ from n - 1');
assert(all(G(:, 3:8) == 0, 'all') && all(G(:, 9:10) == -1, 'all'), 'IMU/PWM stub outputs unexpected');
tok = regexp(out, 'steps (\d+), overruns \d+.*run time ([\d.]+) s', 'tokens', 'once');
assert(~isempty(tok) && str2double(tok{1}) == 500, 'summary does not report 500 steps');
assert(str2double(tok{2}) > 0.98 && str2double(tok{2}) < 1.3, 'run did not follow the clock (run time %s s)', tok{2});
disp('1. periodic (500 calls) PASSED');

%% 2. periodic until SIGTERM
exe = o1_codegen('o1_coder_host_fn', {coder.Constant(port)}, 'Build', 'host', 'Period', 0.002);
assert(~contains(fileread(fullfile(fileparts(exe), 'o1_coder_main.c')), 'O1_STOP_TICKS'), 'O1_STOP_TICKS set');
logf = fullfile(work, 'run2.log');
pidf = fullfile(work, 'run2.pid');
stf = fullfile(work, 'run2.status');
system(sprintf('sh -c ''"%s" > "%s" 2>&1 & echo $! > "%s"; wait $!; echo $? > "%s"'' > /dev/null 2>&1 &', ...
               exe, logf, pidf, stf));
t0 = tic;
while ~isfile(pidf) && toc(t0) < 10, pause(0.05); end
pid = str2double(fileread(pidf));
t0 = tic;
while ~contains(readIfThere(logf), 'running') && toc(t0) < 20, pause(0.05); end   % macOS may delay a new program
pause(1);
[~, kids] = system(sprintf('pgrep -P %d', pid));
kids = str2double(regexp(kids, '\d+', 'match'));
system(sprintf('kill -TERM %d', pid));
t0 = tic;
while ~isfile(stf) && toc(t0) < 10, pause(0.05); end
pause(0.2);
status = str2double(fileread(stf));
out = fileread(logf);
fprintf('%s\nexit status %d; child processes while running: %s\n', strtrim(out), status, mat2str(kids));
G = receive(u, @() true, 0);
tok = regexp(out, 'steps (\d+)', 'tokens', 'once');
assert(status == 0 && ~isempty(tok), 'program did not end cleanly on SIGTERM');
assert(isscalar(kids), 'expected one child (the safe-stop guardian), found %d', numel(kids));
t0 = tic;
while system(sprintf('kill -0 %d 2>/dev/null', kids)) == 0 && toc(t0) < 5, pause(0.05); end
assert(system(sprintf('kill -0 %d 2>/dev/null', kids)) ~= 0, 'guardian %d still runs after the program ended', kids);
assert(str2double(tok{1}) > 400, 'too few steps before SIGTERM: %s', tok{1});
fprintf('2. periodic until SIGTERM PASSED: %s steps, guardian ended, %d datagrams left in the buffer\n', ...
        tok{1}, size(G, 1));

%% 3. once
exe = o1_codegen('o1_coder_once_fn', {coder.Constant(port)}, 'Build', 'host');
assert(contains(fileread(fullfile(fileparts(exe), 'o1_coder_main.c')), '#define O1_STOP_TICKS 1'), 'once: no stop');
[st, out] = system(sprintf('"%s" 2>&1', exe));
fprintf('%s\nexit %d\n', strtrim(out), st);
G = receive(u, @() true, 0);
assert(st == 0 && contains(out, 'o1_coder_once_fn sent 5 datagrams') && contains(out, 'steps 1,'), ...
       'once: program did not run its one call');
assert(isequal(G', 1:5), 'once: expected datagrams 1..5, got %s', mat2str(G'));
disp('3. once PASSED');

%% 4. refusals
expectError(@() o1_codegen('o1_coder_out_fn', {}, 'Build', 'host'), 'o1:codegen:outputs');
expectError(@() o1_codegen('o1_coder_host_fn', {port}, 'Build', 'host'), 'o1:codegen:args');
expectError(@() o1_codegen('o1_coder_once_fn', {coder.Constant(port)}, 'Build', 'host', 'Steps', 3), ...
            'o1:codegen:steps');
disp('4. refusals PASSED');
clear u
disp('HOST CODER CHECK PASSED');

function G = receive(u, done, timeout)
% datagrams as rows of doubles, read until done() is true (at most timeout s), then those still arriving within 0.3 s
G = zeros(0, 0);
t0 = tic;
quiet = [];
while isempty(quiet) || toc(quiet) < 0.3
    if u.NumDatagramsAvailable > 0
        d = read(u, u.NumDatagramsAvailable, 'double');
        for j = 1:numel(d)
            G(end + 1, 1:numel(d(j).Data)) = d(j).Data; %#ok<AGROW>
        end
        if ~isempty(quiet), quiet = tic; end
    else
        pause(0.01);
    end
    if isempty(quiet) && (done() || toc(t0) > timeout)
        quiet = tic;
    end
end
end

function txt = readIfThere(file)
% the file's text, '' while the shell that writes it has not yet created it
txt = '';
if isfile(file)
    txt = fileread(file);
end
end

function writeFunction(file, lines)
fid = fopen(file, 'w');
fprintf(fid, '%s\n', lines{:});
fclose(fid);
end

function expectError(f, id)
try
    f();
catch e
    assert(strcmp(e.identifier, id), 'expected error %s, got %s: %s', id, e.identifier, e.message);
    fprintf('refused as expected (%s): %s\n', id, e.message);
    return
end
error('no error %s', id);
end

function finishCoderHost(old, work)
cd(old);
rmdir(work, 's');
end
