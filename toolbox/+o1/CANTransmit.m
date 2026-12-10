classdef CANTransmit < matlab.System & coder.ExternalDependency
    %o1.CANTransmit  Send one CAN data frame per sample on the T3 Gemstone O1 (Linux SocketCAN), without blocking.
    %
    %   Input: data, a uint8 vector of Length elements (ignored when Length is 0). Output: status (0 = queued;
    %   -105 or -11 = transmit queue full, frame dropped; -100 = interface down; other negative values = error code).
    %   ID is 11-bit (0..2047) or, with Extended, 29-bit. FrameFormat 'CAN FD' sends FD frames (Length 0..8, 12, 16,
    %   20, 24, 32, 48 or 64; BitRateSwitch for the faster data phase); the interface must then be in FD mode.
    %   The interface's bit rate is set on the board, not by the block:
    %     sudo ip link set can0 up type can bitrate 500000
    %   Receive blocks of the same program see the frames this block sends. In simulation on the computer the block
    %   does nothing and outputs status 0. Inherits its sample time.
    %
    %   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

    properties (Nontunable)
        %Interface CAN interface
        Interface = 'can0'
        %ID Identifier
        ID = 291
        %Extended Extended (29-bit) identifier
        Extended = false
        %Length Data length (bytes)
        Length = 8
        %FrameFormat Frame format
        FrameFormat = 'Classic CAN'
        %BitRateSwitch Bit rate switch (CAN FD)
        BitRateSwitch = false
    end

    properties (Constant, Hidden)
        FrameFormatSet = matlab.system.StringSet({'Classic CAN', 'CAN FD'})
    end

    properties (Access = private)
        Handle = int32(-1)
    end

    methods
        function obj = CANTransmit(varargin)
            setProperties(obj, nargin, varargin{:});
        end

        function set.ID(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 0, '<=', 536870911}, '', 'ID');
            obj.ID = double(v);
        end

        function set.Length(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 0, '<=', 64}, '', 'Length');
            obj.Length = v;
        end
    end

    methods (Access = protected)
        function validatePropertiesImpl(obj)
            assert(obj.Extended || obj.ID <= 2047, 'o1:can:id', ...
                   'ID %d does not fit in 11 bits (set Extended).', obj.ID);
            if strcmp(obj.FrameFormat, 'CAN FD')
                assert(obj.Length <= 8 || any(obj.Length == [12 16 20 24 32 48 64]), 'o1:can:length', ...
                       'CAN FD length must be 0..8, 12, 16, 20, 24, 32, 48 or 64.');
            else
                assert(obj.Length <= 8, 'o1:can:length', 'Classic CAN carries at most 8 bytes.');
            end
        end

        function validateInputsImpl(obj, u)
            validateattributes(u, {'uint8'}, {'vector'}, '', 'data');
            assert(obj.Length == 0 || numel(u) == obj.Length, 'o1:can:length', ...
                   'The data input has %d elements; Length is %d.', numel(u), obj.Length);
        end

        function flag = isInactivePropertyImpl(obj, prop)
            flag = strcmp(prop, 'BitRateSwitch') && ~strcmp(obj.FrameFormat, 'CAN FD');
        end

        function setupImpl(obj, ~)
            if coder.target('Rtw')
                coder.cinclude('o1_can.h');
                h = int32(-1);
                h = coder.ceval('o1_can_open', [obj.Interface char(0)], int32(0), int32(0), uint32(0), int32(0), ...
                                int32(strcmp(obj.FrameFormat, 'CAN FD')));
                obj.Handle = h;
            end
        end

        function status = stepImpl(obj, u)
            status = int32(0);
            if coder.target('Rtw')
                status = coder.ceval('o1_can_send', obj.Handle, uint32(obj.ID), int32(obj.Extended), coder.rref(u), ...
                                     uint32(obj.Length), int32(obj.BitRateSwitch));
            end
        end

        function releaseImpl(obj)
            if coder.target('Rtw')
                coder.ceval('o1_can_close', obj.Handle);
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
            if obj.Extended
                fmt = '0x%08X';
            else
                fmt = '0x%03X';
            end
            icon = sprintf(['O1 CAN transmit\n%s, id ' fmt '\n%d bytes'], obj.Interface, obj.ID, obj.Length);
        end
    end

    methods (Static, Access = protected)
        function header = getHeaderImpl
            header = matlab.system.display.Header(mfilename('class'), 'Title', 'O1 CAN Transmit', ...
                'Text', ['Sends one CAN data frame (classic or FD) per sample through SocketCAN, without blocking. ' ...
                         'Set the bit rate on the board (ip link). No effect in simulation.']);
        end

        function simMode = getSimulateUsingImpl, simMode = 'Interpreted execution'; end
        function flag = showSimulateUsingImpl, flag = false; end
    end

    methods (Static)
        function name = getDescriptiveName(~), name = 'O1 CAN Transmit'; end
        function tf = isSupportedContext(~), tf = true; end

        function updateBuildInfo(buildInfo, context)
            o1.internal.addDriver(buildInfo, context, {'o1_can.c'});
        end
    end
end
