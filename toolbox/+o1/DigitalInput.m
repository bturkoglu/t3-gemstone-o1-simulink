classdef DigitalInput < matlab.System & coder.ExternalDependency
    %o1.DigitalInput  Read a GPIO pin of the T3 Gemstone O1 (40-pin header), chosen by line name.
    %
    %   Outputs: value (0 or 1) and status (0 = read, negative = error code). The pull resistor is the one the board's
    %   device tree sets (on the O1, bias requests through the GPIO interface have no effect, so the block offers
    %   none). In simulation on the computer the block outputs 0.
    %
    %   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

    properties (Nontunable)
        %Line GPIO line name
        Line = 'GPIO27'
        %SampleTime Sample time (s)
        SampleTime = 0.01
    end

    properties (Access = private)
        Handle = int32(-1)
    end

    methods
        function obj = DigitalInput(varargin)
            setProperties(obj, nargin, varargin{:});
        end

        function set.SampleTime(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'positive', 'finite'}, '', 'SampleTime');
            obj.SampleTime = v;
        end
    end

    methods (Access = protected)
        function setupImpl(obj)
            if coder.target('Rtw')
                coder.cinclude('o1_gpio.h');
                h = int32(-1);
                h = coder.ceval('o1_gpio_open', [obj.Line char(0)], int32(0), int32(0));
                obj.Handle = h;
            end
        end

        function [value, status] = stepImpl(obj)
            value = false;
            status = int32(0);
            if coder.target('Rtw')
                r = int32(0);
                r = coder.ceval('o1_gpio_read', obj.Handle);
                if r < 0
                    status = r;
                else
                    value = r ~= 0;
                end
            end
        end

        function releaseImpl(obj)
            if coder.target('Rtw')
                coder.ceval('o1_gpio_close', obj.Handle);
            end
        end

        function n = getNumInputsImpl(~), n = 0; end
        function n = getNumOutputsImpl(~), n = 2; end
        function [a, b] = getOutputSizeImpl(~), a = [1 1]; b = [1 1]; end
        function [a, b] = getOutputDataTypeImpl(~), a = 'boolean'; b = 'int32'; end
        function [a, b] = isOutputComplexImpl(~), a = false; b = false; end
        function [a, b] = isOutputFixedSizeImpl(~), a = true; b = true; end
        function [a, b] = getOutputNamesImpl(~), a = 'value'; b = 'status'; end

        function st = getSampleTimeImpl(obj)
            st = createSampleTime(obj, 'Type', 'Discrete', 'SampleTime', obj.SampleTime);
        end

        function icon = getIconImpl(obj)
            icon = sprintf('O1 GPIO in\n%s', obj.Line);
        end
    end

    methods (Static, Access = protected)
        function header = getHeaderImpl
            header = matlab.system.display.Header(mfilename('class'), 'Title', 'O1 Digital Input', ...
                'Text', 'Reads a GPIO pin of the T3 Gemstone O1 by line name (e.g. GPIO27). Outputs 0 in simulation.');
        end

        function simMode = getSimulateUsingImpl, simMode = 'Interpreted execution'; end
        function flag = showSimulateUsingImpl, flag = false; end
    end

    methods (Static)
        function name = getDescriptiveName(~), name = 'O1 GPIO input'; end
        function tf = isSupportedContext(~), tf = true; end

        function updateBuildInfo(buildInfo, context)
            o1.internal.addDriver(buildInfo, context, {'o1_gpio.c', 'o1_safe.c'}, {'gpiod'});
        end
    end
end
