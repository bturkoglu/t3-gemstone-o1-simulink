function o1_unregister(persist) %#ok<INUSD>
%O1_UNREGISTER  Remove the T3 Gemstone O1 connections, toolchain and board registered by o1_register.
%   The board is removed with its associations (processor, profiling timer, execution tool, protocols).
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
if nargin < 1, persist = false; end %#ok<NASGU> target.remove finds both kinds by name
n = o1_names();
for name = {n.connection, n.pil_connection}
    c = target.get('TargetConnection', 'Name', name{1});
    if ~isempty(c), target.remove(c, 'IncludeAssociations', true, 'SuppressOutput', true); end  % with its channel
end
tc = target.get('Toolchain', 'Name', n.toolchain);
if ~isempty(tc), target.remove(tc, 'SuppressOutput', true); end
b = target.get('Board', 'Name', n.board);
if ~isempty(b), target.remove(b, 'IncludeAssociations', true, 'SuppressOutput', true); end
end
