classdef SerialWrite < matlab.System & coder.ExternalDependency
    %o1.SerialWrite  Write the input to a serial port (UART) of the T3 Gemstone O1 each sample, without blocking.
    %
    %   Input: a fixed-size numeric or logical vector; its bytes are sent as they are in memory (little endian), so a
    %   uint8 vector goes out byte by byte. Output: status (0 = all bytes queued; -11 = output buffer full, the bytes
    %   were dropped in whole or in part; other negative values = error code). Keep Length x rate below about
    %   baud/10 bytes per second. Header pin: /dev/ttyS3 is UART-MAIN1, TX GPIO14 (pin 8), RX GPIO15 (pin 10).
    %   A Serial Read block on the same device shares the port and must use the same settings. In simulation on the
    %   computer the block does nothing and outputs status 0. Inherits its sample time.
    %
    %   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

    properties (Nontunable)
        %Device Serial device
        Device = '/dev/ttyS3'
        %BaudRate Baud rate (bit/s)
        BaudRate = 115200
        %DataBits Data bits
        DataBits = 8
        %Parity Parity
        Parity = 'none'
        %StopBits Stop bits
        StopBits = 1
    end

    properties (Constant, Hidden)
        ParitySet = matlab.system.StringSet({'none', 'odd', 'even'})
    end

    properties (Access = private)
        Handle = int32(-1)
    end

    methods
        function obj = SerialWrite(varargin)
            setProperties(obj, nargin, varargin{:});
        end

        function set.BaudRate(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', 'positive', '<=', 12e6}, '', 'BaudRate');
            obj.BaudRate = v;
        end

        function set.DataBits(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 5, '<=', 8}, '', 'DataBits');
            obj.DataBits = v;
        end

        function set.StopBits(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 1, '<=', 2}, '', 'StopBits');
            obj.StopBits = v;
        end
    end

    methods (Access = protected)
        function validateInputsImpl(~, u)
            validateattributes(u, {'numeric', 'logical'}, {'real', 'vector'}, '', 'input');
        end

        function setupImpl(obj, ~)
            if coder.target('Rtw')
                coder.cinclude('o1_serial.h');
                h = int32(-1);
                h = coder.ceval('o1_serial_open', [obj.Device char(0)], int32(obj.BaudRate), int32(obj.DataBits), ...
                                int32(find(strcmp(obj.Parity, {'none', 'odd', 'even'})) - 1), int32(obj.StopBits));
                obj.Handle = h;
            end
        end

        function status = stepImpl(obj, u)
            status = int32(0);
            if coder.target('Rtw')
                status = coder.ceval('o1_serial_write', obj.Handle, coder.rref(u), ...
                                     uint32(numel(u) * o1.internal.byteSize(class(u))));
            end
        end

        function releaseImpl(obj)
            if coder.target('Rtw')
                coder.ceval('o1_serial_close', obj.Handle);
            end
        end

        function n = getNumInputsImpl(~), n = 1; end
        function n = getNumOutputsImpl(~), n = 1; end
        function s = getOutputSizeImpl(~), s = [1 1]; end
        function t = getOutputDataTypeImpl(~), t = 'int32'; end
        function c = isOutputComplexImpl(~), c = false; end
        function f = isOutputFixedSizeImpl(~), f = true; end
        function name = getInputNamesImpl(~), name = 'data'; end
        function name = getOutputNamesImpl(~), name = 'status'; end

        function icon = getIconImpl(obj)
            icon = sprintf('O1 serial write\n%s %d', obj.Device, obj.BaudRate);
        end
    end

    methods (Static, Access = protected)
        function header = getHeaderImpl
            header = matlab.system.display.Header(mfilename('class'), 'Title', 'O1 Serial Write', ...
                'Text', ['Sends the bytes of the input vector (little endian) to a serial port each sample, ' ...
                         'without blocking. No effect in simulation.']);
        end

        function simMode = getSimulateUsingImpl, simMode = 'Interpreted execution'; end
        function flag = showSimulateUsingImpl, flag = false; end
    end

    methods (Static)
        function name = getDescriptiveName(~), name = 'O1 Serial Write'; end
        function tf = isSupportedContext(~), tf = true; end

        function updateBuildInfo(buildInfo, context)
            o1.internal.addDriver(buildInfo, context, {'o1_serial.c'});
        end
    end
end
