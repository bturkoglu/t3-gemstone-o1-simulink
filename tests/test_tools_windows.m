function test_tools_windows()
%TEST_TOOLS_WINDOWS  Windows checks of the command lines o1board builds for ssh.exe and scp.exe; no board needed.
%   test_tools_offline checks the cmd.exe quoting against a model of the argument rules; this test uses the real
%   ones. It compiles two small programs with the C compiler of Visual Studio (found through mex or vswhere):
%   1. echoargs: every quoted test string goes through MATLAB's system() (cmd.exe) and the C runtime's argument
%      parser and must come back unchanged; ", % and ! must be refused.
%   2. fake ssh: o1board is pointed at it with 'SSHCommand'. It records the argument vector ssh.exe would get
%      (key file in a folder with spaces, options, user@address, "sh -s") and runs the script o1board sends on its
%      standard input with the sh of Git for Windows, so system(o, ...) is checked end to end: output, exit status,
%      no expansion of $, quotes or backslashes on this computer.
%   3. ssh.exe and scp.exe of Windows' OpenSSH client are on the path.
%   Skipped (with a message) on other systems, without a Visual Studio C compiler, or (part 2) without Git's sh.
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
if ~ispc
    disp('test_tools_windows: SKIPPED (not Windows)');
    return
end
here = fileparts(mfilename('fullpath'));
addpath(fullfile(fileparts(here), 'toolbox'));
work = [tempname ' with space'];
mkdir(work);
cleanWork = onCleanup(@() rmdir(work, 's'));

vcvars = findVcvars();
if isempty(vcvars)
    disp('test_tools_windows: SKIPPED (no Visual Studio C compiler found)');
    return
end
echoExe = compileC(vcvars, work, 'echoargs', echoSource());
sshExe = compileC(vcvars, work, 'fakessh', fakeSshSource());
fprintf('compiled with %s\n', vcvars);

%% 1. cmd.exe and the C runtime
S = {'plain', 'with space', 'it''s', '$HOME', '${HOME}', '`id`', '$(id)', 'back\slash', 'trail\', '\\two', ...
     '*', 'a*b?c[d]', '~', '~/x', '=x', '-n', '--', 'semi;colon', 'amp&er|pipe', '<in>', '(paren)', '#hash', ...
     '^caret', '{a,b}', '\''', '', '''', 'a''b', 'x=1 y=2', 'C:\Users\A B\.ssh\id', 'gemstone@192.168.7.2:/tmp/', ...
     'C:\dir with space\', char([231 32 287 32 305 32 351 32 252])};
nok = 0;
for k = 1:numel(S)
    q = o1board.localQuote(S{k}, 'cmd');
    [st, out] = system(['"' echoExe '" ' q ' next']);
    got = decodeArgs(out);
    assert(st == 0 && numel(got) == 2 && strcmp(got{1}, S{k}) && strcmp(got{2}, 'next'), ...
           'cmd.exe: %s came back as [%s]', q, strjoin(got, ' | '));
    nok = nok + 1;
end
for bad = {'a"b', '%pct%', '!bang'}
    try
        o1board.localQuote(bad{1}, 'cmd');
        error('quoting accepted "%s"', bad{1});
    catch e
        assert(strcmp(e.identifier, 'o1board:quote'), 'wrong error for "%s": %s', bad{1}, e.message);
    end
end
fprintf('cmd.exe and the C runtime: %d strings came back unchanged; ", %% and ! refused\n', nok);

%% 2. o1board with a fake ssh.exe
gitSh = findGitSh();
keyDir = fullfile(work, 'key folder');
mkdir(keyDir);
key = fullfile(keyDir, 'id_test');
fid = fopen(key, 'w'); fprintf(fid, 'not a key\n'); fclose(fid);
o = o1board('192.0.2.7', 'gemstone', key, 'Connect', false, 'SSHCommand', ['"' sshExe '"'], 'Port', 2222);
argLog = fullfile(work, 'ssh args.txt');
setenv('O1_FAKE_SSH_LOG', argLog);
setenv('O1_FAKE_SH', gitSh);
cleanEnv = onCleanup(@() cellfun(@(v) setenv(v, ''), {'O1_FAKE_SSH_LOG', 'O1_FAKE_SH'}));
if isempty(gitSh)
    try
        system(o, 'true');
    catch
    end
    disp('fake ssh: no sh of Git for Windows; only the argument vector is checked');
else
    out = system(o, 'printf ''%s|'' "$HOME" ''a b'' ''$x'' "back\\slash" "it''s"');
    assert(contains(out, '|a b|$x|back\slash|it''s|'), 'remote output wrong: %s', out);
    [out3, st3] = system(o, 'echo to stderr >&2; exit 3');
    assert(st3 == 3 && contains(out3, 'to stderr'), 'exit status %d, output "%s" (want 3, "to stderr")', st3, out3);
    fprintf('system(o, ...) through the fake ssh and Git''s sh: output and exit status as expected\n');
end
a = strsplit(strtrim(fileread(argLog)), newline);
a = strtrim(a(2:end));                 % argv(0) is the program
want = {'-T', '-o', 'BatchMode=yes', '-i', key, '-p', '2222', 'gemstone@192.0.2.7', 'sh', '-s'};
for k = 1:numel(want)
    assert(any(strcmp(a, want{k})), 'ssh argument "%s" missing; got: %s', want{k}, strjoin(a, ' | '));
end
assert(strcmp(a{end - 2}, 'gemstone@192.0.2.7') && strcmp(a{end - 1}, 'sh') && strcmp(a{end}, '-s'), ...
       'ssh arguments end wrongly: %s', strjoin(a, ' | '));
fprintf('ssh argument vector: %s\n', strjoin(a, ' '));

%% 3. Windows OpenSSH client
[s1, p1] = system('where ssh.exe');
[s2, p2] = system('where scp.exe');
assert(s1 == 0 && s2 == 0, 'ssh.exe or scp.exe not on the path (Windows optional feature "OpenSSH Client")');
fprintf('ssh.exe: %s; scp.exe: %s\n', firstLine(p1), firstLine(p2));
disp('WINDOWS TOOLS CHECK PASSED');
end

function v = findVcvars()
v = '';
roots = {};
try
    cc = mex.getCompilerConfigurations('C', 'Selected');
    if ~isempty(cc) && contains(cc.Name, 'Microsoft')
        roots{end + 1} = cc.Location;
    end
catch
end
vswhere = fullfile(getenv('ProgramFiles(x86)'), 'Microsoft Visual Studio', 'Installer', 'vswhere.exe');
if isfile(vswhere)
    [st, out] = system(['"' vswhere '" -latest -products * -property installationPath']);
    if st == 0 && ~isempty(strtrim(out))
        roots{end + 1} = firstLine(out);
    end
end
for k = 1:numel(roots)
    f = fullfile(roots{k}, 'VC', 'Auxiliary', 'Build', 'vcvars64.bat');
    if isfile(f)
        v = f;
        return
    end
end
end

function exe = compileC(vcvars, work, name, src)
c = fullfile(work, [name '.c']);
fid = fopen(c, 'w'); fwrite(fid, src); fclose(fid);
exe = fullfile(work, [name '.exe']);
[st, out] = system(sprintf('call "%s" >nul && cd /d "%s" && cl /nologo /W4 /WX /O2 %s.c /Fe:%s.exe', vcvars, work, ...
                           name, name));
assert(st == 0 && isfile(exe), 'compiling %s failed:\n%s', name, out);
end

function sh = findGitSh()
sh = '';
for r = {getenv('ProgramFiles'), getenv('ProgramW6432'), getenv('LOCALAPPDATA')}
    for sub = {fullfile('Git', 'bin', 'sh.exe'), fullfile('Programs', 'Git', 'bin', 'sh.exe')}
        f = fullfile(r{1}, sub{1});
        if ~isempty(r{1}) && isfile(f)
            sh = f;
            return
        end
    end
end
end

function args = decodeArgs(out)
% echoargs prints each argument (after the program name) as UTF-8 bytes in hexadecimal, one line each
lines = strsplit(strtrim(out), newline);
args = cell(1, numel(lines));
for k = 1:numel(lines)
    h = strtrim(lines{k});
    if strcmp(h, '-')
        args{k} = '';
    else
        args{k} = native2unicode(uint8(hex2dec(reshape(h, 2, []).')).', 'UTF-8');
    end
end
end

function s = firstLine(t)
s = strtrim(t);
s = strtrim(s(1:min([numel(s), find(s == newline | s == char(13), 1) - 1])));
end

function s = echoSource()
s = strjoin({
'/* echoargs: prints each argument as UTF-8 bytes in hexadecimal, one per line ("-" for an empty one). */'
'#include <stdio.h>'
'#include <windows.h>'
'int wmain(int argc, wchar_t **argv)'
'{'
'    for (int i = 1; i < argc; i++) {'
'        char buf[4096];'
'        int n = WideCharToMultiByte(CP_UTF8, 0, argv[i], -1, buf, sizeof buf, NULL, NULL);'
'        if (n <= 1) { printf("-\n"); continue; }'
'        for (int j = 0; j < n - 1; j++) printf("%02x", (unsigned char)buf[j]);'
'        printf("\n");'
'    }'
'    return 0;'
'}'}, newline);
end

function s = fakeSshSource()
s = strjoin({
'/* fake ssh: writes its arguments to %O1_FAKE_SSH_LOG%, one per line; if they end in "sh -s", runs %O1_FAKE_SH% -s'
'   with the same standard input, output and error, and returns its exit status. */'
'#include <process.h>'
'#include <stdio.h>'
'#include <stdlib.h>'
'#include <string.h>'
'int main(int argc, char **argv)'
'{'
'    char *log = NULL, *sh = NULL;'
'    size_t n;'
'    _dupenv_s(&log, &n, "O1_FAKE_SSH_LOG");'
'    _dupenv_s(&sh, &n, "O1_FAKE_SH");'
'    if (log != NULL && log[0] != 0) {'
'        FILE *f = NULL;'
'        if (fopen_s(&f, log, "wb") == 0 && f != NULL) {'
'            for (int i = 0; i < argc; i++) fprintf(f, "%s\n", argv[i]);'
'            fclose(f);'
'        }'
'    }'
'    if (argc >= 3 && strcmp(argv[argc - 2], "sh") == 0 && strcmp(argv[argc - 1], "-s") == 0 && sh != NULL && sh[0] != 0) {'
'        fflush(stdout);'
'        return (int)_spawnl(_P_WAIT, sh, "sh", "-s", NULL);'
'    }'
'    return 255;'
'}'}, newline);
end
