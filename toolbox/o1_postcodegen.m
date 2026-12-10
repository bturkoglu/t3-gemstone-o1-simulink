function o1_postcodegen(buildInfo)
%O1_POSTCODEGEN  Post-code-generation hook (model parameter PostCodeGenCommand = 'o1_postcodegen(buildInfo)').
%
%   Replaces MathWorks' static main (rt_main.c, which steps the model without a timer) with src/o1_rt_main.c and
%   tells the build that the target provides main(). Set by o1_prepare_model.
%
%   SIL/PIL builds bring their own main (the XIL application) and referenced-model builds need none: the hook then
%   changes nothing.
%
%   External mode with "Measure task execution time" (CodeExecutionProfiling on): MathWorks' XCP profiler adds its
%   probes by editing the task calls in the generated example main ert_main.c (so it needs GenerateSampleERTMain on).
%   The hook then writes ert_main.c as a small shim, o1_prof_initialize/_step/_terminate, whose calls of the model
%   entry points the profiler wraps, and builds o1_rt_main.c through o1_rt_main_prof.c, which routes the main's calls
%   of the entry points to the shim. o1_rt_main.c itself is not changed. Single-tasking models only (a multi-rate
%   model may run single-tasking); a multitasking model stops the build with an error.
%
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
mdl = buildInfo.ModelName;
if ~strcmp(get_param(mdl, 'ModelReferenceTargetType'), 'NONE') || ...
        any(strcmpi(get_param(mdl, 'SimulationMode'), {'processor-in-the-loop (pil)', 'software-in-the-loop (sil)'}))
    return
end
src = fullfile(fileparts(mfilename('fullpath')), 'src');
names = buildInfo.getSourceFiles(false, false);
full = buildInfo.getSourceFiles(true, true);
mdlSrc = full(endsWith(full, [filesep mdl '.c']));
profile = strcmp(get_param(mdl, 'ExtMode'), 'on') && strcmp(get_param(mdl, 'CodeExecutionProfiling'), 'on') && ...
          any(strcmp(names, 'ert_main.c')) && ~isempty(mdlSrc);
mainNames = {'rt_main.c', 'rt_main.cpp', 'rt_malloc_main.c', 'rt_cppclass_main.cpp', 'ert_main.c', 'ert_main.cpp'};
if profile
    mainNames = setdiff(mainNames, {'ert_main.c'});       % ert_main.c stays: it becomes the profiling shim
end
mains = names(ismember(names, mainNames));
if ~isempty(mains)
    buildInfo.removeSourceFiles(mains);
end
buildInfo.Settings.TargetProvidesMain = true;
buildInfo.addIncludePaths(src, 'O1');

% With XCP external mode, the ext_mode.h API (extmodeInit, extmodeEvent, ...) lives in xcp_ext_mode.c, which the
% build adds only together with MathWorks' own mains (seen in R2026b): add it back, referenced from MATLAB.
if any(strcmp(names, 'xcp_ext_common.c')) && ~any(strcmp(names, 'xcp_ext_mode.c'))
    buildInfo.addSourceFiles('xcp_ext_mode.c', ...
        fullfile('$(MATLAB_ROOT)', 'toolbox', 'coder', 'xcp', 'src', 'target', 'ext_mode', 'src'), 'O1');
end

% Blocks with outputs (PWM, GPIO) bring o1_safe.c: the main starts its guardian process first
if any(strcmp(names, 'o1_safe.c'))
    buildInfo.addDefines('O1_HAS_SAFE', 'O1');
end

% Blocks whose drivers need root (TIDL: /dev/mem and the DMA heaps): the main restarts itself through sudo -n
if any(strcmp(names, 'o1_tidl.c'))
    buildInfo.addDefines('O1_NEEDS_ROOT', 'O1');
end

% Single-tasking models with combined output/update call extmodeEvent inside the step function (ext_mode.h); then
% o1_rt_main.c must not call it a second time (two samples per step filled the XCP pool: EXTMODE_NO_MEMORY on the O1).
if ~isempty(mdlSrc) && isfile(mdlSrc{1}) && contains(fileread(mdlSrc{1}), 'extmodeEvent(')
    buildInfo.addDefines('O1_MODEL_CALLS_EXTMODE_EVENT', 'O1');
end

% Multitasking models: Embedded Coder declares one MODEL_stepN(void) per rate; the main runs one thread per slower rate
ntasks = 1;
if ~isempty(mdlSrc)
    hdr = fullfile(fileparts(mdlSrc{1}), [mdl '.h']);
    if isfile(hdr)
        ntasks = max(1, numel(regexp(fileread(hdr), ['extern void ' mdl '_step\d+\(void\)'], 'match')));
        if ntasks > 1
            buildInfo.addDefines(sprintf('O1_NUM_TASKS=%d', ntasks), 'O1');
        end
    end
end

if profile
    if ntasks > 1
        % with the example main generated, multitasking code has no rate counters and no dispatcher for o1_rt_main.c
        error('o1:profiling', ['Task execution-time profiling in external mode works for single-tasking models ' ...
              'only. Turn off "Treat each discrete rate as a separate task" for %s, or measure in PIL.'], mdl);
    end
    writeProfilingShim(fileparts(mdlSrc{1}), mdl);
    buildInfo.addSourceFiles('o1_rt_main_prof.c', fileparts(mdlSrc{1}), 'O1');
    % o1_rt_main_prof.c includes o1_rt_main.c: list it, so that remote builds copy it to the board
    buildInfo.addIncludeFiles('o1_rt_main.c', src, 'O1');
else
    buildInfo.addSourceFiles('o1_rt_main.c', src, 'O1');
end
end

function writeProfilingShim(folder, mdl)
% ert_main.c: one call of each entry point, in the form the XCP profiler looks for ("  MODEL_step();"), after
% #include "ext_mode.h" (the profiler inserts its header before that line)
shim = sprintf(['/* ert_main.c - written by o1_postcodegen: entry points of %s for execution-time\n' ...
                ' * profiling in external mode. The XCP profiler adds its probes around the calls below;\n' ...
                ' * o1_rt_main.c (built through o1_rt_main_prof.c) calls these functions instead of the model\n' ...
                ' * entry points. */\n' ...
                '#include "%s.h"\n#include "ext_mode.h"\n\n' ...
                'void o1_prof_initialize(void)\n{\n  %s_initialize();\n}\n\n' ...
                'void o1_prof_step(void)\n{\n  %s_step();\n}\n\n' ...
                'void o1_prof_terminate(void)\n{\n  %s_terminate();\n}\n'], mdl, mdl, mdl, mdl, mdl);
wrapper = sprintf(['/* o1_rt_main_prof.c - written by o1_postcodegen: o1_rt_main.c with the entry points of\n' ...
                   ' * %s routed through the profiling shim in ert_main.c (the main builds the names by\n' ...
                   ' * token pasting, and the pasted names are replaced by these macros). */\n' ...
                   '#define %s_initialize o1_prof_initialize\n#define %s_step o1_prof_step\n' ...
                   '#define %s_terminate o1_prof_terminate\n#include "o1_rt_main.c"\n'], mdl, mdl, mdl, mdl);
writeText(fullfile(folder, 'ert_main.c'), shim);
writeText(fullfile(folder, 'o1_rt_main_prof.c'), wrapper);
end

function writeText(file, txt)
fid = fopen(file, 'w');
if fid < 0
    error('o1:postcodegen', 'Cannot write %s.', file);
end
fprintf(fid, '%s', txt);
fclose(fid);
end
