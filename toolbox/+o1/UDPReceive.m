classdef UDPReceive < matlab.System & coder.ExternalDependency
    %o1.UDPReceive  Receive UDP datagrams on the T3 Gemstone O1, without blocking.
    %
    %   Each sample the block reads every datagram waiting and outputs the newest one of exactly Length elements of
    %   DataType (raw bytes, little endian: what MathWorks' UDP Send blocks send with byte order "LittleEndian").
    %   When none has arrived the data output holds its last value (zeros at the start). Outputs:
    %     data   Length x 1 vector of DataType
    %     count  datagrams of the right size read in this sample (int32; negative = error code)
    %     age    seconds since the last good datagram (-1 before the first): feed it to a watchdog, e.g. disarm
    %            the PWM outputs when it exceeds 0.1 s.
    %   In simulation on the computer the block outputs zeros, count 0 and age -1.
    %
    %   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

    properties (Nontunable)
        %LocalPort Local UDP port
        LocalPort = 25001
        %DataType Data type of the elements
        DataType = 'double'
        %Length Number of elements per datagram
        Length = 4
        %SampleTime Sample time (s)
        SampleTime = 0.001
    end

    properties (Constant, Hidden)
        DataTypeSet = matlab.system.StringSet({'double', 'single', 'int8', 'uint8', 'int16', 'uint16', 'int32', ...
                                               'uint32', 'boolean'})
    end

    properties (Access = private)
        Handle = int32(-1)
        Last
    end

    methods
        function obj = UDPReceive(varargin)
            setProperties(obj, nargin, varargin{:});
        end

        function set.LocalPort(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 1, '<=', 65535}, '', 'LocalPort');
            obj.LocalPort = v;
        end

        function set.Length(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 1, '<=', 8192}, '', 'Length');
            obj.Length = v;
        end

        function set.SampleTime(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'positive', 'finite'}, '', 'SampleTime');
            obj.SampleTime = v;
        end
    end

    methods (Access = protected)
        function setupImpl(obj)
            obj.Last = obj.zerosOfType();
            if coder.target('Rtw')
                coder.cinclude('o1_udp.h');
                h = int32(-1);
                h = coder.ceval('o1_udp_open', int32(obj.LocalPort), [char(0) char(0)], int32(0));
                obj.Handle = h;
            end
        end

        function [data, count, age] = stepImpl(obj)
            count = int32(0);
            age = -1;
            buf = obj.Last;
            if coder.target('Rtw')
                count = coder.ceval('o1_udp_receive', obj.Handle, coder.ref(buf), ...
                                    uint32(obj.Length * o1.internal.byteSize(obj.mlType())), coder.wref(age));
            end
            obj.Last = buf;
            data = buf;
        end

        function resetImpl(obj)
            obj.Last = obj.zerosOfType();
        end

        function releaseImpl(obj)
            if coder.target('Rtw')
                coder.ceval('o1_udp_close', obj.Handle);
            end
        end

        function n = getNumInputsImpl(~), n = 0; end
        function n = getNumOutputsImpl(~), n = 3; end
        function [a, b, c] = getOutputSizeImpl(obj), a = [obj.Length 1]; b = [1 1]; c = [1 1]; end
        function [a, b, c] = getOutputDataTypeImpl(obj), a = obj.DataType; b = 'int32'; c = 'double'; end
        function [a, b, c] = isOutputComplexImpl(~), a = false; b = false; c = false; end
        function [a, b, c] = isOutputFixedSizeImpl(~), a = true; b = true; c = true; end
        function [a, b, c] = getOutputNamesImpl(~), a = 'data'; b = 'count'; c = 'age'; end

        function st = getSampleTimeImpl(obj)
            st = createSampleTime(obj, 'Type', 'Discrete', 'SampleTime', obj.SampleTime);
        end

        function icon = getIconImpl(obj)
            icon = sprintf('O1 UDP receive\nport %d, %d x %s', obj.LocalPort, obj.Length, obj.DataType);
        end
    end

    methods (Access = private)
        function t = mlType(obj)
            if strcmp(obj.DataType, 'boolean')
                t = 'logical';
            else
                t = obj.DataType;
            end
        end

        function z = zerosOfType(obj)
            if strcmp(obj.DataType, 'boolean')
                z = false(obj.Length, 1);
            else
                z = zeros(obj.Length, 1, obj.DataType);
            end
        end
    end

    methods (Static, Access = protected)
        function header = getHeaderImpl
            header = matlab.system.display.Header(mfilename('class'), 'Title', 'O1 UDP Receive', ...
                'Text', ['Outputs the newest UDP datagram of Length x DataType (raw bytes, little endian) without ' ...
                         'blocking, the number received this sample, and the age of the last one (for a ' ...
                         'watchdog). Pair it with UDP Send (little endian) on the host.']);
        end

        function simMode = getSimulateUsingImpl, simMode = 'Interpreted execution'; end
        function flag = showSimulateUsingImpl, flag = false; end
    end

    methods (Static)
        function name = getDescriptiveName(~), name = 'O1 UDP Receive'; end
        function tf = isSupportedContext(~), tf = true; end

        function updateBuildInfo(buildInfo, context)
            o1.internal.addDriver(buildInfo, context, {'o1_udp.c'});
        end
    end
end
