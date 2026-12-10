%[text] # Drive an ESC with PWM
%[text] The model sends a 400 Hz PWM signal with 1000-2000 us pulses to header pin 32 (GPIO12), the usual input of a multirotor ESC. Throttle (%) and Arm (0 or 1) are constants you change while the model runs. The throttle is limited to 65 %, rises at most 50 % per second, falls at once and starts from zero every time Arm goes to 1.
%[text] **Safety.** Remove the propeller before the first run. The PWM block outputs its safe duty cycle (0.4 = 1000 us, motor stopped) while Arm is 0, when the model stops, and also when the program crashes or is killed: a small guardian process started with the program sets it.
%[text] ## Wiring
%[text] - ESC signal to header pin 32 (GPIO12), ESC ground to a ground pin (for example pin 34). Do not connect the ESC's 5 V output (BEC) to the board.
%[text] - Pin 32 is an ECAP/EPWM pin; the help page Hardware Setup lists the overlays the PWM pins need.
%[text] ## Connect and run
o1_register
o1_connect
n = o1_names;
coder.make.configureToolchainForRemoteBuild(n.toolchain, '/home/gemstone/o1-simulink-build');
mdl = 'o1_ex_esc';
open_system(mdl);
o1_prepare_model(mdl, struct('extmode', true));
set_param(mdl, 'SimulationMode', 'external');
set_param(mdl, 'SimulationCommand', 'start')
%%
%[text] Connect the battery to the ESC now and wait for its start-up beeps (it needs the 1000 us pulse the board already sends). Then arm and set a throttle:
set_param([mdl '/Arm (0 or 1)'], 'Value', '1');
set_param([mdl '/Throttle (%)'], 'Value', '20');
%%
%[text] Stop the motor and the model:
set_param([mdl '/Throttle (%)'], 'Value', '0');
set_param([mdl '/Arm (0 or 1)'], 'Value', '0');
set_param(mdl, 'SimulationCommand', 'stop')

%[text] Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
%[appendix]{"version":"1.0"}
%---
%[metadata:view]
%   data: {"layout":"inline"}
%---
