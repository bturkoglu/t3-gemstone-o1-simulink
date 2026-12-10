classdef SerialRead < matlab.System & coder.ExternalDependency
    %o1.SerialRead  Read fixed-length frames from a serial port (UART) of the T3 Gemstone O1, without blocking.
    %
    %   Each sample the block reads every byte waiting and cuts the byte stream into frames of Length bytes.
    %   With UseHeader on, a frame starts with the bytes of Header (1..8 bytes, e.g. [170 85]), which count in Length;
    %   bytes before a header are skipped, so the block finds the frame boundaries again after a lost byte. Without a
    %   header the frames are consecutive pieces of Length bytes counted from the first byte received after the start.
    %   Mode 'Newest': outputs the newest complete frame and drops older ones (like o1.UDPReceive).
    %   Mode 'In order': outputs one frame per sample, oldest first, and keeps the rest for later samples.
    %   Outputs:
    %     data   Length x 1 uint8; holds its last value when no frame arrived (zeros at the start)
    %     count  'Newest': complete frames read in this sample; 'In order': 1 or 0; negative = error code
    %            (-5 when the port hung up)
    %   Header pin: /dev/ttyS3 is UART-MAIN1, TX GPIO14 (pin 8), RX GPIO15 (pin 10). A Serial Write block on the
    %   same device shares the port and must use the same settings. In simulation on the computer the block outputs
    %   zeros and count 0.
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
        %Length Bytes per frame (header included)
        Length = 8
        %UseHeader Frames start with a header
        UseHeader = false
        %Header Header bytes
        Header = [170 85]
        %Mode Frame to output
        Mode = 'Newest'
        %SampleTime Sample time (s)
        SampleTime = 0.01
    end

    properties (Constant, Hidden)
        ParitySet = matlab.system.StringSet({'none', 'odd', 'even'})
        ModeSet = matlab.system.StringSet({'Newest', 'In order'})
    end

    properties (Access = private)
        Handle = int32(-1)
        Last
    end

    methods
        function obj = SerialRead(varargin)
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

        function set.Length(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 1, '<=', 1024}, '', 'Length');
            obj.Length = v;
        end

        function set.Header(obj, v)
            validateattributes(v, {'numeric'}, {'vector', 'integer', '>=', 0, '<=', 255}, '', 'Header');
            assert(numel(v) <= 8, 'o1:serial:header', 'Header: at most 8 bytes.');
            obj.Header = double(v(:)');
        end

        function set.SampleTime(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'positive', 'finite'}, '', 'SampleTime');
            obj.SampleTime = v;
        end
    end

    methods (Access = protected)
        function validatePropertiesImpl(obj)
            assert(~obj.UseHeader || numel(obj.Header) < obj.Length, 'o1:serial:header', ...
                   'Header (%d bytes) must be shorter than Length (%d).', numel(obj.Header), obj.Length);
        end

        function flag = isInactivePropertyImpl(obj, prop)
            flag = strcmp(prop, 'Header') && ~obj.UseHeader;
        end

        function setupImpl(obj)
            obj.Last = zeros(obj.Length, 1, 'uint8');
            if coder.target('Rtw')
                coder.cinclude('o1_serial.h');
                h = int32(-1);
                h = coder.ceval('o1_serial_open', [obj.Device char(0)], int32(obj.BaudRate), int32(obj.DataBits), ...
                                int32(find(strcmp(obj.Parity, {'none', 'odd', 'even'})) - 1), int32(obj.StopBits));
                obj.Handle = h;
            end
        end

        function [data, count] = stepImpl(obj)
            count = int32(0);
            buf = obj.Last;
            if coder.target('Rtw')
                hdr = uint8(obj.Header);
                count = coder.ceval('o1_serial_read_frame', obj.Handle, coder.ref(buf), uint32(obj.Length), ...
                                    coder.rref(hdr), uint32(obj.UseHeader * numel(obj.Header)), ...
                                    int32(strcmp(obj.Mode, 'In order')));
            end
            obj.Last = buf;
            data = buf;
        end

        function resetImpl(obj)
            obj.Last = zeros(obj.Length, 1, 'uint8');
        end

        function releaseImpl(obj)
            if coder.target('Rtw')
                coder.ceval('o1_serial_close', obj.Handle);
            end
        end

        function n = getNumInputsImpl(~), n = 0; end
        function n = getNumOutputsImpl(~), n = 2; end
        function [a, b] = getOutputSizeImpl(obj), a = [obj.Length 1]; b = [1 1]; end
        function [a, b] = getOutputDataTypeImpl(~), a = 'uint8'; b = 'int32'; end
        function [a, b] = isOutputComplexImpl(~), a = false; b = false; end
        function [a, b] = isOutputFixedSizeImpl(~), a = true; b = true; end
        function [a, b] = getOutputNamesImpl(~), a = 'data'; b = 'count'; end

        function st = getSampleTimeImpl(obj)
            st = createSampleTime(obj, 'Type', 'Discrete', 'SampleTime', obj.SampleTime);
        end

        function icon = getIconImpl(obj)
            icon = sprintf('O1 serial read\n%s %d\n%d bytes, %s', obj.Device, obj.BaudRate, obj.Length, ...
                           lower(obj.Mode));
        end
    end

    methods (Static, Access = protected)
        function header = getHeaderImpl
            header = matlab.system.display.Header(mfilename('class'), 'Title', 'O1 Serial Read', ...
                'Text', ['Reads frames of Length bytes from a serial port without blocking. With a header, frames ' ...
                         'start with those bytes and the block resynchronizes after a lost byte. Newest: the ' ...
                         'newest frame; In order: one frame per sample, oldest first. Outputs zeros in simulation.']);
        end

        function simMode = getSimulateUsingImpl, simMode = 'Interpreted execution'; end
        function flag = showSimulateUsingImpl, flag = false; end
    end

    methods (Static)
        function name = getDescriptiveName(~), name = 'O1 Serial Read'; end
        function tf = isSupportedContext(~), tf = true; end

        function updateBuildInfo(buildInfo, context)
            o1.internal.addDriver(buildInfo, context, {'o1_serial.c'});
        end
    end
end
