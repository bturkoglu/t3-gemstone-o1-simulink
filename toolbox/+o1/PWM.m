classdef PWM < matlab.System & coder.ExternalDependency
    %o1.PWM  PWM output on a T3 Gemstone O1 header pin (ECAP or EPWM unit through Linux PWM sysfs).
    %
    %   Input: duty cycle, 0..1 (clipped; NaN gives 0); with ArmInput on, a second input "arm": while it is 0 the
    %   pin outputs SafeDuty whatever the duty input says. Output: status (0 = written, negative = error code).
    %   Safe stop: when the model stops, and also when the program crashes or is killed (a guardian process watches
    %   it), the pin goes to SafeDuty. For an ESC use its idle pulse: 1000 us x Frequency (0.4 at 400 Hz, 0.05 at
    %   50 Hz). A Linux PWM channel would otherwise keep its last duty cycle after the program has died.
    %   Pins: GPIO12 (ECAP0), GPIO16 (ECAP1), GPIO18 (ECAP2), GPIO5 / GPIO14 (EPWM0 A / B), GPIO6 / GPIO13 (EPWM1 A / B);
    %   the pin's overlay must be enabled in /boot/uEnv.txt on the board. PWM sysfs needs write access: root, or the
    %   udev rule board/61-o1-pwm.rules for group gpio. The duty cycle is written only when it changes. In
    %   simulation on the computer the block does nothing and outputs status 0. Inherits its sample time from the
    %   input.
    %
    %   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

    properties (Nontunable)
        %Pin Header pin
        Pin = 'GPIO12'
        %Frequency PWM frequency (Hz)
        Frequency = 50
        %InitialDuty Duty cycle at start (0..1)
        InitialDuty = 0
        %SafeDuty Duty cycle on stop, crash or disarm (0..1)
        SafeDuty = 0
        %ArmInput Add an arm input (0 = output the safe duty cycle)
        ArmInput (1, 1) logical = false
    end

    properties (Constant, Hidden)
        PinSet = matlab.system.StringSet({'GPIO12', 'GPIO13', 'GPIO16', 'GPIO18', 'GPIO5', 'GPIO6', 'GPIO14'})
    end

    properties (Access = private)
        Handle = int32(-1)
    end

    methods
        function obj = PWM(varargin)
            setProperties(obj, nargin, varargin{:});
        end

        function set.Frequency(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'positive', 'finite', '<=', 1e8}, '', 'Frequency');
            obj.Frequency = v;
        end

        function set.InitialDuty(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', '>=', 0, '<=', 1}, '', 'InitialDuty');
            obj.InitialDuty = v;
        end

        function set.SafeDuty(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', '>=', 0, '<=', 1}, '', 'SafeDuty');
            obj.SafeDuty = v;
        end
    end

    methods (Access = protected)
        function setupImpl(obj)
            if coder.target('Rtw')
                coder.cinclude('o1_pwm.h');
                h = int32(-1);
                h = coder.ceval('o1_pwm_open', [obj.Pin char(0)], double(obj.Frequency), double(obj.InitialDuty));
                coder.ceval('o1_pwm_set_safe', h, double(obj.SafeDuty));
                obj.Handle = h;
            end
        end

        function status = stepImpl(obj, duty, varargin)
            status = int32(0);
            d = double(duty);
            if nargin > 2   % arm input present (ArmInput on)
                if double(varargin{1}) == 0
                    d = double(obj.SafeDuty);
                end
            end
            if coder.target('Rtw')
                status = coder.ceval('o1_pwm_set', obj.Handle, d);
            end
        end

        function releaseImpl(obj)
            if coder.target('Rtw')
                coder.ceval('o1_pwm_close', obj.Handle);
            end
        end

        function n = getNumInputsImpl(obj), n = 1 + double(obj.ArmInput); end
        function n = getNumOutputsImpl(~), n = 1; end
        function s = getOutputSizeImpl(~), s = [1 1]; end
        function t = getOutputDataTypeImpl(~), t = 'int32'; end
        function c = isOutputComplexImpl(~), c = false; end
        function f = isOutputFixedSizeImpl(~), f = true; end
        function varargout = getInputNamesImpl(obj)
            varargout = {'duty', 'arm'};
            varargout = varargout(1:1 + double(obj.ArmInput));
        end
        function name = getOutputNamesImpl(~), name = 'status'; end

        function icon = getIconImpl(obj)
            icon = sprintf('O1 PWM\n%s, %g Hz', obj.Pin, obj.Frequency);
        end
    end

    methods (Static, Access = protected)
        function header = getHeaderImpl
            header = matlab.system.display.Header(mfilename('class'), 'Title', 'O1 PWM', ...
                'Text', ['PWM output on a T3 Gemstone O1 header pin; input = duty cycle 0..1. ' ...
                         'On stop, crash or disarm the pin outputs the safe duty cycle (ESC idle: 1000 us x ' ...
                         'frequency). Needs the pin''s overlay and write access to /sys/class/pwm on the board.']);
        end

        function simMode = getSimulateUsingImpl, simMode = 'Interpreted execution'; end
        function flag = showSimulateUsingImpl, flag = false; end
    end

    methods (Static)
        function name = getDescriptiveName(~), name = 'O1 PWM'; end
        function tf = isSupportedContext(~), tf = true; end

        function updateBuildInfo(buildInfo, context)
            o1.internal.addDriver(buildInfo, context, {'o1_pwm.c', 'o1_safe.c'});
        end
    end
end
