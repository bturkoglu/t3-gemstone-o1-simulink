classdef VideoCapture < matlab.System & coder.ExternalDependency
    %o1.VideoCapture  Newest frame of a V4L2 camera on the T3 Gemstone O1 (USB/UVC camera or a CSI camera node),
    %without blocking.
    %
    %   Outputs:
    %     image   uint8, Height x Width x 3 (OutputFormat 'RGB') or Height x Width ('Gray'): the newest frame,
    %             held until a newer one arrives; zeros before the first one
    %     status  1 = new frame in this sample; 0 = no new frame since the last sample (always 0 in the first
    %             sample: frames taken before the model started are thrown away); negative = error code (e.g. -2:
    %             no such device, -22: the camera does not offer this size and format, -19: camera unplugged)
    %   The camera streams into 4 memory-mapped buffers from model start-up on; each sample takes the newest finished
    %   frame without waiting, converts it and gives the buffers back. The conversion runs in the block's step
    %   (one pass over the image): put the block in a slower rate of a multitasking model when the base rate is fast.
    %
    %   PixelFormat is what the camera delivers: 'YUYV' or 'UYVY' (4:2:2, most USB cameras; converted with BT.601
    %   limited range), 'GREY' (8-bit), or 'RGGB (raw Bayer)' (8-bit SRGGB8, e.g. the IMX219 on the O1 CSI ports
    %   without the ISP; simple 2 x 2 cell color, no white balance). The camera must offer exactly Width x Height in
    %   that format (v4l2-ctl -d /dev/video0 --list-formats-ext on the board lists them). A CSI camera needs its
    %   sensor format set first with media-ctl to the same size, as in the T3 camera guide. MJPEG is not supported.
    %   In simulation on the computer the block outputs zeros and status 0.
    %
    %   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

    properties (Nontunable)
        %Device Video device
        Device = '/dev/video0'
        %Width Image width (pixels)
        Width = 640
        %Height Image height (pixels)
        Height = 480
        %PixelFormat Pixel format of the camera
        PixelFormat = 'YUYV'
        %OutputFormat Output image
        OutputFormat = 'RGB'
        %SampleTime Sample time (s)
        SampleTime = 0.05
    end

    properties (Constant, Hidden)
        PixelFormatSet = matlab.system.StringSet({'YUYV', 'UYVY', 'GREY', 'RGGB (raw Bayer)'})
        OutputFormatSet = matlab.system.StringSet({'RGB', 'Gray'})
    end

    properties (Access = private)
        Handle = int32(-1)
    end

    methods
        function obj = VideoCapture(varargin)
            setProperties(obj, nargin, varargin{:});
        end

        function set.Width(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 2, '<=', 8192}, '', 'Width');
            obj.Width = v;
        end

        function set.Height(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 2, '<=', 8192}, '', 'Height');
            obj.Height = v;
        end

        function set.SampleTime(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'positive', 'finite'}, '', 'SampleTime');
            obj.SampleTime = v;
        end
    end

    methods (Access = protected)
        function validatePropertiesImpl(obj)
            if ~strcmp(obj.PixelFormat, 'GREY') && mod(obj.Width, 2) ~= 0
                error('o1:VideoCapture:width', 'O1 V4L2 Video Capture: %s needs an even width.', obj.PixelFormat);
            end
            if strcmp(obj.PixelFormat, 'RGGB (raw Bayer)') && mod(obj.Height, 2) ~= 0
                error('o1:VideoCapture:height', 'O1 V4L2 Video Capture: raw Bayer needs an even height.');
            end
        end

        function setupImpl(obj)
            if coder.target('Rtw')
                coder.cinclude('o1_v4l2.h');
                fmt = int32(find(strcmp(obj.PixelFormat, {'YUYV', 'UYVY', 'GREY', 'RGGB (raw Bayer)'})) - 1);
                h = int32(-1);
                h = coder.ceval('o1_v4l2_open', [obj.Device char(0)], int32(obj.Width), int32(obj.Height), fmt, ...
                                int32(strcmp(obj.OutputFormat, 'RGB')));
                obj.Handle = h;
            end
        end

        function [image, status] = stepImpl(obj)
            if strcmp(obj.OutputFormat, 'RGB')
                image = zeros(obj.Height, obj.Width, 3, 'uint8');
            else
                image = zeros(obj.Height, obj.Width, 'uint8');
            end
            status = int32(0);
            if coder.target('Rtw')
                status = coder.ceval('o1_v4l2_read', obj.Handle, coder.wref(image), uint32(numel(image)));
            end
        end

        function releaseImpl(obj)
            if coder.target('Rtw')
                coder.ceval('o1_v4l2_close', obj.Handle);
            end
        end

        function n = getNumInputsImpl(~), n = 0; end
        function n = getNumOutputsImpl(~), n = 2; end

        function [i, s] = getOutputSizeImpl(obj)
            if strcmp(obj.OutputFormat, 'RGB')
                i = [obj.Height obj.Width 3];
            else
                i = [obj.Height obj.Width];
            end
            s = [1 1];
        end

        function [i, s] = getOutputDataTypeImpl(~), i = 'uint8'; s = 'int32'; end
        function [i, s] = isOutputComplexImpl(~), i = false; s = false; end
        function [i, s] = isOutputFixedSizeImpl(~), i = true; s = true; end
        function [i, s] = getOutputNamesImpl(~), i = 'image'; s = 'status'; end

        function st = getSampleTimeImpl(obj)
            st = createSampleTime(obj, 'Type', 'Discrete', 'SampleTime', obj.SampleTime);
        end

        function icon = getIconImpl(obj)
            icon = sprintf('O1 V4L2 video\n%s\n%dx%d %s', obj.Device, obj.Width, obj.Height, obj.OutputFormat);
        end
    end

    methods (Static, Access = protected)
        function header = getHeaderImpl
            header = matlab.system.display.Header(mfilename('class'), 'Title', 'O1 V4L2 Video Capture', ...
                'Text', ['Outputs the newest frame of a V4L2 camera on the T3 Gemstone O1 as a uint8 RGB or gray ' ...
                         'image, without blocking, and a status. Outputs zeros in simulation on the computer.']);
        end

        function simMode = getSimulateUsingImpl, simMode = 'Interpreted execution'; end
        function flag = showSimulateUsingImpl, flag = false; end
    end

    methods (Static)
        function name = getDescriptiveName(~), name = 'O1 V4L2 Video Capture'; end
        function tf = isSupportedContext(~), tf = true; end

        function updateBuildInfo(buildInfo, context)
            o1.internal.addDriver(buildInfo, context, {'o1_v4l2.c'});
        end
    end
end
