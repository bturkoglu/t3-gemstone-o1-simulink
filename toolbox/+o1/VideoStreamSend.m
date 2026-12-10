classdef VideoStreamSend < matlab.System & coder.ExternalDependency
    %o1.VideoStreamSend  Send images from the T3 Gemstone O1 to a computer over UDP, JPEG-coded or raw, without
    %blocking. On the computer, o1_video_viewer shows them in a figure and o1.VideoStreamReceive outputs them in a
    %Simulink model.
    %
    %   Input image: uint8, Height x Width x 3 (RGB) or Height x Width (gray), fixed size, for example the output of
    %   the V4L2 Video Capture block. Outputs:
    %     status  1 = image taken and sent (or being sent); 0 = image skipped because the previous frame is still
    %             being sent; negative = error code (the frame is given up; -101 network unreachable)
    %     bytes   payload bytes of the frame taken in this step (the JPEG size), 0 when skipped
    %   Downscale 2 or 4 sends floor(W/n) x floor(H/n) pixels, each the mean of an n x n block. Compression 'JPEG'
    %   (baseline, 4:2:0 chroma for RGB, Quality 1..100) needs far fewer bytes than 'None' (raw).
    %   Each frame goes out in datagrams of at most DatagramSize bytes with a 32-byte header (frame id, fragment
    %   index), described in toolbox/src/o1_vstream.h. The block never waits for the network: when the socket is
    %   full, the rest of the frame goes out in the next steps and new images are skipped meanwhile, so the frame
    %   rate adapts to the link; a frame not out after 1 s is given up. Coding runs in the block's step: put the
    %   block in a slower rate of a multitasking model when the base rate is fast. In simulation on the computer the
    %   block sends nothing and outputs status 0 and bytes 0. Inherits its sample time.
    %
    %   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

    properties (Nontunable)
        %RemoteAddress Destination IPv4 address (the computer)
        RemoteAddress = '192.168.7.1'
        %RemotePort Destination UDP port
        RemotePort = 25300
        %LocalPort Local UDP port (0 = any)
        LocalPort = 0
        %Compression Compression
        Compression = 'JPEG'
        %Quality JPEG quality (1..100)
        Quality = 75
        %Downscale Downscale factor
        Downscale = '1'
        %DatagramSize Largest datagram (bytes, header included)
        DatagramSize = 8192
    end

    properties (Constant, Hidden)
        CompressionSet = matlab.system.StringSet({'JPEG', 'None'})
        DownscaleSet = matlab.system.StringSet({'1', '2', '4'})
    end

    properties (Access = private)
        Handle = int32(-1)
    end

    methods
        function obj = VideoStreamSend(varargin)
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

        function set.Quality(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 1, '<=', 100}, '', 'Quality');
            obj.Quality = v;
        end

        function set.DatagramSize(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 576, '<=', 65507}, '', 'DatagramSize');
            obj.DatagramSize = v;
        end
    end

    methods (Access = protected)
        function validateInputsImpl(obj, image)
            if ~isa(image, 'uint8')
                error('o1:VideoStreamSend:type', 'O1 Video Stream Send: the image must be uint8, not %s.', class(image));
            end
            if ~(ismatrix(image) || (ndims(image) == 3 && size(image, 3) == 3)) || size(image, 1) > 8192 || ...
                    size(image, 2) > 8192
                error('o1:VideoStreamSend:size', ['O1 Video Stream Send: the image must be H x W x 3 or H x W, ' ...
                      'at most 8192 x 8192; it is %s.'], mat2str(size(image)));
            end
            n = obj.downscaleFactor();
            if size(image, 1) < n || size(image, 2) < n
                error('o1:VideoStreamSend:downscale', 'O1 Video Stream Send: a %s image cannot be downscaled by %d.', ...
                      mat2str(size(image)), n);
            end
            if strcmp(obj.Compression, 'None') && ...
                    ceil(floor(size(image, 1) / n) * floor(size(image, 2) / n) * size(image, 3) / (obj.DatagramSize - 32)) > 65535
                error('o1:VideoStreamSend:datagrams', ['O1 Video Stream Send: a raw frame would need more than ' ...
                      '65535 datagrams; choose larger datagrams, downscaling or JPEG.']);
            end
        end

        function setupImpl(obj, image)
            if coder.target('Rtw')
                coder.cinclude('o1_vstream.h');
                q = int32(0);
                if strcmp(obj.Compression, 'JPEG')
                    q = int32(obj.Quality);
                end
                h = int32(-1);
                h = coder.ceval('o1_vstream_open', [obj.RemoteAddress char(0)], int32(obj.RemotePort), ...
                                int32(obj.LocalPort), int32(size(image, 2)), int32(size(image, 1)), ...
                                int32(size(image, 3) == 3), int32(obj.downscaleFactor()), q, ...
                                int32(obj.DatagramSize));
                obj.Handle = h;
            end
        end

        function [status, bytes] = stepImpl(obj, image)
            status = int32(0);
            bytes = int32(0);
            if coder.target('Rtw')
                status = coder.ceval('o1_vstream_send', obj.Handle, coder.rref(image), uint32(numel(image)), ...
                                     coder.wref(bytes));
            end
        end

        function releaseImpl(obj)
            if coder.target('Rtw')
                coder.ceval('o1_vstream_close', obj.Handle);
            end
        end

        function flag = isInactivePropertyImpl(obj, prop)
            flag = strcmp(prop, 'Quality') && strcmp(obj.Compression, 'None');
        end

        function n = getNumInputsImpl(~), n = 1; end
        function n = getNumOutputsImpl(~), n = 2; end
        function [s, b] = getOutputSizeImpl(~), s = [1 1]; b = [1 1]; end
        function [s, b] = getOutputDataTypeImpl(~), s = 'int32'; b = 'int32'; end
        function [s, b] = isOutputComplexImpl(~), s = false; b = false; end
        function [s, b] = isOutputFixedSizeImpl(~), s = true; b = true; end
        function name = getInputNamesImpl(~), name = 'image'; end
        function [s, b] = getOutputNamesImpl(~), s = 'status'; b = 'bytes'; end

        function n = downscaleFactor(obj)
            n = 1;
            if strcmp(obj.Downscale, '2')
                n = 2;
            elseif strcmp(obj.Downscale, '4')
                n = 4;
            end
        end

        function icon = getIconImpl(obj)
            if strcmp(obj.Compression, 'JPEG')
                c = sprintf('JPEG q%d', obj.Quality);
            else
                c = 'raw';
            end
            icon = sprintf('O1 video stream\n%s:%d\n%s', obj.RemoteAddress, obj.RemotePort, c);
        end
    end

    methods (Static, Access = protected)
        function header = getHeaderImpl
            header = matlab.system.display.Header(mfilename('class'), 'Title', 'O1 Video Stream Send', ...
                'Text', ['Sends a uint8 RGB or gray image from the T3 Gemstone O1 to a computer over UDP, JPEG-' ...
                         'coded or raw, optionally downscaled, without blocking. On the computer, ' ...
                         'o1_video_viewer(port) shows the stream. Sends nothing in simulation on the computer.']);
        end

        function simMode = getSimulateUsingImpl, simMode = 'Interpreted execution'; end
        function flag = showSimulateUsingImpl, flag = false; end
    end

    methods (Static)
        function name = getDescriptiveName(~), name = 'O1 Video Stream Send'; end
        function tf = isSupportedContext(~), tf = true; end

        function updateBuildInfo(buildInfo, context)
            o1.internal.addDriver(buildInfo, context, {'o1_vstream.c', 'o1_jpeg.c'});
        end
    end
end
