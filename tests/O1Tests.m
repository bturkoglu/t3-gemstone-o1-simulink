classdef O1Tests < matlab.unittest.TestCase
    %O1TESTS  Runs the test scripts and functions of this folder under matlab.unittest (buildtool test).
    %
    %   Tag "host": no board needed; each test builds and runs in its own temporary folder.
    %   Tag "board": needs a prepared T3 Gemstone O1 over SSH. buildfile.m selects these only when the environment
    %   variable O1_BOARD is 1; O1_IP sets the board address (default 192.168.7.2).
    %
    %   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

    methods (TestClassSetup)
        function addToolbox(testCase)
            root = fileparts(fileparts(mfilename('fullpath')));
            testCase.applyFixture(matlab.unittest.fixtures.PathFixture(fullfile(root, 'toolbox')));
        end
    end

    methods (TestMethodSetup)
        function restoreFolder(testCase)
            % the scripts change to a temporary folder; return to the current one afterwards
            testCase.applyFixture(matlab.unittest.fixtures.CurrentFolderFixture(pwd));
        end
    end

    methods (Test, TestTags = {'host'})
        function offline(~)
            runScript('test_offline.m');
        end

        function mainHost(testCase)
            posixHost(testCase);
            runScript('test_main_host.m');
        end

        function extmodeHost(testCase)
            posixHost(testCase);
            runScript('test_extmode_host.m');
        end

        function multirateHost(testCase)
            posixHost(testCase);
            runScript('test_multirate_host.m');
        end

        function safeHost(testCase)
            posixHost(testCase);
            runScript('test_safe_host.m');
        end

        function udpHost(testCase)
            posixHost(testCase);
            runScript('test_udp_host.m');
        end

        function hilHost(testCase)
            posixHost(testCase);
            % needs Instrument Control Toolbox (the computer side of the example uses its UDP blocks)
            runScript('test_hil_host.m');
        end

        function peripheralsHost(testCase)
            posixHost(testCase);
            runScript('test_peripherals_host.m');
        end

        function peripheralsBoardModelOffline(~)
            % the board test's own model, simulated on the computer
            test_board_peripherals('', struct('offline', true));
        end

        function toolsOffline(testCase)
            posixHost(testCase);
            test_tools_offline();
        end

        function toolsWindows(testCase)
            % ssh.exe/scp.exe command lines through the real cmd.exe and C runtime; needs Visual Studio's C compiler
            testCase.assumeTrue(ispc, 'Windows only');
            test_tools_windows();
        end

        function toolsContainer(testCase)
            % Linux container in place of the board; prints SKIPPED without docker or the image (never pulled)
            posixHost(testCase);
            test_tools_docker();
        end

        function mediaHost(testCase)
            posixHost(testCase);
            runScript('test_media_host.m');
        end

        function pilOffline(~)
            runScript('test_pil_offline.m');
        end

        function pilHost(testCase)
            posixHost(testCase);
            runScript('test_pil_host.m');
        end

        function profilingExtmodeHost(testCase)
            posixHost(testCase);
            runScript('test_profiling_extmode_host.m');
        end

        function coderHost(testCase)
            posixHost(testCase);
            runScript('test_coder_host.m');
        end

        function coderContainer(testCase)
            % Linux container in place of the board; prints SKIPPED without docker, the image, gcc or make (never pulled)
            posixHost(testCase);
            test_coder_docker();
        end

        function boardCoderOffline(~)
            % the board test's own functions, generated for the O1 without the board
            test_board_coder('', 'Offline', true);
        end

        function videoHost(testCase)
            posixHost(testCase);
            runScript('test_video_host.m');
        end

        function mqttHost(testCase)
            posixHost(testCase);
            runScript('test_mqtt_host.m');
        end

        function mqttBoardModelOffline(~)
            % the board test's own model, simulated on the computer
            test_board_mqtt('', struct('offline', true));
        end

        function examplesHost(testCase)
            posixHost(testCase);
            runScript('test_examples_host.m');
        end

        function hilExtmodeHost(testCase)
            posixHost(testCase);
            runScript('test_hil_extmode_host.m');
        end
    end

    methods (Test, TestTags = {'board'})
        function boardBuild(~)
            test_board_build(boardIP());
        end

        function boardExtmode(~)
            test_board_extmode(boardIP());
        end

        function boardGPIO(~)
            test_board_gpio(boardIP());
        end

        function boardIMU(~)
            test_board_imu(boardIP());
        end

        function boardPWM(~)
            test_board_pwm(boardIP());
        end

        function boardTIDL(~)
            test_board_tidl(boardIP());
        end

        function boardMultirate(~)
            test_board_multirate(boardIP());
        end

        function boardPIL(~)
            test_board_pil(boardIP());
        end

        function boardCoder(~)
            % MATLAB functions deployed with o1_codegen; PWM on GPIO12 (ECAP0 overlay, udev rule)
            test_board_coder(boardIP());
        end

        function boardVideo(~)
            % camera and HDMI display on the board, no desktop session; this computer receives the stream
            test_board_video(boardIP());
        end

        function boardMQTT(~)
            % broker on this computer; the board connects to it
            test_board_mqtt(boardIP());
        end

        function boardTools(~)
            % optional reboot check: test_board_tools(ip, 'Reboot', true)
            test_board_tools(boardIP());
        end

        function boardMedia(~)
            % USB microphone and camera on the board
            test_board_media(boardIP());
        end

        function boardPeripherals(~)
            % jumper from header pin 8 to pin 10 (serial loopback)
            test_board_peripherals(boardIP());
        end
    end
end

function runScript(name)
% Run a test script in this function's workspace; its onCleanup objects fire when this function returns.
run(fullfile(fileparts(mfilename('fullpath')), name));
end

function ip = boardIP()
ip = getenv('O1_IP');   % empty: the tests use the default address
end

function posixHost(testCase)
% host test builds run the POSIX main o1_rt_main.c (fork, socketpair, clock_nanosleep) on the computer: macOS and Linux only
testCase.assumeFalse(ispc, 'host test builds need a POSIX computer (macOS or Linux)');
end
