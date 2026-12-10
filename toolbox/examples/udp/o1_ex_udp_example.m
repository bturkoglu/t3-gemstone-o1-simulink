%[text] # Stream the IMU to the computer over UDP
%[text] The model runs on the board without external mode and sends one UDP datagram every 5 ms: seven single-precision values [t; acceleration (3); angular rate (3)], little-endian, to 192.168.7.1 port 25010 (the computer on the USB network). Here MATLAB receives them with udpport and plots 10 s.
%[text] If the computer has another address on the board's network, change the Remote address of the UDP Send block.
%[text] ## Build and start on the board
o1_register
o1_connect
n = o1_names;
coder.make.configureToolchainForRemoteBuild(n.toolchain, '/home/gemstone/o1-simulink-build');
mdl = 'o1_ex_udp';
load_system(mdl);
set_param(mdl, 'StopTime', '20');
o1_prepare_model(mdl);
slbuild(mdl);
%[text] Start the program on the board (it stops by itself after the 20 s stop time):
b = o1board;
runModel(b, mdl);
%%
%[text] ## Receive and plot
u = udpport('datagram', 'LocalPort', 25010, 'Timeout', 1);
X = zeros(0, 7, 'single');
t0 = tic;
while toc(t0) < 10
    if u.NumDatagramsAvailable > 0
        d = read(u, u.NumDatagramsAvailable, 'single');
        X = [X; vertcat(d.Data)]; %#ok<AGROW>
    end
    pause(0.05);
end
clear u
tiledlayout(2, 1);
nexttile; plot(X(:, 1), X(:, 2:4)); ylabel('acceleration (m/s^2)'); grid on;
nexttile; plot(X(:, 1), X(:, 5:7)); ylabel('angular rate (rad/s)'); xlabel('board time (s)'); grid on;
fprintf('%d datagrams, %.1f per second\n', size(X, 1), size(X, 1) / (X(end, 1) - X(1, 1)));

%[text] Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
%[appendix]{"version":"1.0"}
%---
%[metadata:view]
%   data: {"layout":"inline"}
%---
