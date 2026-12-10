function test_tools_docker(image)
%TEST_TOOLS_DOCKER  The board-side parts of o1board and o1_check_board on Linux (dash, /proc), without a board.
%   test_tools_docker            image from the environment variable O1_TEST_IMAGE (default debian:bookworm)
%   test_tools_docker(image)     a local Debian or Ubuntu image; with gcc in it the model tests run too
%
%   A container without network (docker run --network none --pull never) stands in for the board. A fake ssh
%   (docker exec -i ... sh -s) and a fake scp (docker cp) replace the SSH link, so the SSH server is not tested;
%   everything o1board sends to the board runs there unchanged, under the image's /bin/sh.
%   Checked: system, putFile/getFile, deleteFile; o1_check_board runs to the end and reports every check; with
%   gcc: listModels, runModel, getLog, stopModel with a dummy program that forks a guardian named o1_safe like the
%   real main (SIGTERM path, and SIGKILL path with a program that ignores SIGTERM: the guardian must still finish),
%   refusals (already running, not a model, no build), and addRunOnBoot / getRunOnBoot / removeRunOnBoot into a
%   fake unit folder with systemctl replaced by true. Skipped with a message when docker or the image is missing.
%   Nothing is pulled; the container and the scratch folder are removed at the end.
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
name = ['o1tools-' tmp(4:15)];
[st, out] = system(sprintf('%s run -d --rm --pull never --network none --name %s %s sleep 1800 2>&1', ...
                           docker, name, image));
assert(st == 0, 'docker run failed: %s', out);
cleanContainer = onCleanup(@() system(sprintf('%s rm -f %s > /dev/null 2>&1', docker, name)));
dx = @(cmd) system(sprintf('%s exec %s sh -c %s 2>&1', docker, name, o1board.localQuote(cmd, 'sh')));
[st, out] = dx('useradd -m -s /bin/sh tester && mkdir -p /home/tester/o1-simulink-build/tp1 /home/tester/fake-systemd && chown -R tester: /home/tester');
assert(st == 0, 'container setup: %s', out);
[~, osr] = dx('. /etc/os-release; echo "$PRETTY_NAME, /bin/sh -> $(readlink -f /bin/sh)"');
fprintf('container %s from %s: %s', name, image, osr);

scratch = tempname;
mkdir(scratch);
cleanScratch = onCleanup(@() rmdir(scratch, 's'));
fakeSsh = fullfile(scratch, 'fake_ssh');
o1board.writeText(fakeSsh, sprintf(['#!/bin/sh\n# fake ssh: runs the script in the container as user tester\n' ...
    'exec %s exec -i -u tester -w /home/tester -e HOME=/home/tester -e SSH_CLIENT=''172.17.0.1 50000 22'' %s sh -s\n'], ...
    docker, name));
fakeScp = fullfile(scratch, 'fake_scp');
o1board.writeText(fakeScp, sprintf([ ...
    '#!/bin/sh\n# fake scp: "user@host:path" is path in the container (relative to /home/tester)\n' ...
    'D=%s; C=%s\n' ...
    'while [ $# -gt 0 ]; do case "$1" in -P|-o|-i) shift 2 ;; -*) shift ;; *) break ;; esac; done\n' ...
    'n=$#; eval "dst=\\${$n}"\n' ...
    'rpath() { p=${1#*:}; case "$p" in /*) printf "%%s" "$p" ;; *) printf "/home/tester/%%s" "$p" ;; esac; }\n' ...
    'i=0\n' ...
    'for a in "$@"; do\n' ...
    '  i=$((i + 1)); [ $i -eq $n ] && break\n' ...
    '  case "$a" in\n' ...
    '    *@*:*) m=$("$D" exec -u tester "$C" sh -c "ls -d $(rpath "$a")") || exit 1\n' ...
    '           for f in $m; do "$D" cp "$C:$f" "$dst" || exit 1; done ;;\n' ...
    '    *) d=$(rpath "$dst"); case "$d" in */) d="$d$(basename "$a")" ;; esac\n' ...
    '       "$D" cp "$a" "$C:$d" && "$D" exec "$C" chown -R tester: "$d" || exit 1 ;;\n' ...
    '  esac\n' ...
    'done\n'], docker, name));
system(['chmod 700 ' o1board.localQuote(fakeSsh, 'sh') ' ' o1board.localQuote(fakeScp, 'sh')]);

%% link, commands, files
o = o1board('board.example', 'tester', [], 'SSHCommand', fakeSsh, 'SCPCommand', fakeScp, ...
            'BuildFolder', '/home/tester/o1-simulink-build');
assert(strcmp(o.hostAddress, '172.17.0.1'), 'hostAddress "%s"', o.hostAddress);
out = system(o, 'echo "$(uname -s), user $(id -un), sh is $(readlink -f /bin/sh)"');
fprintf('system(): %s', out);
assert(startsWith(out, 'Linux, user tester,'), 'system() in the container');
[out, st] = system(o, 'echo "$HOME" ''$HOME''; exit 7');
assert(st == 7 && strcmp(out, sprintf('/home/tester $HOME\n')), 'exit status and quoting');
loc = fullfile(scratch, 'local dir');
mkdir(loc);
bytes = uint8(randi([0 255], 1, 100000));
fid = fopen(fullfile(loc, 'blob_1.bin'), 'w'); fwrite(fid, bytes); fclose(fid);
system(o, 'mkdir -p up');
putFile(o, fullfile(loc, 'blob_1.bin'), 'up/');
back = fullfile(scratch, 'back');
mkdir(back);
getFile(o, 'up/blob*', back);
fid = fopen(fullfile(back, 'blob_1.bin')); got = fread(fid, Inf, '*uint8')'; fclose(fid);
assert(isequal(got, bytes), 'bytes changed on the way to the container and back');
assert(deleteFile(o, '~/up/*.bin') == 1, 'deleteFile');
disp('putFile/getFile/deleteFile: 100000 random bytes there and back unchanged, file deleted by pattern');

%% o1_check_board under the image's sh
r = o1_check_board(o);
assert(numel(r) == 25 && ~any(contains({r.detail}, 'no answer from the check script')), ...
       'o1_check_board: %d rows', numel(r));
fprintf('o1_check_board: all %d checks reported (%d pass in this container, as expected without the board)\n', ...
        numel(r), sum([r.pass]));

%% models
[st, ~] = dx('command -v gcc');
if st ~= 0
    disp('model tests SKIPPED: no gcc in the image (the dummy program is compiled in the container)');
    disp('TOOLS CONTAINER CHECK PASSED (without model tests)');
    return
end
src = fullfile(scratch, 'dummy.c');
o1board.writeText(src, strjoin({
    '/* dummy program for test_tools_docker: prints like o1_rt_main and forks a guardian named o1_safe */'
    '#include <signal.h>'
    '#include <stdio.h>'
    '#include <string.h>'
    '#include <unistd.h>'
    '#include <sys/prctl.h>'
    'static volatile sig_atomic_t stop_flag;'
    'static void on_term(int s) { (void)s; stop_flag = 1; }'
    'int main(int argc, char **argv)'
    '{'
    '    int fd[2];'
    '    unsigned long n = 0;'
    '    (void)argc;'
    '    if (pipe(fd) != 0) return 1;'
    '    if (fork() == 0) {'
    '        char b, path[512];'
    '        FILE *f;'
    '        close(fd[1]);'
    '        signal(SIGTERM, SIG_IGN); signal(SIGINT, SIG_IGN); signal(SIGHUP, SIG_IGN);'
    '        prctl(PR_SET_NAME, "o1_safe", 0, 0, 0);'
    '        while (read(fd[0], &b, 1) > 0) {}'
    '        snprintf(path, sizeof path, "%s.guardian", argv[0]);'
    '        f = fopen(path, "w");'
    '        if (f) { fputs("safe values written\n", f); fclose(f); }'
    '        _exit(0);'
    '    }'
    '    close(fd[0]);'
    '#ifdef STUBBORN'
    '    signal(SIGTERM, SIG_IGN);'
    '#else'
    '    { struct sigaction sa; memset(&sa, 0, sizeof sa); sa.sa_handler = on_term; sigaction(SIGTERM, &sa, 0); }'
    '#endif'
    '#ifdef EXTMODE'
    '    fprintf(stderr, "o1_rt_main: external mode ready, waiting for Simulink\n");'
    '#endif'
    '#ifdef NEEDSROOT'
    '    fprintf(stderr, "o1_rt_main: this model needs root (TIDL); restarting through sudo -n\n");'
    '#endif'
    '    fprintf(stderr, "o1_rt_main: running %s, step 0.001000 s\n", "dummy");'
    '    while (!stop_flag) { usleep(1000); n++; }'
    '    fprintf(stderr, "o1_rt_main: steps %lu, overruns 0, resyncs 0\n", n);'
    '    return 0;'
    '}'
    ''}, newline));
[~, ~] = system(sprintf('%s cp %s %s:/tmp/dummy.c', docker, o1board.localQuote(src, 'sh'), name));
bf = '/home/tester/o1-simulink-build/tp1';
[st, out] = dx(sprintf(['cd %s && gcc -O1 -o o1_dummy /tmp/dummy.c && gcc -O1 -DSTUBBORN -o o1_stubborn /tmp/dummy.c ' ...
    '&& gcc -O1 -DEXTMODE -o o1_xdummy /tmp/dummy.c && gcc -O1 -DNEEDSROOT -o o1_rdummy /tmp/dummy.c ' ...
    '&& cp /bin/true o1_other && chown tester: o1_*'], bf));
assert(st == 0, 'compile: %s', out);

pid = runModel(o, 'o1_dummy');
t = listModels(o);
disp(t);
assert(height(t) == 1 && t.name == "o1_dummy" && t.pid == pid && t.user == "tester" && ...
       t.policy == "SCHED_OTHER" && t.executable == string([bf '/o1_dummy']), 'listModels after runModel');
[~, g] = dx(sprintf('for d in /proc/[0-9]*; do [ "$(cat $d/comm)" = o1_safe ] && echo ${d#/proc/}; done; true'));
assert(~isempty(strtrim(g)), 'no guardian process in the container');
fprintf('runModel/listModels: pid %d listed once; its guardian (pid %s) runs but is not listed\n', pid, strtrim(g));
assert(isModelRunning(o, 'o1_dummy') && contains(getLog(o, 'o1_dummy'), 'o1_rt_main: running'), 'getLog');
expectError(@() runModel(o, 'o1_dummy'), 'o1board:running');
expectError(@() runModel(o, 'o1_other'), 'o1board:notModel');
expectError(@() runModel(o, 'o1_missing'), 'o1board:notFound');
res = stopModel(o, 'o1_dummy');
[~, gf] = dx(sprintf('cat %s/o1_dummy.guardian', bf));
assert(strcmp(res, 'terminated') && contains(gf, 'safe values written') && ~isModelRunning(o, 'o1_dummy') && ...
       contains(getLog(o, 'o1_dummy'), 'steps '), 'stopModel (SIGTERM)');
disp('stopModel: SIGTERM ended the program, its guardian wrote the safe values, log has the summary');

runModel(o, 'o1_stubborn');
t0 = tic;
res = stopModel(o, 'o1_stubborn', 'Timeout', 1);
[~, gf] = dx(sprintf('cat %s/o1_stubborn.guardian', bf));
assert(strcmp(res, 'killed') && contains(gf, 'safe values written') && ~isModelRunning(o, 'o1_stubborn'), ...
       'stopModel (SIGKILL)');
fprintf('stopModel: program ignoring SIGTERM killed after the 1 s timeout (%.1f s in all); guardian still wrote\n', ...
        toc(t0));
runModel(o, 'o1_xdummy');
stopModel(o, 'o1_xdummy');
assert(strcmp(stopModel(o, 'o1_xdummy'), 'not running'), 'stopModel when not running');

%% run on boot into a fake unit folder
o.unitFolder = '/home/tester/fake-systemd';
o.systemctlCommand = 'true';
o.sudoCommand = '';
addRunOnBoot(o, 'o1_dummy', 'Restart', 'on-failure');
[~, unit] = dx('cat /home/tester/fake-systemd/o1-model-o1_dummy.service');
assert(strcmp(unit, o1board.runOnBootUnit('o1_dummy', [bf '/o1_dummy'], 'tester', 'Restart', 'on-failure')), ...
       'installed unit differs from runOnBootUnit');
addRunOnBoot(o, 'o1_rdummy');
[~, unit] = dx('cat /home/tester/fake-systemd/o1-model-o1_rdummy.service');
assert(contains(unit, sprintf('\nUser=root\n')) && contains(unit, 'chown tester: '), 'root model unit');
t = getRunOnBoot(o);
disp(t);
assert(height(t) == 2 && isequal(sort(t.model), ["o1_dummy"; "o1_rdummy"]) && ...
       t.restart(t.model == "o1_dummy") == "on-failure" && t.user(t.model == "o1_rdummy") == "root" && ...
       t.executable(t.model == "o1_dummy") == string([bf '/o1_dummy']), 'getRunOnBoot');
expectError(@() addRunOnBoot(o, 'o1_xdummy'), 'o1board:extmode');
removeRunOnBoot(o, 'o1_dummy');
removeRunOnBoot(o, 'o1_rdummy');
removeRunOnBoot(o, 'o1_dummy');
assert(height(getRunOnBoot(o)) == 0, 'removeRunOnBoot');
disp(['run on boot: unit installed equal to runOnBootUnit, root model runs as root, getRunOnBoot lists both, ' ...
      'external-mode build refused, remove works and is quiet when there is nothing']);

clear cleanScratch cleanContainer
disp('TOOLS CONTAINER CHECK PASSED');
end

function e = expectError(fn, id)
try
    fn();
catch e
    assert(strcmp(e.identifier, id), 'expected error %s, got %s: %s', id, e.identifier, e.message);
    return
end
error('expected error %s, got none', id);
end
