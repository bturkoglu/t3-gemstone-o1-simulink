%[text] # Blink a GPIO pin and read one back
%[text] The model drives header pin 11 (GPIO17) with a 1 Hz square wave and reads header pin 13 (GPIO27). With a jumper from pin 11 to pin 13 the input follows the output; without it the input reads the pin's idle level. Both appear on one scope in external mode.
%[text] When the model stops or the program crashes, GPIO17 goes low (Safe value "Low" of the Digital Output block).
%[text] ## Connect and run
o1_register
o1_connect
n = o1_names;
coder.make.configureToolchainForRemoteBuild(n.toolchain, '/home/gemstone/o1-simulink-build');
mdl = 'o1_ex_blink';
open_system(mdl);
o1_prepare_model(mdl, struct('extmode', true));
set_param(mdl, 'SimulationMode', 'external');
set_param(mdl, 'SimulationCommand', 'start')
%%
%[text] Change the Period of the Pulse Generator while the model runs to change the blink rate. Stop with:
set_param(mdl, 'SimulationCommand', 'stop')

%[text] Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
%[appendix]{"version":"1.0"}
%---
%[metadata:view]
%   data: {"layout":"inline"}
%---
