classdef AudioCapture < matlab.System & coder.ExternalDependency
    %o1.AudioCapture  Audio from an ALSA capture device on the T3 Gemstone O1 (e.g. a USB microphone), without
    %blocking.
    %
    %   Outputs one frame per sample; the block's sample time is FrameSize/SampleRate.
    %     audio      FrameSize x Channels int16, one column per channel
    %     status     1 = new frame; 2 = new frame after older ones were dropped (three or more frames were waiting:
    %                the model fell behind the sound card); 0 = no full frame ready (audio is zeros; also in the first
    %                step, which starts the stream, and right after an overrun); negative = error code
    %     overruns   audio losses since the start (int32): ALSA overruns (device buffer full; the stream restarts)
    %                plus steps that dropped older frames
    %   The block never waits for the sound card. The delay from microphone to output stays below about three
    %   frames. Device names: 'default', 'plughw:1,0' (card 1, device 0, with rate and format conversion) or
    %   'hw:1,0' (no conversion); arecord -l lists the cards on the board. Needs libasound2-dev on the board.
    %   In simulation on the computer the block outputs zeros, status 0 and overruns 0.
    %
    %   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

    properties (Nontunable)
        %Device ALSA device name
        Device = 'default'
        %SampleRate Sample rate (Hz)
        SampleRate = 48000
        %Channels Number of channels
        Channels = 1
        %FrameSize Samples per channel in one frame
        FrameSize = 480
    end

    properties (Access = private)
        Handle = int32(-1)
    end

    methods
        function obj = AudioCapture(varargin)
            setProperties(obj, nargin, varargin{:});
        end

        function set.SampleRate(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 1000, '<=', 384000}, '', 'SampleRate');
            obj.SampleRate = v;
        end

        function set.Channels(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 1, '<=', 32}, '', 'Channels');
            obj.Channels = v;
        end

        function set.FrameSize(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 1, '<=', 65536}, '', 'FrameSize');
            obj.FrameSize = v;
        end
    end

    methods (Access = protected)
        function setupImpl(obj)
            if coder.target('Rtw')
                coder.cinclude('o1_alsa.h');
                h = int32(-1);
                h = coder.ceval('o1_alsa_open', [obj.Device char(0)], int32(1), int32(obj.SampleRate), ...
                                int32(obj.Channels), int32(obj.FrameSize));
                obj.Handle = h;
            end
        end

        function [audio, status, overruns] = stepImpl(obj)
            audio = zeros(obj.FrameSize, obj.Channels, 'int16');
            status = int32(0);
            overruns = int32(0);
            if coder.target('Rtw')
                status = coder.ceval('o1_alsa_read', obj.Handle, coder.ref(audio), coder.wref(overruns));
            end
        end

        function releaseImpl(obj)
            if coder.target('Rtw')
                coder.ceval('o1_alsa_close', obj.Handle);
            end
        end

        function n = getNumInputsImpl(~), n = 0; end
        function n = getNumOutputsImpl(~), n = 3; end
        function [a, s, o] = getOutputSizeImpl(obj), a = [obj.FrameSize obj.Channels]; s = [1 1]; o = [1 1]; end
        function [a, s, o] = getOutputDataTypeImpl(~), a = 'int16'; s = 'int32'; o = 'int32'; end
        function [a, s, o] = isOutputComplexImpl(~), a = false; s = false; o = false; end
        function [a, s, o] = isOutputFixedSizeImpl(~), a = true; s = true; o = true; end
        function [a, s, o] = getOutputNamesImpl(~), a = 'audio'; s = 'status'; o = 'overruns'; end

        function st = getSampleTimeImpl(obj)
            st = createSampleTime(obj, 'Type', 'Discrete', 'SampleTime', obj.FrameSize / obj.SampleRate);
        end

        function icon = getIconImpl(obj)
            icon = sprintf('O1 ALSA capture\n%s\n%d Hz, %d ch', obj.Device, obj.SampleRate, obj.Channels);
        end
    end

    methods (Static, Access = protected)
        function header = getHeaderImpl
            header = matlab.system.display.Header(mfilename('class'), 'Title', 'O1 ALSA Audio Capture', ...
                'Text', ['Captures int16 audio frames (FrameSize x Channels) from an ALSA device on the T3 Gemstone ' ...
                         'O1 without blocking. Sample time = FrameSize/SampleRate. Outputs zeros in simulation ' ...
                         'on the computer.']);
        end

        function simMode = getSimulateUsingImpl, simMode = 'Interpreted execution'; end
        function flag = showSimulateUsingImpl, flag = false; end
    end

    methods (Static)
        function name = getDescriptiveName(~), name = 'O1 ALSA Audio Capture'; end
        function tf = isSupportedContext(~), tf = true; end

        function updateBuildInfo(buildInfo, context)
            o1.internal.addDriver(buildInfo, context, {'o1_alsa.c'}, {'asound'});
        end
    end
end
