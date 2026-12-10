function o1_prepare_model(mdl, opts)
%O1_PREPARE_MODEL  Configure a Simulink model to run in real time on the T3 Gemstone O1.
%
%   o1_prepare_model(mdl)             board build: O1 hardware board, on-board toolchain, real-time main
%   o1_prepare_model(mdl, struct('extmode', true))
%                                     the same, plus external mode (XCP on TCP/IP to the board): then
%                                     set_param(mdl, 'SimulationMode', 'external', 'SimulationCommand', 'start') builds,
%                                     starts the model on the board and connects
%   o1_prepare_model(mdl, struct('board', false))
%                                     host test build: only the main and its settings (keeps the host toolchain)
%
%   opts.multitasking = true/false sets "treat each discrete rate as a separate task" (EnableMultiTasking);
%                                     left as the model has it when not given. Multi-rate models whose slow rates
%                                     take longer than the base step need it: o1_rt_main.c then runs each slower rate
%                                     in its own lower-priority real-time thread.
%   opts.profile = true/false         "Measure task execution time" (CodeExecutionProfiling, task level only); times
%                                     come from the processor's timer (o1_timer.c, CLOCK_MONOTONIC). On the board use
%                                     it with PIL. With external mode it works in host builds of single-tasking
%                                     models only: board builds give no profiling data.
%   opts.pil = true                   PIL (processor-in-the-loop): selects the PIL connection (o1_names().
%                                     pil_connection, port 17730) instead of the external-mode one and turns external
%                                     mode off. Then sim(mdl, 'SimulationMode', 'processor-in-the-loop (pil)'), or a
%                                     Model block in PIL mode that references mdl.
%
%   Sets: ert.tlc, fixed-step, no example main (except for external mode with profiling), the hook o1_postcodegen
%   that swaps in src/o1_rt_main.c (SIL/PIL builds keep MathWorks' XIL main), the base step (O1_STEP_NS = the
%   model's fixed step, which must be the fastest rate) and, for a finite stop time without external mode, the number
%   of steps (O1_STOP_TICKS). Sample time offsets are not supported.
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
if nargin < 2, opts = struct(); end
if ~isfield(opts, 'board'), opts.board = true; end
if ~isfield(opts, 'extmode'), opts.extmode = false; end
if ~isfield(opts, 'pil'), opts.pil = false; end
if opts.pil && opts.extmode
    error('o1:prepare', 'Choose either external mode or PIL for %s.', mdl);
end
n = o1_names();
src = fullfile(fileparts(mfilename('fullpath')), 'src');
load_system(mdl);

% switching the system target file resets some settings to ERT defaults (DefaultParameterBehavior becomes Inlined,
% so parameters could no longer be tuned in external mode): keep the user's choice
if ~strcmp(get_param(mdl, 'SystemTargetFile'), 'ert.tlc')
    keep = get_param(mdl, 'DefaultParameterBehavior');
    set_param(mdl, 'SystemTargetFile', 'ert.tlc');
    set_param(mdl, 'DefaultParameterBehavior', keep);
end
set_param(mdl, 'SolverType', 'Fixed-step');
if isfield(opts, 'multitasking')
    set_param(mdl, 'EnableMultiTasking', ternary(opts.multitasking, 'on', 'off'));
end
if isfield(opts, 'profile')
    set_param(mdl, 'CodeExecutionProfiling', ternary(opts.profile, 'on', 'off'));
    if opts.profile
        set_param(mdl, 'CodeProfilingInstrumentation', 'off');   % task level only
    end
end
if opts.board
    set_param(mdl, 'HardwareBoard', n.board);
    set_param(mdl, 'Toolchain', n.toolchain);
else
    set_param(mdl, 'InstructionSetExtensions', 'None');   % default SSE2 does not exist on Apple silicon
end

if opts.extmode
    set_param(mdl, 'ExtMode', 'on');
    cs = getActiveConfigSet(mdl);
    for i = 0:15                                 % transport index of 'XCP on TCP/IP'
        try
            if strcmp(Simulink.ExtMode.Transports.getExtModeTransport(cs, i), 'XCP on TCP/IP')
                set_param(mdl, 'ExtModeTransport', i);
                break
            end
        catch
            break
        end
    end
    if opts.board
        set_param(mdl, 'HardwareConnection', ['TargetConnection-' n.connection]);
    end
end
if opts.pil
    set_param(mdl, 'ExtMode', 'off');
    if opts.board
        set_param(mdl, 'HardwareConnection', ['TargetConnection-' n.pil_connection]);
    end
end
% MathWorks' XCP profiler needs the example main to be generated (o1_postcodegen turns it into the profiling shim).
% Otherwise no example main: with it, multitasking code lacks the rate counters and dispatcher o1_rt_main.c uses.
xcpProfiling = strcmp(get_param(mdl, 'ExtMode'), 'on') && strcmp(get_param(mdl, 'CodeExecutionProfiling'), 'on');
set_param(mdl, 'GenerateSampleERTMain', ternary(xcpProfiling, 'on', 'off'));

fs = get_param(mdl, 'FixedStep');
if strcmpi(fs, 'auto')
    error('o1:step', 'Set a numeric fixed step size for %s (it is "auto").', mdl);
end
step = slResolve(fs, mdl);
step_ns = round(step * 1e9);
if step_ns < 1000
    error('o1:step', 'Step %.3g s is below 1 us.', step);
end
defs = {sprintf('O1_STEP_NS=%d', step_ns)};
stopT = slResolve(get_param(mdl, 'StopTime'), mdl);
if isfinite(stopT) && strcmp(get_param(mdl, 'ExtMode'), 'off')
    defs{end + 1} = sprintf('O1_STOP_TICKS=%d', round(stopT / step));
end

% the package's main (o1_rt_main.c) replaces MathWorks' static main through a post-code-generation hook (o1_postcodegen); older versions
% of this function put it in CustomSource, so remove it from there
srcs = strtrim(strsplit(get_param(mdl, 'CustomSource'), {newline, ' ', ';'}));
srcs = srcs(~cellfun(@isempty, srcs) & ~endsWith(srcs, 'o1_rt_main.c'));
set_param(mdl, 'CustomSource', strjoin(srcs, newline));
incs = strtrim(strsplit(get_param(mdl, 'CustomInclude'), {newline, ' ', ';'}));
incs = incs(~cellfun(@isempty, incs) & ~strcmp(incs, src));
set_param(mdl, 'CustomInclude', strjoin(incs, newline));
set_param(mdl, 'PostCodeGenCommand', 'o1_postcodegen(buildInfo)');
% External mode through the ext_mode.h interface with simulation time in base-rate ticks, not the classic ext_work.h
% interface with floating time that MathWorks says will be removed. setuplib.tlc reads both TLC options; custom mains
% must ask for integer time explicitly, and o1_rt_main.c supports it.
tlcopts = regexprep(get_param(mdl, 'TLCOptions'), '\s*-aExtModeXCP(ClassicInterface|SimulationTimeInTicks)=\d', '');
set_param(mdl, 'TLCOptions', strtrim([tlcopts ' -aExtModeXCPClassicInterface=0 -aExtModeXCPSimulationTimeInTicks=1']));
olddefs = strtrim(strsplit(get_param(mdl, 'CustomDefine'), {newline, ' ', ';'}));
olddefs = olddefs(~cellfun(@isempty, olddefs) & ~startsWith(olddefs, {'O1_STEP_NS=', 'O1_STOP_TICKS='}));
set_param(mdl, 'CustomDefine', strjoin([olddefs, defs], newline));

stopMsg = '';
if numel(defs) > 1, stopMsg = sprintf(', stops after %s steps', extractAfter(defs{2}, '=')); end
fprintf('%s prepared: step %g s (%d ns)%s%s%s%s\n', mdl, step, step_ns, stopMsg, ...
        ternary(opts.board, ', board build', ', host test build'), ternary(opts.pil, ', PIL', ''), ...
        ternary(strcmp(get_param(mdl, 'CodeExecutionProfiling'), 'on'), ', task execution time measured', ''));
end

function o = ternary(c, a, b)
if c, o = a; else, o = b; end
end
