function test_coder_docker(image)
%TEST_CODER_DOCKER  o1_codegen's source folder for the board, built and run on Linux without a board.
%   test_coder_docker            image from the environment variable O1_TEST_IMAGE (default debian:bookworm)
%   test_coder_docker(image)     a local Linux image with gcc and GNU make
%
%   A MATLAB function with the IMU, PWM, Task Statistics and UDP Send System objects is generated for the O1 with
%   o1_codegen 'Build', 'none' (board hardware settings; the folder that o1_codegen copies to the board), once as a
%   periodic program (2 ms, 1000 calls) and once as a program that calls it once. Each folder is copied into a
%   container (docker run --network none --pull never; docker cp, no mounts) and built there with its own Makefile
%   and CFLAGS="-O2 -Wall -Wextra": the build must succeed, and the package's files (o1_coder_main.c and the
%   o1_rt_main.c it includes) must compile without warnings. The programs then run in the container. Checked: the
%   Linux paths of the main (clock_nanosleep, SCHED_FIFO tried), the safe-stop guardian process (comm "o1_safe")
%   while the periodic program runs, steps from Task Statistics = calls - 1, the drivers failing cleanly without
%   O1 hardware (IMU and PWM status negative), the summary with all calls. Skipped with a message when docker, the
%   image, gcc or make is missing. Nothing is pulled; the container and the work folder are removed at the end.
%   The container is not the board: its processor may differ (x86_64 under emulation) and it has no O1 hardware.
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
if nargin < 1 || isempty(image)
    image = getenv('O1_TEST_IMAGE');
    if isempty(image), image = 'debian:bookworm'; end
end
here = fileparts(mfilename('fullpath'));
addpath(fullfile(fileparts(here), 'toolbox'));
[st, docker] = system('command -v docker');
docker = strtrim(docker);
if st ~= 0 || isempty(docker)
    disp('SKIPPED: no docker on this computer');
    return
end
if system(sprintf('%s image inspect %s > /dev/null 2>&1', docker, image)) ~= 0
    fprintf('SKIPPED: image %s is not on this computer (not pulled)\n', image);
    return
end
[~, tmp] = fileparts(tempname);
name = ['o1coder-' tmp(4:15)];
[st, out] = system(sprintf('%s run -d --rm --pull never --network none --name %s %s sleep 1800 2>&1', ...
                           docker, name, image));
assert(st == 0, 'docker run failed: %s', out);
cleanContainer = onCleanup(@() system(sprintf('%s rm -f %s > /dev/null 2>&1', docker, name)));
dx = @(cmd) system(sprintf('%s exec %s sh -c %s 2>&1', docker, name, o1board.localQuote(cmd, 'sh')));
[st, out] = dx('command -v gcc > /dev/null && command -v make > /dev/null && uname -sm && gcc --version | head -n 1 && make --version | head -n 1');
if st ~= 0
    fprintf('SKIPPED: no gcc or make in image %s\n%s', image, out);
    return
end
fprintf('container %s from %s:\n%s', name, image, out);

old = pwd;
work = tempname; mkdir(work); cd(work);
cleanWork = onCleanup(@() finishWork(old, work));
o1_register(false);
cleanReg = onCleanup(@() o1_unregister(false));
fn = 'o1_coder_docker_fn';
fid = fopen(fullfile(work, [fn '.m']), 'w');
fprintf(fid, '%s\n', ...
    'function o1_coder_docker_fn(port) %#codegen', ...
    '% IMU, PWM (with a safe duty), Task Statistics and UDP Send; prints now and then', ...
    'persistent imu pwm stats tx n', ...
    'if isempty(imu)', ...
    '    imu = o1.IMU();', ...
    '    pwm = o1.PWM(''Pin'', ''GPIO12'', ''Frequency'', 50, ''SafeDuty'', 0.1);', ...
    '    stats = o1.TaskStatistics();', ...
    '    tx = o1.UDPSend(''RemoteAddress'', ''127.0.0.1'', ''RemotePort'', port);', ...
    '    n = 0;', ...
    'end', ...
    'n = n + 1;', ...
    'steps = stats();', ...
    '[acc, ~, ~, imuStatus] = imu();', ...
    'pwmStatus = pwm(0.25);', ...
    'udpStatus = tx([n; acc]);', ...
    'if n == 1 || mod(n, 100) == 0', ...
    '    fprintf(''n=%d steps=%d imu=%d pwm=%d udp=%d\n'', int32(n), int32(steps), imuStatus, pwmStatus, udpStatus);', ...
    'end', ...
    'end');
fclose(fid);
args = {coder.Constant(25141)};

modes = struct('name', {'periodic', 'once'}, 'opts', {{'Period', 0.002, 'Steps', 1000}, {}}, 'calls', {1000, 1});
for m = modes
    src = o1_codegen(fn, args, 'Build', 'none', 'Folder', fullfile(work, m.name), m.opts{:});
    dir1 = ['/tmp/' m.name];
    [st, out] = system(sprintf('%s cp %s %s:%s 2>&1', docker, o1board.localQuote(src, 'sh'), name, dir1));
    assert(st == 0, 'docker cp failed: %s', out);
    [st, out] = dx(sprintf('make -C %s -j4 CFLAGS="-O2 -Wall -Wextra" 2>&1', dir1));
    warn = regexp(out, '(?m)^[^\s:]+\.c:\d+:\d+: warning: [^\n]*', 'match');
    files = unique(regexprep(warn, ':.*$', ''));
    for k = 1:numel(files)
        fprintf('  %d warning(s) in %s\n', sum(startsWith(warn, [files{k} ':'])), files{k});
    end
    ours = warn(~cellfun(@isempty, regexp(warn, '^(\./)?(o1_coder_main|o1_rt_main)\.c:', 'once')));
    fprintf('%s: make exit %d, %d warning(s) in all, %d in o1_coder_main.c/o1_rt_main.c\n', m.name, st, ...
            numel(warn), numel(ours));
    assert(st == 0, 'build in the container failed:\n%s', out);
    assert(isempty(ours), 'warnings in the package''s main:\n%s', strjoin(ours, newline));

    % run it; for the periodic program look for its guardian half-way through the 2 s run
    script = sprintf(['cd %s || exit 9; ./%s > run.log 2>&1 & p=$!; sleep 1; g=0; ' ...
        'for d in /proc/[0-9]*; do [ "$(cat $d/comm 2>/dev/null)" = o1_safe ] && ' ...
        'grep -q "^PPid:[[:space:]]*$p$" $d/status && g=$((g + 1)); done; ' ...
        'wait $p; echo "exit $?"; echo "guardians $g"; cat run.log'], dir1, fn);
    [~, out] = dx(script);
    fprintf('--- %s run ---\n%s', m.name, out);
    ex = regexp(out, 'exit (\d+)', 'tokens', 'once');
    g = regexp(out, 'guardians (\d+)', 'tokens', 'once');
    tok = regexp(out, 'steps (\d+), overruns', 'tokens', 'once');
    lines = regexp(out, 'n=(\d+) steps=(-?\d+) imu=(-?\d+) pwm=(-?\d+)', 'tokens');
    v = str2double(vertcat(lines{:}));
    assert(~isempty(ex) && str2double(ex{1}) == 0, 'program failed');
    assert(contains(out, ['running ' fn]) && ~isempty(tok) && str2double(tok{1}) == m.calls, ...
           'summary does not report %d steps', m.calls);
    assert(~isempty(v) && v(end, 1) == m.calls && all(v(:, 2) == v(:, 1) - 1), 'Task Statistics steps ~= n - 1');
    assert(all(v(:, 3) < 0) && all(v(:, 4) < 0), 'IMU or PWM did not report the missing hardware');
    if m.calls > 1
        assert(str2double(g{1}) == 1, 'expected one safe-stop guardian while running, found %s', g{1});
    end
end
disp('CONTAINER CODER CHECK PASSED');
end

function finishWork(old, work)
cd(old);
rmdir(work, 's');
end
