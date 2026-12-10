classdef CANReceive < matlab.System & coder.ExternalDependency
    %o1.CANReceive  Receive CAN data frames on the T3 Gemstone O1 (Linux SocketCAN), without blocking.
    %
    %   Each sample the block reads every frame waiting that passes its filter and outputs the newest one. With
    %   FilterByID only frames with identifier FilterID of the chosen format (FilterExtended: 29-bit) pass; use one
    %   block per identifier. Remote frames are not passed on. Outputs:
    %     data    8 x 1 uint8 (64 x 1 for CAN FD), zero after the frame's length; holds the last frame
    %     id      identifier (uint32); for a 29-bit identifier bit 31 is also set (0x80000000), as in SocketCAN
    %     length  data length of the frame (uint8)
    %     count   frames read in this sample (int32; negative = error code)
    %   The interface's bit rate is set on the board: sudo ip link set can0 up type can bitrate 500000.
    %   In simulation on the computer the block outputs zeros and count 0.
    %
    %   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

    properties (Nontunable)
        %Interface CAN interface
        Interface = 'can0'
        %FrameFormat Frame format
        FrameFormat = 'Classic CAN'
        %FilterByID Receive only one identifier
        FilterByID = false
        %FilterID Identifier to receive
        FilterID = 291
        %FilterExtended Identifier to receive is extended (29-bit)
        FilterExtended = false
        %SampleTime Sample time (s)
        SampleTime = 0.01
    end

    properties (Constant, Hidden)
        FrameFormatSet = matlab.system.StringSet({'Classic CAN', 'CAN FD'})
    end

    properties (Access = private)
        Handle = int32(-1)
        LastData
        LastID = uint32(0)
        LastLength = uint8(0)
    end

    methods
        function obj = CANReceive(varargin)
            setProperties(obj, nargin, varargin{:});
        end

        function set.FilterID(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 0, '<=', 536870911}, '', 'FilterID');
            obj.FilterID = double(v);
        end

        function set.SampleTime(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'positive', 'finite'}, '', 'SampleTime');
            obj.SampleTime = v;
        end
    end

    methods (Access = protected)
        function validatePropertiesImpl(obj)
            assert(~obj.FilterByID || obj.FilterExtended || obj.FilterID <= 2047, 'o1:can:id', ...
                   'FilterID %d does not fit in 11 bits (set FilterExtended).', obj.FilterID);
        end

        function flag = isInactivePropertyImpl(obj, prop)
            flag = ~obj.FilterByID && any(strcmp(prop, {'FilterID', 'FilterExtended'}));
        end

        function setupImpl(obj)
            obj.LastData = zeros(obj.dataSize(), 1, 'uint8');
            obj.LastID = uint32(0);
            obj.LastLength = uint8(0);
            if coder.target('Rtw')
                coder.cinclude('o1_can.h');
                h = int32(-1);
                h = coder.ceval('o1_can_open', [obj.Interface char(0)], int32(1), int32(obj.FilterByID), ...
                                uint32(obj.FilterID), int32(obj.FilterExtended), int32(obj.dataSize() == 64));
                obj.Handle = h;
            end
        end

        function [data, id, len, count] = stepImpl(obj)
            count = int32(0);
            data = obj.LastData;
            id = obj.LastID;
            len = obj.LastLength;
            if coder.target('Rtw')
                count = coder.ceval('o1_can_receive', obj.Handle, coder.ref(data), uint32(obj.dataSize()), ...
                                    coder.ref(id), coder.ref(len));
            end
            obj.LastData = data;
            obj.LastID = id;
            obj.LastLength = len;
        end

        function resetImpl(obj)
            obj.LastData = zeros(obj.dataSize(), 1, 'uint8');
            obj.LastID = uint32(0);
            obj.LastLength = uint8(0);
        end

        function releaseImpl(obj)
            if coder.target('Rtw')
                coder.ceval('o1_can_close', obj.Handle);
            end
        end

        function n = getNumInputsImpl(~), n = 0; end
        function n = getNumOutputsImpl(~), n = 4; end

        function [a, b, c, d] = getOutputSizeImpl(obj)
            a = [obj.dataSize() 1]; b = [1 1]; c = [1 1]; d = [1 1];
        end

        function [a, b, c, d] = getOutputDataTypeImpl(~)
            a = 'uint8'; b = 'uint32'; c = 'uint8'; d = 'int32';
        end

        function [a, b, c, d] = isOutputComplexImpl(~)
            a = false; b = false; c = false; d = false;
        end

        function [a, b, c, d] = isOutputFixedSizeImpl(~)
            a = true; b = true; c = true; d = true;
        end

        function [a, b, c, d] = getOutputNamesImpl(~)
            a = 'data'; b = 'id'; c = 'length'; d = 'count';
        end

        function st = getSampleTimeImpl(obj)
            st = createSampleTime(obj, 'Type', 'Discrete', 'SampleTime', obj.SampleTime);
        end

        function icon = getIconImpl(obj)
            if ~obj.FilterByID
                f = 'all ids';
            elseif obj.FilterExtended
                f = sprintf('id 0x%08X', obj.FilterID);
            else
                f = sprintf('id 0x%03X', obj.FilterID);
            end
            icon = sprintf('O1 CAN receive\n%s, %s', obj.Interface, f);
        end
    end

    methods (Access = private)
        function n = dataSize(obj)
            if strcmp(obj.FrameFormat, 'CAN FD')
                n = 64;
            else
                n = 8;
            end
        end
    end

    methods (Static, Access = protected)
        function header = getHeaderImpl
            header = matlab.system.display.Header(mfilename('class'), 'Title', 'O1 CAN Receive', ...
                'Text', ['Outputs the newest CAN data frame (optionally of one identifier), its identifier, ' ...
                         'length and the number received this sample, without blocking. Set the bit rate on the ' ...
                         'board (ip link). Outputs zeros in simulation.']);
        end

        function simMode = getSimulateUsingImpl, simMode = 'Interpreted execution'; end
        function flag = showSimulateUsingImpl, flag = false; end
    end

    methods (Static)
        function name = getDescriptiveName(~), name = 'O1 CAN Receive'; end
        function tf = isSupportedContext(~), tf = true; end

        function updateBuildInfo(buildInfo, context)
            o1.internal.addDriver(buildInfo, context, {'o1_can.c'});
        end
    end
end
