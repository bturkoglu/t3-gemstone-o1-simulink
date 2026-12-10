function n = o1_names()
%O1_NAMES  Names shared by the O1 target definition, registration and tests.
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
n.board = 'T3 Gemstone O1';
n.toolchain = 'GNU gcc/g++ | CMake/gmake (T3 Gemstone O1, on-board over SSH)';
n.connection = 'T3 Gemstone O1 XCP';  % model setting: HardwareConnection = 'TargetConnection-T3 Gemstone O1 XCP'
n.default_ip = '192.168.7.2';        % USB network gadget address of the board
n.default_user = 'gemstone';
n.pil_connection = 'T3 Gemstone O1 PIL';  % PIL: HardwareConnection = 'TargetConnection-T3 Gemstone O1 PIL'
n.pil_port = '17730';                % TCP port of the PIL application on the board (XCP external mode uses 17725)
end
