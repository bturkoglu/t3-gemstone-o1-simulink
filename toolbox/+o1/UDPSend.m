classdef UDPSend < matlab.System & coder.ExternalDependency
    %o1.UDPSend  Send the input as one UDP datagram per sample from the T3 Gemstone O1.
    %
    %   Input: a fixed-size numeric or logical vector; its bytes are sent as they are in memory (little endian, no
    %   header), the layout MathWorks' UDP Receive blocks read with byte order "LittleEndian". Output: status (0 = sent,
    %   negative = error code; -11 = socket buffer full, datagram dropped). The block never blocks the model. Used
    %   with o1.UDPReceive for hardware-in-the-loop runs: plant model on the host computer, controller on the O1.
    %   In simulation on the computer the block does nothing and outputs status 0. Inherits its sample time.
    %
    %   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

    properties (Nontunable)
        %RemoteAddress Destination IPv4 address
        RemoteAddress = '192.168.7.1'
        %RemotePort Destination UDP port
        RemotePort = 25000
        %LocalPort Local UDP port (0 = any)
        LocalPort = 0
    end

    properties (Access = private)
        Handle = int32(-1)
    end

    methods
        function obj = UDPSend(varargin)
            setProperties(obj, nargin, varargin{:});
        end

        function set.RemotePort(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 1, '<=', 65535}, '', 'RemotePort');
            obj.RemotePort = v;
        end

        function set.LocalPort(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 0, '<=', 65535}, '', 'LocalPort');
            obj.LocalPort = v;
        end
    end

    methods (Access = protected)
        function validateInputsImpl(~, u)
            validateattributes(u, {'numeric', 'logical'}, {'real', 'vector'}, '', 'input');
        end

        function setupImpl(obj, ~)
            if coder.target('Rtw')
                coder.cinclude('o1_udp.h');
                h = int32(-1);
                h = coder.ceval('o1_udp_open', int32(obj.LocalPort), [obj.RemoteAddress char(0)], int32(obj.RemotePort));
                obj.Handle = h;
            end
        end

        function status = stepImpl(obj, u)
            status = int32(0);
            if coder.target('Rtw')
                status = coder.ceval('o1_udp_send', obj.Handle, coder.rref(u), uint32(numel(u) * o1.internal.byteSize(class(u))));
            end
        end

        function releaseImpl(obj)
            if coder.target('Rtw')
                coder.ceval('o1_udp_close', obj.Handle);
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
            icon = sprintf('O1 UDP send\n%s:%d', obj.RemoteAddress, obj.RemotePort);
        end
    end

    methods (Static, Access = protected)
        function header = getHeaderImpl
            header = matlab.system.display.Header(mfilename('class'), 'Title', 'O1 UDP Send', ...
                'Text', ['Sends the input vector as one UDP datagram per sample (raw bytes, little endian), ' ...
                         'without blocking. Pair it with UDP Receive (little endian) on the host for ' ...
                         'hardware-in-the-loop runs.']);
        end

        function simMode = getSimulateUsingImpl, simMode = 'Interpreted execution'; end
        function flag = showSimulateUsingImpl, flag = false; end
    end

    methods (Static)
        function name = getDescriptiveName(~), name = 'O1 UDP Send'; end
        function tf = isSupportedContext(~), tf = true; end

        function updateBuildInfo(buildInfo, context)
            o1.internal.addDriver(buildInfo, context, {'o1_udp.c'});
        end
    end
end
