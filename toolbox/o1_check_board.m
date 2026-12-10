function r = o1_check_board(varargin)
%O1_CHECK_BOARD  Check over SSH that a T3 Gemstone O1 is ready for this package; print PASS or FAIL and a fix.
%
%   o1_check_board                       the default board, gemstone@192.168.7.2 (see o1board)
%   o1_check_board(o)                    the board of an o1board object
%   o1_check_board(ip, user, keyfile)    as o1board(ip, user, keyfile)
%   r = o1_check_board(..., 'MinFreeMB', 500)
%
%   Checks: SSH login, PREEMPT_RT kernel, gcc, g++, make, cmake 3.15 or newer, libgpiod-dev, libasound2-dev, SPI
%   nodes, the IMU's SPI device, I2C nodes, can0, the five PWM units (ECAP1 and ECAP2 drive GPIO16 and GPIO18),
%   the udev rule board/61-o1-pwm.rules, TIDL-RT header and library, the C7x firmware, real-time rights (limits
%   or setcap through sudo), passwordless sudo, group gpio, free space in the build folder, the board clock.
%
%   Nothing on the board is changed. For each failed check the fix is printed (commands to run on the board, or a
%   MATLAB command); run them yourself. Install only the packages named; do not run apt upgrade.
%
%   r is a struct array with fields id, name, pass (logical), detail, need (what depends on it) and fix.
%
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

minFree = 500;
k = find(cellfun(@(a) (ischar(a) || isstring(a)) && strcmpi(a, 'MinFreeMB'), varargin), 1);
if ~isempty(k)
    minFree = varargin{k + 1};
    varargin(k:k + 1) = [];
end
if ~isempty(varargin) && isa(varargin{1}, 'o1board')
    o = varargin{1};
else
    o = o1board(varargin{:});
end

here = fileparts(mfilename('fullpath'));
ruleFile = fullfile(fileparts(here), 'board', '61-o1-pwm.rules');
rule = '';
if isfile(ruleFile)
    rule = strrep(fileread(ruleFile), sprintf('\r\n'), newline);
end
script = sprintf('BF=%s\nMINMB=%d\nRULE=%s\n%s', o1board.remoteQuote(o.buildFolder), round(minFree), ...
                 o1board.remoteQuote(rule), fileread(fullfile(here, 'private', 'o1_check_board.sh')));
t0 = posixtime(datetime('now', 'TimeZone', 'UTC'));
[out, ~] = o.system(script);
t1 = posixtime(datetime('now', 'TimeZone', 'UTC'));

info = regexp(out, 'O1T\|\d+\|([^|\n]*)\|([^\n]*)', 'tokens', 'once');
if isempty(info)
    error('o1_check_board:answer', 'The check script did not run on %s@%s:\n%s', o.user, o.ip, out);
end
rows = regexp(out, '(?m)^O1C\|([^|]*)\|([01])\|([^|]*)\|([^\n]*)$', 'tokens');
meta = checks(o, ruleFile);
r = struct('id', {}, 'name', {}, 'pass', {}, 'detail', {}, 'need', {}, 'fix', {});
host = o.hostAddress;
if isempty(host), host = '(not read)'; end
r(1) = entry(meta, 'ssh', true, sprintf('%s@%s; the board sees this computer as %s', o.user, o.ip, host), '');
for k = 1:numel(rows)
    [id, ok, detail, arg] = rows{k}{:};
    pass = ok == '1';
    if strcmp(id, 'clock')
        [pass, detail] = clockCheck(detail, t0, t1);
    end
    r(end + 1) = entry(meta, id, pass, strtrim(detail), strtrim(arg)); %#ok<AGROW>
end
missing = setdiff(fieldnames(meta), {r.id});
for k = 1:numel(missing)
    r(end + 1) = entry(meta, missing{k}, false, 'no answer from the check script', ''); %#ok<AGROW>
end

fprintf('O1 board check: %s@%s (%s, kernel %s); nothing on the board was changed\n', o.user, o.ip, ...
        strtrim(info{2}), strtrim(info{1}));
for k = 1:numel(r)
    fprintf('%s  %-36s %s\n', ternary(r(k).pass, 'PASS', 'FAIL'), r(k).name, r(k).detail);
    if ~r(k).pass
        fprintf('      needed for: %s\n', r(k).need);
        fix = strsplit(r(k).fix, newline);
        fprintf('      fix: %s\n', fix{1});
        for j = 2:numel(fix)
            fprintf('           %s\n', fix{j});
        end
    end
end
nf = sum(~[r.pass]);
fprintf('%d checks: %d passed, %d failed.%s\n', numel(r), numel(r) - nf, nf, ...
        ternary(nf > 0, ' Install only the packages named; do not run apt upgrade.', ''));
if nargout == 0
    clear r
end
end

function e = entry(meta, id, pass, detail, arg)
if isfield(meta, id)
    m = meta.(id);
else
    m = struct('name', id, 'need', '', 'fix', @(~) '');
end
fix = '';
if ~pass
    fix = m.fix(arg);
end
e = struct('id', id, 'name', m.name, 'pass', logical(pass), 'detail', detail, 'need', m.need, 'fix', fix);
end

function [pass, detail] = clockCheck(detail, t0, t1)
% board time (s since 1970, read at the end of the script) against this computer's clock before and after the call
v = strsplit(strtrim(detail));
board = str2double(v{1});
sync = 'unknown'; tz = '';
if numel(v) >= 2, sync = v{2}; end
if numel(v) >= 3, tz = v{3}; end
off = 0;
if board < floor(t0) - 1
    off = board - floor(t0);
elseif board > ceil(t1) + 1
    off = board - ceil(t1);
end
pass = abs(off) <= 2;
detail = sprintf('board clock %s, %+d s against this computer; NTP synchronized: %s; time zone %s', ...
                 char(datetime(board, 'ConvertFrom', 'posixtime', 'TimeZone', 'UTC', ...
                               'Format', 'yyyy-MM-dd HH:mm:ss''Z''')), off, sync, tz);
end

function m = checks(o, ruleFile)
% name, what needs it, and the fix for each check id of private/o1_check_board.sh
u = o.user;
apt = @(pkg) @(~) sprintf('sudo apt install %s', pkg);
group = @(g) sprintf('sudo usermod -aG %s %s   (then log in again)', g, u);
overlay = @(arg) ternary(isempty(arg), ...
    'No matching overlay in /boot/overlays: check the image (ls /boot/overlays).', ...
    sprintf(['Add the overlay (here: %s) to the overlays line of /boot/uEnv.txt, then reboot:\n' ...
             'sudoedit /boot/uEnv.txt; sudo reboot'], arg));
m.ssh = s('SSH login', 'everything', @(~) '');
m.kernel_rt = s('PREEMPT_RT kernel', 'real-time timing (models also run without it, with larger lateness)', ...
    @(~) ['Use a T3 Gemstone O1 image whose kernel has PREEMPT_RT (tested: image v2026.3, kernel 6.12.24-ti, ' ...
          'CONFIG_PREEMPT_RT=y).']);
m.tool_gcc = s('gcc', 'building models on the board', apt('build-essential'));
m.tool_gxx = s('g++', 'building models on the board', apt('build-essential'));
m.tool_make = s('make', 'building models on the board', apt('build-essential'));
m.cmake = s('cmake 3.15 or newer', 'building models on the board', apt('cmake'));
m.libgpiod = s('libgpiod-dev', 'Digital Input and Digital Output blocks', apt('libgpiod-dev'));
m.libasound = s('libasound2-dev', 'audio blocks', apt('libasound2-dev'));
m.spidev = s('SPI device nodes', 'IMU, Barometer and SPI blocks', @(g) ternary(isempty(g), ...
    'Enable SPI with an overlay in /boot/uEnv.txt (files in /boot/overlays) and reboot.', group(g)));
m.imu = s('IMU (ICM-20948) on /dev/spidev0.3', 'IMU block', @(g) ternary(isempty(g), ...
    ['The tested image v2026.3 has the ICM-20948 on /dev/spidev0.3. Check the overlays line of /boot/uEnv.txt; ' ...
     'the IMU block''s Device parameter can name another node.'], group(g)));
m.i2c = s('I2C device nodes', 'I2C blocks', @(g) ternary(strcmp(g, 'nodes'), ...
    sprintf('sudo modprobe i2c-dev\necho i2c-dev | sudo tee /etc/modules-load.d/i2c-dev.conf'), group(g)));
m.can0 = s('CAN interface can0', 'CAN blocks', @(arg) ternary(isempty(arg), ...
    'No CAN overlay found in /boot/overlays.', ...
    sprintf('Add a CAN overlay (here: %s) to the overlays line of /boot/uEnv.txt, then reboot.', arg)));
m.pwm_ecap0 = s('PWM unit ECAP0 (GPIO12)', 'PWM block on GPIO12', overlay);
m.pwm_ecap1 = s('PWM unit ECAP1 (GPIO16)', 'PWM block on GPIO16 (hil_quad motors)', overlay);
m.pwm_ecap2 = s('PWM unit ECAP2 (GPIO18)', 'PWM block on GPIO18 (hil_quad motors)', overlay);
m.pwm_epwm0 = s('PWM unit EPWM0 (GPIO5, GPIO14)', 'PWM block on GPIO5 or GPIO14', overlay);
m.pwm_epwm1 = s('PWM unit EPWM1 (GPIO6, GPIO13)', 'PWM block on GPIO6 or GPIO13', overlay);
applyRule = sprintf(['sudo udevadm control --reload\n' ...
                     'sudo udevadm trigger --subsystem-match=pwm --action=add']);
m.udev_pwm = s('udev rule 61-o1-pwm.rules', 'PWM block without root', @(arg) ternary(strcmp(arg, 'trigger'), ...
    applyRule, sprintf(['In MATLAB: o.putFile(''%s'', ''/tmp/'')\nOn the board: ' ...
                        'sudo install -m 0644 /tmp/61-o1-pwm.rules /etc/udev/rules.d/\n%s'], ruleFile, applyRule)));
m.tidl_rt = s('TIDL-RT header and library', 'TIDL block', ...
    @(~) ['They come with the board image''s Edge AI packages (TI package arm-tidl; T3 meta package ' ...
          't3-gem-o1-edgeai): sudo apt install t3-gem-o1-edgeai']);
m.tidl_c7x = s('C7x firmware running', 'TIDL block', ...
    @(~) ['The image starts the C7x firmware at boot (remoteproc). See: dmesg | grep -i remoteproc; ' ...
          'ls /sys/class/remoteproc/*/firmware']);
m.rt_rights = s('real-time rights', 'SCHED_FIFO priority and locked memory', @(arg) ternary(strcmp(arg, 'setcap'), ...
    'sudo apt install libcap2-bin', ...
    sprintf(['Allow passwordless sudo (see "passwordless sudo"), or raise the limits:\n' ...
             'printf ''%s - rtprio 95\\n%s - memlock unlimited\\n'' | sudo tee /etc/security/limits.d/o1-simulink.conf' ...
             '   (then log in again)'], u, u)));
m.sudo = s('passwordless sudo', 'real-time priority (setcap), TIDL, run on boot, reboot', ...
    @(~) sprintf('sudo visudo -f /etc/sudoers.d/o1-simulink   and add the line:\n%s ALL=(ALL) NOPASSWD: ALL', u));
m.groups = s('group gpio', 'Digital Input, Digital Output and PWM blocks', @(~) group('gpio'));
m.disk = s('free space in the build folder', 'building models on the board', @(arg) ternary(strcmp(arg, 'owner'), ...
    sprintf('sudo chown -R %s: %s', u, o.buildFolder), ...
    sprintf('See what is large with: du -sh %s/*   and delete old build folders you no longer need.', ...
            o.buildFolder)));
m.clock = s('board clock', 'builds (make compares file times)', ...
    @(~) sprintf(['In MATLAB, set the board clock from this computer:\n' ...
                  'o.system(sprintf(''sudo -n date -u -s @%%d'', round(posixtime(datetime(''now'', ' ...
                  '''TimeZone'', ''UTC'')))))\nor, with internet on the board: sudo timedatectl set-ntp true']));
end

function x = s(name, need, fix)
x = struct('name', name, 'need', need, 'fix', fix);
end

function o = ternary(c, a, b)
if c, o = a; else, o = b; end
end
