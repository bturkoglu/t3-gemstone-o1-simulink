classdef VideoStreamReceive < matlab.System
    %o1.VideoStreamReceive  Receive the video stream of an O1 Video Stream Send block on this computer: in a
    %Simulink model simulated in normal mode, or from MATLAB.
    %
    %   Outputs:
    %     image    uint8, Height x Width x 3 (OutputFormat 'RGB') or Height x Width ('Gray'): the newest whole
    %              frame, held until a newer one arrives; zeros before the first one
    %     status   1 = new frame in this sample; 0 = none; -22 = the newest frame is not Width x Height (it is not
    %              output: set Width and Height to the size sent, after downscaling)
    %     frameId  id of the frame in image, -1 before the first one; the board numbers the frames it sends, so a
    %              gap is a frame lost on the way or skipped here
    %   Each sample reads the datagrams that arrived (udpport, base MATLAB), joins them into frames and decodes only
    %   the newest whole one. Gray frames give R = G = B in RGB output, RGB frames 0.299 R + 0.587 G + 0.114 B in
    %   Gray output. The block runs on the computer only (interpreted MATLAB); a model built for the board cannot
    %   contain it. In a simulation that runs faster than real time most samples have status 0: turn on simulation
    %   pacing (set_param(model, 'EnablePacing', 'on')) to step with the stream.
    %
    %   From MATLAB:  rx = o1.VideoStreamReceive('LocalPort', 25300, 'Width', 640, 'Height', 480);
    %                 [img, status, id] = rx();
    %
    %   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

    properties (Nontunable)
        %LocalPort Local UDP port
        LocalPort = 25300
        %Width Image width (pixels, as sent)
        Width = 640
        %Height Image height (pixels, as sent)
        Height = 480
        %OutputFormat Output image
        OutputFormat = 'RGB'
        %SampleTime Sample time (s)
        SampleTime = 0.05
    end

    properties (Constant, Hidden)
        OutputFormatSet = matlab.system.StringSet({'RGB', 'Gray'})
    end

    properties (Access = private)
        Receiver
        Image
        Id = -1
    end

    methods
        function obj = VideoStreamReceive(varargin)
            setProperties(obj, nargin, varargin{:});
        end

        function set.LocalPort(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 1, '<=', 65535}, '', 'LocalPort');
            obj.LocalPort = v;
        end

        function set.Width(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 1, '<=', 8192}, '', 'Width');
            obj.Width = v;
        end

        function set.Height(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 1, '<=', 8192}, '', 'Height');
            obj.Height = v;
        end

        function set.SampleTime(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'positive', 'finite'}, '', 'SampleTime');
            obj.SampleTime = v;
        end
    end

    methods (Access = protected)
        function setupImpl(obj)
            obj.Receiver = o1.internal.VideoReceiver(obj.LocalPort);
        end

        function resetImpl(obj)
            obj.Image = zeros(getOutputSizeImpl(obj), 'uint8');
            obj.Id = -1;
        end

        function [image, status, frameId] = stepImpl(obj)
            status = int32(0);
            [img, frame] = receive(obj.Receiver);
            if ~isempty(img)
                rgb = strcmp(obj.OutputFormat, 'RGB');
                if rgb && ismatrix(img)
                    img = repmat(img, 1, 1, 3);
                elseif ~rgb && ~ismatrix(img)
                    img = uint8(0.299 * double(img(:, :, 1)) + 0.587 * double(img(:, :, 2)) + ...
                                0.114 * double(img(:, :, 3)));
                end
                if size(img, 1) == obj.Height && size(img, 2) == obj.Width
                    obj.Image = img;
                    obj.Id = frame.Id;
                    status = int32(1);
                else
                    status = int32(-22);
                end
            end
            image = obj.Image;
            frameId = obj.Id;
        end

        function releaseImpl(obj)
            delete(obj.Receiver);
            obj.Receiver = [];
        end

        function n = getNumInputsImpl(~), n = 0; end
        function n = getNumOutputsImpl(~), n = 3; end

        function [i, s, d] = getOutputSizeImpl(obj)
            if strcmp(obj.OutputFormat, 'RGB')
                i = [obj.Height obj.Width 3];
            else
                i = [obj.Height obj.Width];
            end
            s = [1 1];
            d = [1 1];
        end

        function [i, s, d] = getOutputDataTypeImpl(~), i = 'uint8'; s = 'int32'; d = 'double'; end
        function [i, s, d] = isOutputComplexImpl(~), i = false; s = false; d = false; end
        function [i, s, d] = isOutputFixedSizeImpl(~), i = true; s = true; d = true; end
        function [i, s, d] = getOutputNamesImpl(~), i = 'image'; s = 'status'; d = 'frameId'; end

        function st = getSampleTimeImpl(obj)
            st = createSampleTime(obj, 'Type', 'Discrete', 'SampleTime', obj.SampleTime);
        end

        function icon = getIconImpl(obj)
            icon = sprintf('O1 video stream\nreceive (computer)\nport %d, %dx%d', obj.LocalPort, obj.Width, obj.Height);
        end
    end

    methods (Static, Access = protected)
        function header = getHeaderImpl
            header = matlab.system.display.Header(mfilename('class'), 'Title', 'O1 Video Stream Receive (computer)', ...
                'Text', ['Outputs the newest frame of the O1 Video Stream Send block, received on this computer ' ...
                         'over UDP, with a status and the frame id. For models simulated on the computer in ' ...
                         'normal mode; not for models built for the board.']);
        end

        function simMode = getSimulateUsingImpl, simMode = 'Interpreted execution'; end
        function flag = showSimulateUsingImpl, flag = false; end
    end

    methods (Static)
        function name = getDescriptiveName(~), name = 'O1 Video Stream Receive (computer)'; end
    end
end
