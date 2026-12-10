function out = o1_codegen(fn, args, opts)
%O1_CODEGEN  Build a MATLAB function into a program for the T3 Gemstone O1 with MATLAB Coder.
%
%   exe = o1_codegen(fn)            generates C code for the MATLAB function fn on this computer, copies it to the
%                                   board over SSH and builds it there with make and gcc. Returns the program's
%                                   path on the board. The program calls fn once and ends, as MathWorks' deploy for
%                                   Raspberry Pi does.
%   exe = o1_codegen(fn, args)      args: one coder.Constant per input of fn. The values are fixed when the code is
%                                   generated, because a program started on the board has no caller to pass inputs.
%   ... = o1_codegen(..., Name=Value)
%     Period   call fn every Period seconds until the program is stopped (default []: call it once). The calls
%              are the steps of the package's real-time main, src/o1_rt_main.c: absolute CLOCK_MONOTONIC wake-ups,
%              SCHED_FIFO 80 when the program may use it, overrun counts and a summary at exit. Persistent
%              variables, such as System objects, keep their state from call to call.
%     Steps    with Period: end after this many calls (default Inf)
%     Build    'board' (default); 'host': build for this computer with its make and C compiler (test builds; the
%              drivers are stubs off Linux), returns the local program; 'none': only write the source folder with
%              its Makefile, returns the folder
%     Board    o1board object to build with (default o1board(), i.e. gemstone@192.168.7.2)
%     Config   coder.config('exe') object with your own MATLAB Coder settings (C only); it is copied, not
%              changed. Default coder.config('exe', 'ecoder', false).
%     Folder   local work folder (default codegen/o1/<fn> in the current folder): gen/ holds MATLAB Coder's output,
%              src/ the folder that is copied to the board
%
%   fn returns nothing; give the program its data through System objects (o1.IMU, o1.UDPReceive, ...) or constant
%   inputs. The program on the board is <BuildFolder of the o1board>/mlcoder/<fn>/<fn>. Run it with o1board:
%   runModel(o, fn) starts it in the background (output in its log: getLog(o, fn); stop: stopModel(o, fn); start
%   at boot: addRunOnBoot(o, fn)); out = system(o, exe) runs a function that ends in the foreground and returns
%   what it printed.
%
%   The code is generated for the board registered by o1_register (registered for this session if it is not).
%   The board needs gcc and make (sudo apt install build-essential), not CMake.
%
%   Example
%     o = o1board;
%     o1_codegen('imu_to_udp', {coder.Constant(o.hostAddress)}, 'Period', 0.001, 'Board', o);
%     runModel(o, 'imu_to_udp');  ...  stopModel(o, 'imu_to_udp');
%
%   See also o1board, o1_register, codegen.
%
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
arguments
    fn {mustBeTextScalar}
    args cell = {}
    opts.Period double = []
    opts.Steps double = []
    opts.Build {mustBeMember(opts.Build, {'board', 'host', 'none'})} = 'board'
    opts.Board = []
    opts.Config = []
    opts.Folder {mustBeTextScalar} = ''
end
fn = char(fn);
build = char(opts.Build);
[stepNs, stopTicks] = checkArguments(fn, args, opts);
n = o1_names();
tbx = fileparts(mfilename('fullpath'));
work = char(opts.Folder);
if isempty(work)
    work = fullfile(pwd, 'codegen', 'o1', fn);
end
gen = fullfile(work, 'gen');
src = fullfile(work, 'src');

% Connect first, so that an unreachable board stops the call before the code generation
o = opts.Board;
if strcmp(build, 'board') && isempty(o)
    o = o1board();
elseif strcmp(build, 'board') && ~isa(o, 'o1board')
    error('o1:codegen:board', '''Board'' must be an o1board object.');
end

% MATLAB Coder only generates the code: MATLAB's own build would compile with this computer's compiler, and its
% on-board toolchain needs an open SSH link even to generate code
if isempty(opts.Config)
    cfg = coder.config('exe', 'ecoder', false);
elseif isa(opts.Config, 'coder.CodeConfig') || isa(opts.Config, 'coder.EmbeddedCodeConfig')
    cfg = copy(opts.Config);
else
    error('o1:codegen:config', '''Config'' must be a coder.config(''exe'') object.');
end
if ~strcmp(cfg.TargetLang, 'C')
    error('o1:codegen:language', 'o1_codegen generates C code; set TargetLang = ''C''.');
end
cfg.OutputType = 'EXE';
cfg.GenCodeOnly = true;
cfg.GenerateExampleMain = 'DoNotGenerate';
if strcmp(build, 'host')
    cfg.Hardware = coder.hardware('MATLAB Host Computer');
else
    if ~any(strcmp(coder.hardware(), n.board))
        o1_register(false);
    end
    % the board selects the AM67A device (64-bit long and pointer) and lets the drivers add their board libraries
    cfg.Hardware = coder.hardware(n.board);
end

removeFolder(gen);
removeFolder(src);
mkdir(src);
t0 = tic;
codegenArgs = {'-config', cfg, fn, '-d', gen};
if ~isempty(args)
    codegenArgs = [codegenArgs, {'-args', args}];
end
codegen(codegenArgs{:});

% Every file the code needs (generated code, drivers from toolbox/src, headers) in one flat folder
bi = loadBuildInfo(gen);
zipFile = fullfile(work, [fn '_src.zip']);
packNGo(bi, 'packType', 'flat', 'fileName', zipFile);
files = unzip(zipFile, src);
delete(zipFile);
[~, names, ext] = fileparts(files);
keep = ismember(ext, {'.c', '.h'});
cellfun(@delete, files(~keep));
sources = sort(strcat(names(strcmp(ext, '.c')), '.c'));
copyfile(fullfile(tbx, 'src', 'o1_rt_main.c'), src);
writeText(fullfile(src, 'o1_coder_main.c'), mainSource(fn, stepNs, stopTicks, ...
          any(strcmp(sources, 'o1_safe.c')), any(strcmp(sources, 'o1_tidl.c'))));
sources{end + 1} = 'o1_coder_main.c';
writeText(fullfile(src, 'Makefile'), makefile(fn, sources, bi.getDefines(), bi.getSysLibInfo()));
fprintf('%s: code generated for %s in %.1f s (%d C files)\n', fn, ...
        ternary(strcmp(build, 'host'), 'this computer', n.board), toc(t0), numel(sources));

switch build
    case 'none'
        out = src;
        fprintf('  source folder with Makefile: %s\n', src);
    case 'host'
        t1 = tic;
        [st, msg] = system(sprintf('make -C "%s" -j4 2>&1', src));
        if st ~= 0
            error('o1:codegen:make', 'make failed in %s:\n%s', src, msg);
        end
        out = fullfile(src, fn);
        fprintf('  built on this computer in %.1f s: %s\n', toc(t1), out);
    case 'board'
        t1 = tic;
        parent = [o.buildFolder '/mlcoder'];
        remote = [parent '/' fn];
        system(o, sprintf('rm -rf ''%s'' && mkdir -p ''%s''', remote, parent));
        putFile(o, src, remote);              % remote does not exist yet, so scp names the copy after it
        system(o, sprintf('make -C ''%s'' -j4 2>&1', remote));
        out = [remote '/' fn];
        fprintf('  built on %s@%s in %.1f s: %s\n', o.user, o.ip, toc(t1), out);
end
end

function [stepNs, stopTicks] = checkArguments(fn, args, opts)
% the step and stop count of the main; stopTicks Inf = until stopped
if ~isvarname(fn) || ~any(exist(fn, 'file') == [2 6])     % a MATLAB file or P-code on the path
    error('o1:codegen:function', 'No MATLAB function %s on the path.', fn);
end
if nargout(fn) ~= 0
    error('o1:codegen:outputs', ['%s returns outputs, and a program on the board has no caller to take them. ' ...
           'Remove them, or deploy a function without outputs that calls %s.'], fn, fn);
end
if ~all(cellfun(@(a) isa(a, 'coder.Constant'), args))
    error('o1:codegen:args', ['Give each input of %s as coder.Constant(value): a program on the board has no ' ...
           'caller to pass inputs, so their values are fixed when the code is generated.'], fn);
end
if isempty(opts.Period)
    if ~isempty(opts.Steps)
        error('o1:codegen:steps', '''Steps'' needs ''Period''.');
    end
    stepNs = 1e6;                 % the single call starts 1 ms after the program
    stopTicks = 1;
    return
end
p = opts.Period;
if ~isscalar(p) || ~isfinite(p) || p <= 0 || round(p * 1e9) < 1000
    error('o1:codegen:period', '''Period'' must be a number of seconds, at least 1e-6.');
end
stepNs = round(p * 1e9);
stopTicks = Inf;
if ~isempty(opts.Steps)
    s = opts.Steps;
    if ~isscalar(s) || s < 1 || (isfinite(s) && s ~= round(s))
        error('o1:codegen:steps', '''Steps'' must be a positive whole number or Inf.');
    end
    stopTicks = s;
end
end

function txt = mainSource(fn, stepNs, stopTicks, hasSafe, needsRoot)
% o1_coder_main.c: the package's main with the MATLAB function as its step. o1_rt_main.c builds the entry-point
% names from MODEL by token pasting; MATLAB Coder writes fn_initialize and fn_terminate, and fn_step is mapped
% to fn itself (the same technique as o1_rt_main_prof.c in o1_postcodegen.m).
defs = sprintf(['#define O1_STEP_NS %d\n#define O1_FIRST_STEP_IS_SETUP /* persistent objects open their ' ...
                'devices in the first call */\n'], stepNs);
if isfinite(stopTicks)
    defs = [defs sprintf('#define O1_STOP_TICKS %d\n', stopTicks)];
end
if hasSafe
    defs = [defs sprintf('#define O1_HAS_SAFE /* PWM or digital output: start the safe-stop guardian first */\n')];
end
if needsRoot
    defs = [defs sprintf('#define O1_NEEDS_ROOT /* TIDL: the main restarts itself through sudo -n */\n')];
end
if isfinite(stopTicks) && stopTicks == 1
    what = 'once';
elseif isfinite(stopTicks)
    what = sprintf('every %g s, %d times', stepNs * 1e-9, stopTicks);
else
    what = sprintf('every %g s until stopped', stepNs * 1e-9);
end
txt = sprintf(['/*\n * o1_coder_main.c - written by o1_codegen: the program calls the MATLAB function %s %s.\n *\n' ...
    ' * It is the real-time main of the o1-simulink package (o1_rt_main.c, included unchanged) with the function\n' ...
    ' * as its step: %s_initialize, one call of %s per step, %s_terminate at the end. o1_rt_main.c names\n' ...
    ' * the entry points MODEL_initialize, MODEL_step and MODEL_terminate (MODEL = %s, set by MATLAB Coder);\n' ...
    ' * %s_step is mapped to %s itself.\n */\n' ...
    '#if defined(__linux__)\n#define _GNU_SOURCE /* before any system header, as o1_rt_main.c needs it */\n#endif\n' ...
    '#ifndef MODEL\n#define MODEL %s\n#endif\n%s' ...
    '#include "%s.h"\n#include "%s_initialize.h"\n#include "%s_terminate.h"\n\n' ...
    '#define %s_step %s\n#include "o1_rt_main.c"\n'], ...
    fn, what, fn, fn, fn, fn, fn, fn, fn, defs, fn, fn, fn, fn, fn);
end

function txt = makefile(fn, sources, defines, sysLibs)
libs = unique([strcat('-l', sysLibs(:)'), {'-lm', '-lpthread'}], 'stable');
txt = sprintf(['# Makefile - written by o1_codegen: the MATLAB function %s as a program for the T3 Gemstone O1.\n' ...
    '# Build with "make" (GNU make and a C compiler; on the board: sudo apt install build-essential).\n\n' ...
    'TARGET = %s\nSRCS = %s\nDEFINES = %s\nLDLIBS = %s\nCFLAGS ?= -O2\nOBJS = $(SRCS:.c=.o)\n\n' ...
    '$(TARGET): $(OBJS)\n\t$(CC) $(LDFLAGS) -o $@ $(OBJS) $(LDLIBS)\n\n' ...
    '%%.o: %%.c\n\t$(CC) $(CFLAGS) $(DEFINES) -I. -MMD -MP -c -o $@ $<\n\n' ...
    'clean:\n\trm -f $(TARGET) $(OBJS) $(OBJS:.o=.d)\n\n' ...
    '-include $(OBJS:.o=.d)\n.PHONY: clean\n'], ...
    fn, fn, strjoin(sources, ' \\\n  '), strjoin(defines, ' '), strjoin(libs, ' '));
end

function removeFolder(f)
if isfolder(f)
    rmdir(f, 's');
end
end

function writeText(file, txt)
fid = fopen(file, 'w');
if fid < 0
    error('o1:codegen:write', 'Cannot write %s.', file);
end
fprintf(fid, '%s', txt);
fclose(fid);
end

function o = ternary(c, a, b)
if c, o = a; else, o = b; end
end
