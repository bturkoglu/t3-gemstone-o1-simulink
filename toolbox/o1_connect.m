function o1_connect(ip, user, keyfile)
%O1_CONNECT  Open the SSH connection that remote build and execution on the O1 use.
%
%   o1_connect                      192.168.7.2 (USB network), user 'gemstone', key ~/.ssh/id_ed25519
%   o1_connect(ip, user, keyfile)   other address, user or key
%   Key-based login only: no password is typed or stored. Close with target.connection.close.
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
n = o1_names();
if nargin < 1 || isempty(ip), ip = n.default_ip; end
if nargin < 2 || isempty(user), user = n.default_user; end
if nargin < 3 || isempty(keyfile)
    home = getenv('HOME');
    if isempty(home), home = getenv('USERPROFILE'); end      % Windows
    keyfile = fullfile(home, '.ssh', 'id_ed25519');
end
target.connection.open(n.board, 'SSH', 'IPAddress', ip, 'Username', user, 'IdentityFilePath', keyfile);
fprintf('SSH connection to %s@%s open for board "%s"\n', user, ip, n.board);
end
