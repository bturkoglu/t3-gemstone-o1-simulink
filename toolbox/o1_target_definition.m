function objs = o1_target_definition(variant, opts)
%O1_TARGET_DEFINITION  Target Framework objects for the T3 Gemstone O1 (TI AM67A, 4x Cortex-A53, Ubuntu).
%
%   objs = o1_target_definition() returns the board, its processor and a toolchain that runs gcc and CMake ON THE
%   BOARD over SSH, so the host (Mac, Windows or Linux) needs no cross-compiler. Register them with
%   o1_register; open the SSH link with o1_connect.
%
%   Fields of objs: board, processor, toolchain, connection (XCP external mode, port 17725), pil_connection (PIL,
%   port o1_names().pil_port = 17730), timer (code execution profiling), pil_protocol.
%
%   objs = o1_target_definition('host', opts) is a TEST-ONLY variant that runs on this computer: the same processor
%   description, profiling timer, rtiostream TCP interface, PIL protocol, PIL main arguments and start-command logic,
%   but the execution tool starts the program locally (no sudo), both connections use localhost (opts.pilPort,
%   default '17741'; opts.xcpPort, default '17742') and there is no toolchain (the host's own compiler builds).
%   opts.traceFile (no spaces) makes the start command first append the command it runs to that file. Names end in
%   " (host test)". tests/test_pil_host.m and tests/test_profiling_extmode_host.m use it.
%
%   Built from objects that ship with MATLAB R2026b (checked in R2026b Update 3):
%     language implementation  'ARM Compatible-ARM 64-bit (LP64)'
%     toolchain template       'GNU gcc/g++ | CMake/gmake (aarch64 Linux)'  (its CMake toolchain file is cleared:
%                              the board builds natively with its own gcc)
%     execution tool           target.HostProcessExecutionTool over SSH
%     rtiostream               $(MATLAB_ROOT)/toolbox/coder/rtiostream/src/rtiostreamtcpip/rtiostream_tcpip.c
%   Remote build needs R2024a or later; running on the board needs R2025a or later.
%
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
if nargin < 1 || isempty(variant), variant = 'board'; end
if nargin < 2, opts = struct(); end
variant = validatestring(variant, {'board', 'host'});
host = strcmp(variant, 'host');
n = o1_names();
if host
    suffix = ' (host test)';
    ip = 'localhost';
    pilPort = getOpt(opts, 'pilPort', '17741');
    xcpPort = getOpt(opts, 'xcpPort', '17742');
else
    suffix = '';
    ip = n.default_ip;
    pilPort = n.pil_port;
    xcpPort = '17725';
end
boardName = [n.board suffix];
src = fullfile(fileparts(mfilename('fullpath')), 'src');

proc = target.create('Processor', ...
    'Name', ['AM67A Cortex-A53' suffix], ...
    'Manufacturer', 'Texas Instruments');
proc.LanguageImplementations = target.get('LanguageImplementation', 'ARM Compatible-ARM 64-bit (LP64)');
proc.NumberOfCores = 4;

% Code execution profiling ("Measure task execution time", PIL and XCP external mode): CLOCK_MONOTONIC in ns.
% The source is referenced from this toolbox (absolute path at registration time; register again after moving it).
timer = target.create('Timer', 'Name', [boardName ' CLOCK_MONOTONIC'], ...
    'FunctionName', 'o1_timer_ns', 'FunctionReturnType', 'uint64', ...
    'IncludeFiles', {'o1_timer.h'}, 'SourceFiles', {fullfile(src, 'o1_timer.c')}, 'IncludePaths', {src});
timer.Frequency = 1e9;
proc.Timers = timer;

board = target.create('Board', ...
    'Name', boardName, ...
    'Manufacturer', 'T3 Foundation');
board.Processors = proc;

% PIL application arguments for MathWorks' rtiostream TCP server (the same as MathWorks' "POSIX-based RtIOStream
% Main"): blocking receive, port of the selected connection. The Target Framework appends them to the start command.
pilMain = target.create('MainFunction', 'Name', [boardName ' PIL main'], ...
    'Arguments', {'-blocking', '1', '-port', '$(CONNECTION.CommunicationChannel.Port)'});
board.MainFunctions = pilMain;

% Running the built application. One execution tool serves external mode, standalone runs and PIL, and $(EXE) and
% $(CONNECTION...) are filled in by MATLAB before the command runs, so the shell sees no variables of its own (the
% command works whatever quoting the SSH layer uses):
%  - a PIL application (built in <model>_ert_rtw/pil or slprj/ert/<model>/pil, so its path holds /pil/) gets the
%    PIL arguments;
%  - any other program gets -port of the selected connection (XCP external mode; ignored without external mode).
%    On the board the start command first tries `sudo -n setcap` to give this one executable CAP_SYS_NICE and
%    CAP_IPC_LOCK for SCHED_FIFO (no password prompt; if sudo would ask for one, the step is skipped and the model
%    runs with normal priority, which o1_rt_main reports).
% Output goes to <executable>.log: the SSH session that started the program does not stay open, and writing to it
% ended the program. `exec` keeps the PID, so stopping from Simulink stops the program. The trailing "o1" becomes
% the shell's $0; the arguments that the framework appends become $1... and are not used (the script passes its own).
% The script holds no quotes, backslashes or $ of its own, so it reaches sh unchanged through the SSH layer.
pilCmd = "$(EXE) " + strjoin(pilMain.Arguments, ' ');
runCmd = "$(EXE) -port $(CONNECTION.CommunicationChannel.Port)";
redirect = " > $(EXE).log 2>&1 < /dev/null";
trace = @(kind, cmd) "";
if host && isfield(opts, 'traceFile') && ~isempty(opts.traceFile)
    trace = @(kind, cmd) "echo " + kind + " " + cmd + " >> " + string(opts.traceFile) + "; ";
end
script = "case $(EXE) in */pil/*) " + trace("pil", pilCmd) + "exec " + pilCmd + redirect + ";; esac; ";
if ~host
    script = script + "sudo -n /usr/sbin/setcap cap_sys_nice,cap_ipc_lock=ep $(EXE) 2>/dev/null; ";
end
script = script + trace("run", runCmd) + "exec " + runCmd + redirect;
x = target.create('HostProcessExecutionTool', 'Name', [boardName ' SSH run']);
if host
    x.Name = [boardName ' run'];
end
x.StartCommand.String = 'sh';
x.StartCommand.Arguments = ["-c", script, "o1"];
if ~host
    x.RunsOn = target.ExecutionContext.SSH;
end
board.Tools.ExecutionTools = x;

% TCP/IP link for external mode and PIL: MathWorks' rtiostream over TCP, referenced from $(MATLAB_ROOT)
% (never copied into this repository; see docs/design-notes.md, Licenses)
api = target.create('APIImplementation', 'Name', [boardName ' rtiostream TCP'], ...
    'API', target.get('API', 'rtiostream'), ...
    'BuildDependencies', target.create('BuildDependencies', 'SourceFiles', ...
        {fullfile('$(MATLAB_ROOT)', 'toolbox', 'coder', 'rtiostream', 'src', 'rtiostreamtcpip', 'rtiostream_tcpip.c')}));
board.CommunicationInterfaces = target.create('CommunicationInterface', 'Name', [boardName ' TCP'], ...
    'Channel', 'TCPChannel', 'APIImplementations', api);

% External mode (live monitoring and tuning) over XCP on TCP/IP; default XCP platform layer (Linux via pthreads)
xcp = target.create('XCP', 'Name', [boardName ' XCP'], ...
    'XCPTransport', target.create('XCPTCPIPTransport', 'Name', [boardName ' XCP TCP']));
extMode = target.create('ExternalMode', 'Name', [boardName ' external mode'], ...
    'Connectivities', target.create('XCPExternalModeConnectivity', 'Name', [boardName ' XCP connectivity'], 'XCP', xcp));
% PIL message buffers as in MathWorks' host SIL target; 30 s to open the link (start over SSH included)
pil = target.create('PILProtocol', 'Name', [boardName ' PIL protocol'], ...
    'SendBufferSize', 50000, 'ReceiveBufferSize', 50000, 'OpenTimeout', 30);
board.CommunicationProtocolStacks = [extMode, pil];

% Toolchain: the shipped aarch64 Linux CMake/gmake toolchain, run on the board through SSH
tc = target.Toolchain.empty;
if ~host
    tc = target.create('Toolchain', 'Copy', 'GNU gcc/g++ | CMake/gmake (aarch64 Linux)');
    tc.Name = n.toolchain;
    tc.RunsOn = target.ExecutionContext.SSH;
    % The template's toolchain file lives under the host's MATLAB root and is not sent to the board (remote CMake
    % failed with "Could not find toolchain file ../../MATLAB_R2026b.app/..."). The board builds natively, so CMake's
    % own detection of gcc/g++/make is enough.
    tc.Builder.ToolchainFile = '';
    tc.HostOperatingSystemSupport.Linux = true;
    tc.HostOperatingSystemSupport.Mac = true;
    tc.HostOperatingSystemSupport.Windows = true;
    tc.SupportedHardware = target.create('HardwareComponentSupport', 'Component', board);
end

% Where Simulink connects: external mode (XCP server in the model program) and PIL (rtiostream server in the PIL
% application). The model setting HardwareConnection picks one ('TargetConnection-<name>').
conn = target.create('TargetConnection', 'Name', [n.connection suffix], 'Target', board, ...
    'CommunicationType', 'TCPChannel', 'IPAddress', ip, 'Port', xcpPort);
pilConn = target.create('TargetConnection', 'Name', [n.pil_connection suffix], 'Target', board, ...
    'CommunicationType', 'TCPChannel', 'IPAddress', ip, 'Port', pilPort);

objs = struct('board', board, 'processor', proc, 'toolchain', tc, 'connection', conn, ...
              'pil_connection', pilConn, 'timer', timer, 'pil_protocol', pil);
end

function v = getOpt(opts, name, default)
v = default;
if isfield(opts, name) && ~isempty(opts.(name))
    v = char(string(opts.(name)));
end
end
