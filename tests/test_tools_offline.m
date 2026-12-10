function test_tools_offline()
%TEST_TOOLS_OFFLINE  Offline checks of o1board and o1_check_board; no board needed.
%   1. o1board.localQuote, style 'sh': every test string goes through sh, dash, bash and zsh, and through MATLAB's
%      own system(), and must come back unchanged. Style 'cmd' (cmd.exe is not available here): every quoted string
%      must be safe for cmd.exe (no %, !, or operators outside quotes) and parse back to the original under the
%      argument rules of the Microsoft C runtime that ssh.exe and scp.exe use; ", % and ! must be refused.
%   2. o1board.remoteQuote: round trip through dash and sh, also with * and ? left to the shell and a leading ~.
%   3. Construction and argument checks; errors when the board does not answer (192.0.2.1, a documentation address
%      that nobody answers) or refuses (127.0.0.1 port 1); classification of ssh error texts.
%   4. The whole local path of system, putFile, getFile, deleteFile and listModels with a fake ssh and scp that run
%      the "board" side here, in a clean environment: no shell on this computer expands $, quotes or backslashes.
%   5. listModels parsing, the systemd unit text against expected text, openShell and the Windows command lines.
%   6. Code Analyzer finds nothing in the new files; dash -n accepts the board-side scripts.
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
here = fileparts(mfilename('fullpath'));
root = fileparts(here);
addpath(fullfile(root, 'toolbox'));
scratch = tempname;
mkdir(scratch);
cleanScratch = onCleanup(@() rmdir(scratch, 's'));

%% 1. local quoting
S = {'plain', 'with space', 'it''s', 'a"b', '$HOME', '${HOME}', '`id`', '$(id)', 'back\slash', 'trail\', ...
     '\\two', '*', 'a*b?c[d]', '~', '~/x', '=x', '-n', '--', 'semi;colon', 'amp&er|pipe', '<in>', '(paren)', ...
     '!bang', '!!', '#hash', '%pct%', '^caret', '{a,b}', '\''', char([231 32 287 32 305 32 351 32 252]), '', ...
     '''', '''''', 'a''"''b', 'x=1 y=2', 'C:\Users\A B\.ssh\id', 'gemstone@192.168.7.2:/tmp/'};
shells = {'/bin/sh', '/bin/dash', '/bin/bash', '/bin/zsh'};
shells = shells(cellfun(@isfile, shells));
nsh = 0;
for k = 1:numel(S)
    q = o1board.localQuote(S{k}, 'sh');
    f = fullfile(scratch, 'q.sh');
    o1board.writeText(f, sprintf('printf ''%%s'' %s', q));
    for j = 1:numel(shells)
        [st, out] = system([shells{j} ' ' f]);
        assert(st == 0 && strcmp(out, S{k}), 'sh quoting: %s gave "%s" for "%s" (quoted %s)', shells{j}, out, S{k}, q);
        nsh = nsh + 1;
    end
    [st, out] = system(['printf ''%s'' ' q]);              % MATLAB's own shell (zsh on this Mac)
    assert(st == 0 && strcmp(out, S{k}), 'sh quoting through system(): "%s" for "%s"', out, S{k});
    nsh = nsh + 1;
end
fprintf('localQuote sh: %d strings x (%s + MATLAB system) = %d round trips, all equal\n', numel(S), ...
        strjoin(shells, ', '), nsh);

ncmd = 0; nref = 0;
for k = 1:numel(S)
    if any(ismember(S{k}, '"%!'))
        try
            o1board.localQuote(S{k}, 'cmd');
            error('cmd quoting accepted "%s"', S{k});
        catch e
            assert(strcmp(e.identifier, 'o1board:quote'), 'wrong error for "%s": %s', S{k}, e.message);
        end
        nref = nref + 1;
        continue
    end
    q = o1board.localQuote(S{k}, 'cmd');
    assert(cmdSafe(q), 'cmd quoting: %s is not safe for cmd.exe', q);
    a = msvcArgs(['prog ' q ' next']);
    assert(numel(a) == 3 && strcmp(a{2}, S{k}) && strcmp(a{3}, 'next'), 'cmd quoting: %s parses to %s', q, ...
           strjoin(a, ' | '));
    ncmd = ncmd + 1;
end
fprintf('localQuote cmd: %d strings parse back unchanged under the C runtime rules; %d with ", %% or ! refused\n', ...
        ncmd, nref);

%% 2. remote quoting
R = [S, {sprintf('two\nlines'), sprintf('tab\there'), '''\''''', 'a''b''c'}];
rshells = {'/bin/dash', '/bin/sh'};
rshells = rshells(cellfun(@isfile, rshells));
for k = 1:numel(R)
    f = fullfile(scratch, 'r.sh');
    o1board.writeText(f, sprintf('printf ''%%s'' %s', o1board.remoteQuote(R{k})));
    for j = 1:numel(rshells)
        [st, out] = system([rshells{j} ' ' f]);
        assert(st == 0 && strcmp(out, R{k}), 'remoteQuote: %s gave "%s" for "%s"', rshells{j}, out, R{k});
    end
end
g = fullfile(scratch, 'glob dir');
mkdir(g);
for n = {'a1.txt', 'a2.txt', 'b.txt', 'it''s x.txt', 'q1', 'q22'}
    o1board.writeText(fullfile(g, n{1}), 'x');
end
G = {'a*.txt', 'a1.txt a2.txt'; 'it''s*', 'it''s x.txt'; 'q?', 'q1'; 'nomatch*', 'nomatch*'; '*.txt', ...
     'a1.txt a2.txt b.txt it''s x.txt'; '~/q1', '~/q1'};
for k = 1:size(G, 1)
    f = fullfile(scratch, 'g.sh');
    o1board.writeText(f, sprintf('HOME=%s\ncd %s || exit 9\nset -- %s\nprintf ''%%s\\n'' "$@"', ...
        o1board.remoteQuote(g), o1board.remoteQuote(g), o1board.remoteQuote(G{k, 1}, true)));
    want = strrep(G{k, 2}, '~', g);
    [st, out] = system(['/bin/dash ' f]);
    got = strjoin(splitlines(strtrim(out)), ' ');
    assert(st == 0 && strcmp(got, want), 'remoteQuote glob %s: got "%s", want "%s"', G{k, 1}, got, want);
end
fprintf('remoteQuote: %d strings round trip through %s; %d glob patterns expand as expected\n', numel(R), ...
        strjoin(rshells, ', '), size(G, 1));

%% 3. construction, argument checks, ssh errors
o = o1board([], [], [], 'Connect', false);
assert(strcmp(o.ip, '192.168.7.2') && strcmp(o.user, 'gemstone') && strcmp(o.buildFolder, ...
       '/home/gemstone/o1-simulink-build') && o.port == 22 && isempty(o.hostAddress), 'defaults wrong');
o2 = o1board('10.1.2.3', 'pi', [], 'Connect', false, 'Port', 2222, 'BuildFolder', '/srv/build');
assert(strcmp(o2.ip, '10.1.2.3') && strcmp(o2.user, 'pi') && o2.port == 2222 && strcmp(o2.buildFolder, '/srv/build'));
fprintf('construction: defaults %s@%s, build folder %s; other address, user, port and folder taken\n', o.user, ...
        o.ip, o.buildFolder);
expectError(@() o1board('a b', [], [], 'Connect', false), 'o1board:address');
expectError(@() o1board('-oProxyCommand=x', [], [], 'Connect', false), 'o1board:address');
expectError(@() o1board('1.2.3.4', 'bad user', [], 'Connect', false), 'o1board:user');
expectError(@() o1board('1.2.3.4', 'u', fullfile(scratch, 'no_key'), 'Connect', false), 'o1board:key');
expectError(@() o1board('1.2.3.4', 'u', [], 'Connect', false, 'BuildFolder', 'relative/x'), 'o1board:path');
expectError(@() o1board('1.2.3.4', 'u', [], 'Connect', false, 'BuildFolder', '/a b'), 'o1board:path');
expectError(@() reboot(o), 'o1board:reboot');
expectError(@() getFile(o, 'has space'), 'o1board:path');
expectError(@() putFile(o, fullfile(scratch, 'none.bin')), 'o1board:notFound');
disp('argument checks: bad address, user, key, build folder, remote path refused; reboot(o) without Confirm refused');

t0 = tic;
e = expectError(@() o1board('192.0.2.1', 'gemstone', [], 'ConnectTimeout', 2), 'o1board:noAnswer');
fprintf('no answer (192.0.2.1, ConnectTimeout 2 s) after %.1f s:\n  %s\n', toc(t0), strrep(e.message, newline, ' '));
assert(toc(t0) < 20, 'no-answer error took too long');
e = expectError(@() o1board('127.0.0.1', 'gemstone', [], 'Port', 1, 'ConnectTimeout', 2), 'o1board:refused');
fprintf('refused (127.0.0.1 port 1):\n  %s\n', strrep(e.message, newline, ' '));

C = {255, 'ssh: connect to host 1.2.3.4 port 22: Connection timed out', 'o1board:noAnswer'
     255, 'ssh: connect to host 1.2.3.4 port 22: Operation timed out', 'o1board:noAnswer'
     255, 'ssh: connect to host 1.2.3.4 port 22: No route to host', 'o1board:noAnswer'
     255, 'ssh: connect to host 1.2.3.4 port 22: Connection refused', 'o1board:refused'
     255, 'gemstone@192.168.7.2: Permission denied (publickey,password).', 'o1board:auth'
     255, sprintf('@@@\n@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @\nHost key verification failed.'), ...
          'o1board:hostKey'
     255, 'ssh: Could not resolve hostname o1: nodename nor servname provided, or not known', 'o1board:resolve'
     9009, '''ssh'' is not recognized as an internal or external command,', 'o1board:noSSH'
     127, 'zsh:1: command not found: ssh', 'o1board:noSSH'
     255, 'kex_exchange_identification: read: Connection reset by peer', 'o1board:ssh'
     1, 'scp: /root/x: Permission denied', ''
     3, '', ''
     0, 'anything', ''};
for k = 1:size(C, 1)
    id = o1board.sshProblem(C{k, 1}, C{k, 2});
    assert(strcmp(id, C{k, 3}), 'ssh text %d classified as "%s", want "%s"', k, id, C{k, 3});
end
fprintf('ssh error texts: %d classified as expected\n', size(C, 1));

%% 4. local path of the commands with a fake ssh and scp
remote = fullfile(scratch, 'remote');
mkdir(remote);
fakeSsh = fullfile(scratch, 'fake_ssh');
o1board.writeText(fakeSsh, sprintf(['#!/bin/sh\n# fake ssh: runs the board side here, in a clean environment\n' ...
    'cd %s || exit 1\nexec env -i HOME=%s PATH=/usr/bin:/bin SSH_CLIENT=''10.9.8.7 50000 22'' /bin/sh -s\n'], ...
    o1board.localQuote(remote, 'sh'), o1board.localQuote(remote, 'sh')));
fakeScp = fullfile(scratch, 'fake_scp');
o1board.writeText(fakeScp, sprintf([ ...
    '#!/bin/sh\n# fake scp: "user@host:path" is %s/path here (or the absolute path)\n' ...
    'H=%s\n' ...
    'while [ $# -gt 0 ]; do case "$1" in -P|-o|-i) shift 2 ;; -*) shift ;; *) break ;; esac; done\n' ...
    'n=$#; eval "dst=\\${$n}"\n' ...
    'strip() { case "$1" in *@*:*) p=${1#*:}; case "$p" in /*) printf "%%s" "$p" ;; *) printf "%%s/%%s" "$H" "$p" ;; ' ...
    'esac ;; *) printf "%%s" "$1" ;; esac; }\n' ...
    'd=$(strip "$dst"); i=0\n' ...
    'for a in "$@"; do\n' ...
    '  i=$((i + 1)); [ $i -eq $n ] && break\n' ...
    '  case "$a" in *@*:*) for f in $(strip "$a"); do cp -R "$f" "$d" || exit 1; done ;; ' ...
    '*) cp -R "$a" "$d" || exit 1 ;; esac\n' ...
    'done\n'], remote, o1board.localQuote(remote, 'sh')));
system(['chmod 700 ' o1board.localQuote(fakeSsh, 'sh') ' ' o1board.localQuote(fakeScp, 'sh')]);

f = o1board('board.example', 'tester', [], 'SSHCommand', fakeSsh, 'SCPCommand', fakeScp);
assert(strcmp(f.hostAddress, '10.9.8.7'), 'hostAddress from SSH_CLIENT: "%s"', f.hostAddress);
out = system(f, 'printf ''%s|'' "$HOME" ''$HOME'' \$HOME `echo tick` "a\"b" ''c\d''');
want = [remote '|$HOME|$HOME|tick|a"b|c\d|'];
assert(strcmp(out, want), 'remote command: got %s, want %s', out, want);
fprintf('system(): remote command expanded only on the "board" side: %s\n', out);
[out, st] = system(f, 'echo x; exit 3');
assert(st == 3 && strcmp(out, sprintf('x\n')), 'exit status');
expectError(@() system(f, 'exit 4'), 'o1board:command');
out = system(f, 'cat; echo after');
assert(strcmp(strtrim(out), 'after'), 'stdin of a command is not /dev/null');
f.sudoCommand = 'env';
out = system(f, 'echo "as $0"', 'sudo');
assert(strcmp(strtrim(out), 'as sh'), 'sudo form: %s', out);
f.sudoCommand = 'sudo -n';
disp('system(): exit status, error, stdin from /dev/null, sudo form as expected');

mkdir(fullfile(remote, 'del'));
mkdir(fullfile(remote, 'del', 'a9.txt'));
for n = {'a1.txt', 'a2.txt', 'b.txt'}
    o1board.writeText(fullfile(remote, 'del', n{1}), 'x');
end
lastwarn('');
w = warning('off', 'o1board:folder');
n = deleteFile(f, '~/del/a*.txt');
warning(w);
[~, wid] = lastwarn();
assert(n == 2 && ~isfile(fullfile(remote, 'del', 'a1.txt')) && isfile(fullfile(remote, 'del', 'b.txt')) && ...
       isfolder(fullfile(remote, 'del', 'a9.txt')) && strcmp(wid, 'o1board:folder'), 'deleteFile with *');
w = warning('off', 'o1board:notFound');
assert(deleteFile(f, 'del/none*') == 0, 'deleteFile of nothing');
warning(w);
disp('deleteFile: 2 files matched by ~/del/a*.txt deleted, the matching folder kept, no match gives a warning');

loc = fullfile(scratch, 'local dir with space');
mkdir(loc);
bytes = uint8([0:255, 255:-1:0, 10, 13, 10]);
fid = fopen(fullfile(loc, 'data file.bin'), 'w'); fwrite(fid, bytes); fclose(fid);
o1board.writeText(fullfile(loc, 'n1.txt'), 'one');
o1board.writeText(fullfile(loc, 'n2.txt'), 'two');
mkdir(fullfile(remote, 'up'));
putFile(f, fullfile(loc, 'data file.bin'), 'up/');
putFile(f, fullfile(loc, '*.txt'), 'up/');
assert(isfile(fullfile(remote, 'up', 'data file.bin')) && isfile(fullfile(remote, 'up', 'n2.txt')), 'putFile');
back = fullfile(scratch, 'back dir');
mkdir(back);
getFile(f, 'up/n*.txt', back);
assert(isfile(fullfile(back, 'n1.txt')) && strcmp(fileread(fullfile(back, 'n2.txt')), 'two'), 'getFile with *');
fid = fopen(fullfile(remote, 'up', 'data file.bin')); got = fread(fid, Inf, '*uint8')'; fclose(fid);
assert(isequal(got, bytes), 'putFile changed the bytes');
expectError(@() getFile(f, 'up/missing.txt', back), 'o1board:copy');
disp('putFile/getFile: local paths with spaces, * on both sides, bytes unchanged, missing file gives an error');

t = listModels(f);
assert(istable(t) && height(t) == 0 && numel(t.Properties.VariableNames) == 9, 'listModels on a host without /proc');
disp('listModels: runs through the fake ssh (no /proc here: empty table with 9 variables)');

%% 5. parsing, unit text, openShell, Windows command lines
canned = sprintf(['noise\n' ...
    'O1M|1200|1|gemstone|1765000000|1|80||/home/gemstone/o1-simulink-build/tp1/o1_blink\n' ...
    'O1M|1201|1200|gemstone|1765000001|0|0||/home/gemstone/o1-simulink-build/tp1/o1_blink\n' ...
    'O1M|1300|1299|root|1765000100|1|80|o1-model-o1_tidl.service|/home/gemstone/b/tp2/o1_tidl\n']);
t = o1board.parseModels(canned);
assert(height(t) == 2 && isequal(t.name, ["o1_blink"; "o1_tidl"]) && isequal(t.pid, [1200; 1300]) && ...
       all(t.policy == "SCHED_FIFO") && isequal(t.priority, [80; 80]) && t.service(2) == "o1-model-o1_tidl.service" ...
       && t.log(1) == "/home/gemstone/o1-simulink-build/tp1/o1_blink.log" && t.user(2) == "root" && ...
       posixtime(t.started(1)) == 1765000000, 'listModels parsing');
disp('listModels parsing: guardian copy dropped, policy, priority, unit, log path, start time right');

exe = '/home/gemstone/o1-simulink-build/tp1/o1_blink';
u1 = o1board.runOnBootUnit('o1_blink', exe, 'gemstone');
assert(strcmp(u1, expectedUnitUser()), 'unit text (user, Restart=no) differs:\n%s', u1);
u2 = o1board.runOnBootUnit('o1_tidl', '/home/gemstone/b/tp2/o1_tidl', 'gemstone', 'Restart', 'on-failure', ...
                           'NeedsRoot', true);
assert(strcmp(u2, expectedUnitRoot()), 'unit text (root, Restart=on-failure) differs:\n%s', u2);
expectError(@() o1board.runOnBootUnit('o1_blink', '/home/x y/o1_blink', 'gemstone'), 'o1board:path');
expectError(@() o1board.runOnBootUnit('o1 blink', exe, 'gemstone'), 'o1board:name');
fprintf('systemd unit text: equal to the expected text for a user model and a root model; sample:\n%s', u1);

keyDir = fullfile(scratch, 'key dir');
mkdir(keyDir);
key = fullfile(keyDir, 'id test');
o1board.writeText(key, 'not a real key');
k = o1board('192.168.7.2', 'gemstone', key, 'Connect', false);
c = openShell(k, 'Open', false, 'Platform', 'win');
assert(startsWith(c, 'start "O1 shell" '), 'Windows shell command');
a = msvcArgs(extractAfter(c, 'start "O1 shell" '));
iKey = find(strcmp(a, '-i'));
assert(strcmp(a{1}, 'ssh') && strcmp(a{end}, 'gemstone@192.168.7.2') && strcmp(a{iKey + 1}, key) && ...
       ~any(strcmp(a, 'BatchMode=yes')), 'Windows shell command parses wrong: %s', strjoin(a, ' | '));
c = openShell(k, 'Open', false, 'Platform', 'mac');
assert(~isempty(regexp(c, '^open \S+\.command$', 'once')), 'macOS shell command: %s', c);
c = openShell(k, 'Open', false, 'Platform', 'linux');
assert(~isempty(regexp(c, '^x-terminal-emulator -e sh \S+\.sh &$', 'once')), 'Linux shell command: %s', c);
line = k.sshLine('C:\Temp dir\s 1.sh', 'C:\Temp dir\e.txt', 'cmd');
p = regexp(line, '^(.*) < (.*) 2> (.*)$', 'tokens', 'once');
a = msvcArgs(p{1});
assert(cmdSafeLine(line) && strcmp(a{end - 2}, 'gemstone@192.168.7.2') && strcmp(a{end - 1}, 'sh') && ...
       strcmp(a{end}, '-s') && strcmp(a{find(strcmp(a, '-i')) + 1}, key) && any(strcmp(a, 'BatchMode=yes')) && ...
       isequal(msvcArgs(p{2}), {'C:\Temp dir\s 1.sh'}) && isequal(msvcArgs(p{3}), {'C:\Temp dir\e.txt'}), ...
       'Windows ssh command parses wrong: %s', line);
line = k.scpLine({o1board.localQuote('C:\My Files\a b.bin', 'cmd'), ...
                  o1board.localQuote('gemstone@192.168.7.2:/tmp/', 'cmd')}, 'C:\Temp dir\e.txt', 'cmd');
p = regexp(line, '^(.*) 2> (.*)$', 'tokens', 'once');
a = msvcArgs(p{1});
assert(cmdSafeLine(line) && strcmp(a{1}, 'scp') && strcmp(a{end - 1}, 'C:\My Files\a b.bin') && ...
       strcmp(a{end}, 'gemstone@192.168.7.2:/tmp/') && strcmp(a{find(strcmp(a, '-P')) + 1}, '22'), ...
       'Windows scp command parses wrong: %s', line);
fprintf('openShell: Windows, macOS and Linux commands as expected; Windows ssh and scp lines parse right:\n  %s\n', ...
        line);

%% 6. Code Analyzer and shell syntax
files = {fullfile(root, 'toolbox', 'o1board.m'), fullfile(root, 'toolbox', 'o1_check_board.m'), ...
         fullfile(here, 'test_tools_offline.m'), fullfile(here, 'test_tools_docker.m'), ...
         fullfile(here, 'test_board_tools.m')};
files = files(cellfun(@isfile, files));
ci = codeIssues(files);
if ~isempty(ci.Issues)
    disp(ci.Issues(:, {'FullFilename', 'LineStart', 'Description'}));
end
assert(isempty(ci.Issues), 'Code Analyzer issues');
fprintf('codeIssues: no issues in %d files\n', numel(files));
if isfile('/bin/dash')
    for s = {'o1_models.sh', 'o1_check_board.sh'}
        [st, out] = system(['/bin/dash -n ' o1board.localQuote(fullfile(root, 'toolbox', 'private', s{1}), 'sh')]);
        assert(st == 0, 'dash -n %s: %s', s{1}, out);
    end
    disp('dash -n: private/o1_models.sh and private/o1_check_board.sh accepted');
end

clear cleanScratch
disp('TOOLS OFFLINE CHECK PASSED');
end

% ------------------------------------------------------------------------------------------------------------------
function e = expectError(fn, id)
try
    fn();
catch e
    assert(strcmp(e.identifier, id), 'expected error %s, got %s: %s', id, e.identifier, e.message);
    return
end
error('expected error %s, got none', id);
end

function ok = cmdSafe(q)
% one argument as cmd.exe sees it: no % or ! anywhere (expanded even inside quotes), no operators or spaces outside
% double quotes, quotes balanced
inq = false;
ok = true;
for c = q
    if c == '"'
        inq = ~inq;
    elseif any(c == '%!') || (~inq && any(c == '&|<>()^ '))
        ok = false;
    end
end
ok = ok && ~inq;
end

function ok = cmdSafeLine(line)
% a whole command line: % and ! nowhere, and outside quotes only the redirections it adds < and 2>
inq = false;
ok = ~any(ismember(line, '%!'));
bare = '';
for c = line
    if c == '"'
        inq = ~inq;
    elseif ~inq
        bare(end + 1) = c; %#ok<AGROW>
    end
end
bare = regexprep(bare, ' (<|2>) ', ' ');
ok = ok && ~inq && ~any(ismember(bare, '&|<>()^'));
end

function a = msvcArgs(line)
% split a command line the way the Microsoft C runtime does for argv (rules since 2008): whitespace separates
% arguments outside quotes; 2n backslashes before " give n backslashes and a quote that toggles quoting, 2n+1 give
% n backslashes and a literal "; other backslashes are literal; "" inside quotes is a literal "
a = {};
i = 1;
n = numel(line);
while true
    while i <= n && any(line(i) == sprintf(' \t')), i = i + 1; end
    if i > n, break; end
    arg = '';
    inq = false;
    while i <= n
        c = line(i);
        if ~inq && any(c == sprintf(' \t'))
            break
        elseif c == '\'
            j = i;
            while j <= n && line(j) == '\', j = j + 1; end
            nb = j - i;
            if j <= n && line(j) == '"'
                arg = [arg repmat('\', 1, floor(nb / 2))]; %#ok<AGROW>
                if mod(nb, 2) == 1
                    arg(end + 1) = '"'; %#ok<AGROW>
                    i = j + 1;
                else
                    i = j;
                end
            else
                arg = [arg repmat('\', 1, nb)]; %#ok<AGROW>
                i = j;
            end
        elseif c == '"'
            if inq && i < n && line(i + 1) == '"'
                arg(end + 1) = '"'; %#ok<AGROW>
                i = i + 2;
            else
                inq = ~inq;
                i = i + 1;
            end
        else
            arg(end + 1) = c; %#ok<AGROW>
            i = i + 1;
        end
    end
    a{end + 1} = arg; %#ok<AGROW>
end
end

function u = expectedUnitUser()
u = strjoin({
    '# o1-simulink: starts the Simulink model o1_blink at boot. Written by o1board.addRunOnBoot;'
    '# remove it with removeRunOnBoot(o, ''o1_blink'').'
    '[Unit]'
    'Description=o1-simulink model o1_blink'
    'Wants=network-online.target'
    'After=network-online.target'
    ''
    '[Service]'
    'Type=simple'
    'User=gemstone'
    'WorkingDirectory=/home/gemstone/o1-simulink-build/tp1'
    '# The rights a start from Simulink gives with setcap: SCHED_FIFO priority and locked memory.'
    'AmbientCapabilities=CAP_SYS_NICE CAP_IPC_LOCK'
    '# Output to <executable>.log, as for a start from Simulink; its last lines go to the journal at the end.'
    'ExecStart=/bin/sh -c ''exec "$$0" > "$$0.log" 2>&1 < /dev/null'' /home/gemstone/o1-simulink-build/tp1/o1_blink'
    'ExecStopPost=-/usr/bin/tail -n 20 /home/gemstone/o1-simulink-build/tp1/o1_blink.log'
    '# Stop: SIGTERM to the program only, SIGKILL to it after 5 s. Its safe-stop guardian is not signaled;'
    '# it sets the outputs to their safe values when the program has ended, then exits by itself.'
    'KillMode=process'
    'TimeoutStopSec=5'
    '# A program that ends or crashes stays stopped, with its outputs at their safe values.'
    'Restart=no'
    ''
    '[Install]'
    'WantedBy=multi-user.target'
    ''}, newline);
end

function u = expectedUnitRoot()
u = strjoin({
    '# o1-simulink: starts the Simulink model o1_tidl at boot. Written by o1board.addRunOnBoot;'
    '# remove it with removeRunOnBoot(o, ''o1_tidl'').'
    '[Unit]'
    'Description=o1-simulink model o1_tidl'
    'Wants=network-online.target'
    'After=network-online.target'
    'StartLimitIntervalSec=60'
    'StartLimitBurst=5'
    ''
    '[Service]'
    'Type=simple'
    '# The model uses a block that needs root (TIDL); a start from Simulink runs it as root too.'
    'User=root'
    'WorkingDirectory=/home/gemstone/b/tp2'
    '# The log stays owned by gemstone, so that a later start from Simulink can overwrite it.'
    'ExecStartPre=/bin/sh -c '': > "$$0.log" && chown gemstone: "$$0.log"'' /home/gemstone/b/tp2/o1_tidl'
    '# Output to <executable>.log, as for a start from Simulink; its last lines go to the journal at the end.'
    'ExecStart=/bin/sh -c ''exec "$$0" > "$$0.log" 2>&1 < /dev/null'' /home/gemstone/b/tp2/o1_tidl'
    'ExecStopPost=-/usr/bin/tail -n 20 /home/gemstone/b/tp2/o1_tidl.log'
    '# Stop: SIGTERM to the program only, SIGKILL to it after 5 s. Its safe-stop guardian is not signaled;'
    '# it sets the outputs to their safe values when the program has ended, then exits by itself.'
    'KillMode=process'
    'TimeoutStopSec=5'
    '# Started again 2 s after a crash or an error exit, at most 5 times in 60 s.'
    'Restart=on-failure'
    'RestartSec=2'
    ''
    '[Install]'
    'WantedBy=multi-user.target'
    ''}, newline);
end
