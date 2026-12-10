classdef DigitalOutput < matlab.System & coder.ExternalDependency
    %o1.DigitalOutput  Drive a GPIO pin of the T3 Gemstone O1 (40-pin header), chosen by line name.
    %
    %   Input: value (nonzero = high). Output: status (0 = written, negative = error code, e.g. -2 for an unknown
    %   line name). The pin is set to InitialValue when the model starts. Line names on the O1 follow the header
    %   labels: 'GPIO17', 'GPIO27', ... (list them on the board with gpioinfo). In simulation on the computer the block
    %   does nothing and outputs status 0. Inherits its sample time from the input.
    %   Safe stop: SafeValue 'Low' or 'High' is set when the model stops and also when the program crashes or is
    %   killed (a guardian process watches it); 'Keep last' leaves the line as it was.
    %
    %   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

    properties (Nontunable)
        %Line GPIO line name
        Line = 'GPIO17'
        %InitialValue Value at start (0 or 1)
        InitialValue = 0
        %SafeValue Level on stop or crash
        SafeValue = 'Low'
    end

    properties (Constant, Hidden)
        SafeValueSet = matlab.system.StringSet({'Low', 'High', 'Keep last'})
    end

    properties (Access = private)
        Handle = int32(-1)
    end

    methods
        function obj = DigitalOutput(varargin)
            setProperties(obj, nargin, varargin{:});
        end

        function set.InitialValue(obj, v)
            validateattributes(v, {'numeric', 'logical'}, {'scalar', 'binary'}, '', 'InitialValue');
            obj.InitialValue = v;
        end
    end

    methods (Access = protected)
        function setupImpl(obj)
            if coder.target('Rtw')
                coder.cinclude('o1_gpio.h');
                h = int32(-1);
                h = coder.ceval('o1_gpio_open', [obj.Line char(0)], int32(1), int32(obj.InitialValue));
                if ~strcmp(obj.SafeValue, 'Keep last')
                    coder.ceval('o1_gpio_set_safe', h, int32(strcmp(obj.SafeValue, 'High')));
                end
                obj.Handle = h;
            end
        end

        function status = stepImpl(obj, value)
            status = int32(0);
            if coder.target('Rtw')
                status = coder.ceval('o1_gpio_write', obj.Handle, int32(value ~= 0));
            end
        end

        function releaseImpl(obj)
            if coder.target('Rtw')
                coder.ceval('o1_gpio_close', obj.Handle);
            end
        end

        function n = getNumInputsImpl(~), n = 1; end
        function n = getNumOutputsImpl(~), n = 1; end
        function s = getOutputSizeImpl(~), s = [1 1]; end
        function t = getOutputDataTypeImpl(~), t = 'int32'; end
        function c = isOutputComplexImpl(~), c = false; end
        function f = isOutputFixedSizeImpl(~), f = true; end
        function name = getInputNamesImpl(~), name = 'value'; end
        function name = getOutputNamesImpl(~), name = 'status'; end

        function icon = getIconImpl(obj)
            icon = sprintf('O1 GPIO out\n%s', obj.Line);
        end
    end

    methods (Static, Access = protected)
        function header = getHeaderImpl
            header = matlab.system.display.Header(mfilename('class'), 'Title', 'O1 Digital Output', ...
                'Text', 'Drives a GPIO pin of the T3 Gemstone O1 by line name (e.g. GPIO17). No effect in simulation.');
        end

        function simMode = getSimulateUsingImpl, simMode = 'Interpreted execution'; end
        function flag = showSimulateUsingImpl, flag = false; end
    end

    methods (Static)
        function name = getDescriptiveName(~), name = 'O1 GPIO output'; end
        function tf = isSupportedContext(~), tf = true; end

        function updateBuildInfo(buildInfo, context)
            o1.internal.addDriver(buildInfo, context, {'o1_gpio.c', 'o1_safe.c'}, {'gpiod'});
        end
    end
end
