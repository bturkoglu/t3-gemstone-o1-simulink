function addDriver(buildInfo, context, sources, sysLibs)
%o1.internal.addDriver  Add a block's C driver (toolbox/src) to the build; used by the blocks' updateBuildInfo.
%   sysLibs (e.g. {'gpiod'}) are linked only when the code is built for the O1 board (Simulink: the model's hardware
%   board; MATLAB Coder: cfg.Hardware = coder.hardware('T3 Gemstone O1'), as o1_codegen sets it), so host test builds
%   with these blocks still link (the drivers have stubs for non-Linux hosts).
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
if ~context.isCodeGenTarget('rtw')
    return
end
src = fullfile(fileparts(fileparts(fileparts(mfilename('fullpath')))), 'src');
buildInfo.addIncludePaths(src, 'O1');
for k = 1:numel(sources)
    buildInfo.addSourceFiles(sources{k}, src, 'O1');
end
if nargin >= 4 && ~isempty(sysLibs) && strcmp(boardName(context), o1_names().board)
    buildInfo.addSysLibs(sysLibs, repmat({''}, size(sysLibs)), 'O1');
end
end

function name = boardName(context)
% the hardware board the code is built for, '' when none
name = '';
try
    name = context.getConfigProp('HardwareBoard');          % Simulink; [] in MATLAB Coder
catch
end
if isempty(name)
    try
        hw = context.getConfigProp('Hardware');             % MATLAB Coder: coder.hardware object or []
        if ~isempty(hw)
            name = hw.Name;
        end
    catch
    end
end
name = char(name);
end
