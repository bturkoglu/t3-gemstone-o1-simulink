function test_board_build(ip)
%TEST_BOARD_BUILD  Build a small Simulink model ON the O1 over SSH and check that the executable exists there.
%   test_board_build            board at 192.168.7.2 (USB network)
%   test_board_build('a.b.c.d') other address
%   Needs key-based SSH to gemstone@<ip> and gcc, g++, cmake, make on the board. Session-only registration.
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'));
n = o1_names();
if nargin < 1 || isempty(ip), ip = n.default_ip; end
remoteDir = '/home/gemstone/o1-simulink-build';
work = tempname; mkdir(work); old = cd(work); restore = onCleanup(@() cd(old));

o1_register(false);
cleanReg = onCleanup(@() o1_unregister(false));
o1_connect(ip);
cleanConn = onCleanup(@() target.connection.close(n.board));
coder.make.configureToolchainForRemoteBuild(n.toolchain, remoteDir);

mdl = 'o1_board_smoke';
new_system(mdl); load_system(mdl);
add_block('simulink/Sources/Sine Wave', [mdl '/sine'], 'Frequency', '2*pi*5', 'SampleTime', '0.001');
add_block('simulink/Math Operations/Gain', [mdl '/gain'], 'Gain', '2');
add_block('simulink/Sinks/Out1', [mdl '/out']);
add_line(mdl, 'sine/1', 'gain/1'); add_line(mdl, 'gain/1', 'out/1');
set_param(mdl, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', '0.001', 'StopTime', '10');
o1_prepare_model(mdl);                 % board, toolchain, real-time main
t0 = tic;
slbuild(mdl);
fprintf('remote build finished in %.1f s\n', toc(t0));
close_system(mdl, 0);

[st, out] = system(sprintf(['ssh -o BatchMode=yes -o ConnectTimeout=5 %s@%s ' ...
    '"find %s -maxdepth 4 -type f -name %s -perm -u+x -exec file {} \\;"'], n.default_user, ip, remoteDir, mdl));
fprintf('executable on board:\n%s\n', out);
assert(st == 0 && contains(out, 'ELF 64-bit') && contains(out, 'aarch64'), 'no aarch64 executable found on the board');
disp('BOARD BUILD CHECK PASSED');
end
