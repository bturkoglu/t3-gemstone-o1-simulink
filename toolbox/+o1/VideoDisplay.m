classdef VideoDisplay < matlab.System & coder.ExternalDependency
    %o1.VideoDisplay  Show images on a display connected to the T3 Gemstone O1 (HDMI, or a DSI panel), without
    %waiting for the display.
    %
    %   Input image: uint8, Height x Width x 3 (RGB) or Height x Width (gray), fixed size, for example the output of
    %   the V4L2 Video Capture block. Output status: 1 = image shown (page flip to it queued); 0 = image dropped
    %   because the previous one still waits for the display's vertical blank; negative = error code (-2 no display
    %   device or no such connector, -19 no display connected, -22 screen size not offered, -13 the display is held by
    %   a desktop session or the user is not in group video).
    %   The block draws through the kernel's DRM/KMS interface (two buffers, page flips), so it needs no package and
    %   no desktop. The model must be the display's only user: this is the case on the O1 Minimal image. On the
    %   Desktop and Kiosk images stop the display manager first (sudo systemctl stop display-manager). The screen
    %   mode is set once at start-up; when the program ends, the console comes back.
    %   Scaling 'Fit to screen' shows the image as large as the screen allows with its aspect ratio (nearest
    %   neighbor, black borders); 'One to one' shows one image pixel per screen pixel, centered, cropped when larger.
    %   Drawing runs in the block's step: put the block in a slower rate of a multitasking model when the base rate
    %   is fast. In simulation on the computer the block shows nothing and outputs status 0. Inherits its sample time.
    %
    %   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

    properties (Nontunable)
        %Device Display device ('auto' = first card with a connected display)
        Device = 'auto'
        %Connector Connector ('auto' = first connected, or a name such as HDMI-A-1)
        Connector = 'auto'
        %ScreenSize Screen mode [width height] ([0 0] = the display's preferred mode)
        ScreenSize = [0 0]
        %Scaling Scaling
        Scaling = 'Fit to screen'
    end

    properties (Constant, Hidden)
        ScalingSet = matlab.system.StringSet({'Fit to screen', 'One to one'})
    end

    properties (Access = private)
        Handle = int32(-1)
    end

    methods
        function obj = VideoDisplay(varargin)
            setProperties(obj, nargin, varargin{:});
        end

        function set.ScreenSize(obj, v)
            validateattributes(v, {'numeric'}, {'integer', 'numel', 2, '>=', 0, '<=', 8192}, '', 'ScreenSize');
            obj.ScreenSize = v;
        end
    end

    methods (Access = protected)
        function validatePropertiesImpl(obj)
            if xor(obj.ScreenSize(1) == 0, obj.ScreenSize(2) == 0)
                error('o1:VideoDisplay:screen', ['O1 Video Display: screen mode [%d %d]: give both width and ' ...
                      'height, or [0 0] for the preferred mode.'], obj.ScreenSize(1), obj.ScreenSize(2));
            end
        end

        function validateInputsImpl(~, image)
            if ~isa(image, 'uint8')
                error('o1:VideoDisplay:type', 'O1 Video Display: the image must be uint8, not %s.', class(image));
            end
            if ~(ismatrix(image) || (ndims(image) == 3 && size(image, 3) == 3)) || size(image, 1) > 8192 || ...
                    size(image, 2) > 8192
                error('o1:VideoDisplay:size', ['O1 Video Display: the image must be H x W x 3 or H x W, at most ' ...
                      '8192 x 8192; it is %s.'], mat2str(size(image)));
            end
        end

        function setupImpl(obj, image)
            if coder.target('Rtw')
                coder.cinclude('o1_display.h');
                h = int32(-1);
                h = coder.ceval('o1_display_open', [obj.Device char(0)], [obj.Connector char(0)], ...
                                int32(obj.ScreenSize(1)), int32(obj.ScreenSize(2)), int32(size(image, 2)), ...
                                int32(size(image, 1)), int32(size(image, 3) == 3), ...
                                int32(~strcmp(obj.Scaling, 'Fit to screen')));
                obj.Handle = h;
            end
        end

        function status = stepImpl(obj, image)
            status = int32(0);
            if coder.target('Rtw')
                status = coder.ceval('o1_display_show', obj.Handle, coder.rref(image), uint32(numel(image)));
            end
        end

        function releaseImpl(obj)
            if coder.target('Rtw')
                coder.ceval('o1_display_close', obj.Handle);
            end
        end

        function n = getNumInputsImpl(~), n = 1; end
        function n = getNumOutputsImpl(~), n = 1; end
        function s = getOutputSizeImpl(~), s = [1 1]; end
        function t = getOutputDataTypeImpl(~), t = 'int32'; end
        function c = isOutputComplexImpl(~), c = false; end
        function f = isOutputFixedSizeImpl(~), f = true; end
        function name = getInputNamesImpl(~), name = 'image'; end
        function name = getOutputNamesImpl(~), name = 'status'; end

        function icon = getIconImpl(obj)
            if all(obj.ScreenSize == 0)
                mode = 'preferred mode';
            else
                mode = sprintf('%dx%d', obj.ScreenSize(1), obj.ScreenSize(2));
            end
            icon = sprintf('O1 video display\n%s\n%s', obj.Connector, mode);
        end
    end

    methods (Static, Access = protected)
        function header = getHeaderImpl
            header = matlab.system.display.Header(mfilename('class'), 'Title', 'O1 Video Display', ...
                'Text', ['Shows a uint8 RGB or gray image on the display of the T3 Gemstone O1 (HDMI or DSI) ' ...
                         'through DRM/KMS, without waiting for the display: an image that comes while the ' ...
                         'previous one waits for the vertical blank is dropped (status 0). Needs a console ' ...
                         'without desktop session. Shows nothing in simulation on the computer.']);
        end

        function simMode = getSimulateUsingImpl, simMode = 'Interpreted execution'; end
        function flag = showSimulateUsingImpl, flag = false; end
    end

    methods (Static)
        function name = getDescriptiveName(~), name = 'O1 Video Display'; end
        function tf = isSupportedContext(~), tf = true; end

        function updateBuildInfo(buildInfo, context)
            o1.internal.addDriver(buildInfo, context, {'o1_display.c'});
        end
    end
end
