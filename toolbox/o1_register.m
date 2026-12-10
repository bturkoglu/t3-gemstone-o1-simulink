function o1_register(persist, ip)
%O1_REGISTER  Register the T3 Gemstone O1 target objects with MATLAB.
%
%   o1_register             registers for this MATLAB session only (removed when MATLAB exits)
%   o1_register(true)       registers persistently for this user (target.add ... 'UserInstall', true);
%                           undo with o1_unregister(true)
%   o1_register(p, ip)      board address for external mode and PIL (default 192.168.7.2)
%
%   Registers the board (with its processor, profiling timer, execution tool, rtiostream TCP interface, external
%   mode and PIL protocols), the on-board toolchain and two connections: o1_names().connection (XCP external mode,
%   port 17725) and o1_names().pil_connection (PIL, port 17730).
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
if nargin < 1, persist = false; end
n = o1_names();
o1_unregister(persist);                      % replace an older registration of the same objects
objs = o1_target_definition();
if nargin >= 2 && ~isempty(ip)
    objs.connection.CommunicationChannel.IPAddress = ip;
    objs.pil_connection.CommunicationChannel.IPAddress = ip;
end
all = [objs.board, objs.toolchain, objs.connection, objs.pil_connection];
if persist
    target.add(all, 'UserInstall', true, 'SuppressOutput', true);
else
    target.add(all, 'SuppressOutput', true);
end
fprintf('registered "%s" and toolchain "%s"%s\n', n.board, n.toolchain, ...
        ternary(persist, ' (persistent)', ' (this session only)'));
end

function o = ternary(c, a, b)
if c, o = a; else, o = b; end
end
