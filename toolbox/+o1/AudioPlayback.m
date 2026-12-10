classdef AudioPlayback < matlab.System & coder.ExternalDependency
    %o1.AudioPlayback  Audio to an ALSA playback device on the T3 Gemstone O1 (e.g. USB headphones or a USB sound
    %card), without blocking.
    %
    %   Input audio: one frame of FrameSize x Channels int16 per sample (one column per channel); the block's sample
    %   time is FrameSize/SampleRate, so the input must run at that rate. Outputs:
    %     status     1 = frame queued; 2 = queued after an underrun (the device ran out of samples: a gap in the
    %                sound; the stream restarts with two frames of silence); 0 = frame dropped because the device
    %                buffer was full (the model runs ahead of the sound card); negative = error code
    %     underruns  ALSA underruns plus dropped frames since the start (int32)
    %   The block never waits for the sound card. The device buffer holds four frames; playback starts with two
    %   frames of silence ahead of the first frame, so the delay is two to four frames. Device names: 'default',
    %   'plughw:1,0' (card 1, device 0, with rate and format conversion) or 'hw:1,0'; aplay -l lists the cards on the
    %   board. Needs libasound2-dev on the board. In simulation on the computer the block plays nothing and outputs
    %   status 0 and underruns 0.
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
        function obj = AudioPlayback(varargin)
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
        function validateInputsImpl(obj, audio)
            if ~isa(audio, 'int16')
                error('o1:AudioPlayback:type', 'O1 ALSA Audio Playback: input must be int16, not %s.', class(audio));
            end
            if size(audio, 1) ~= obj.FrameSize || size(audio, 2) ~= obj.Channels || ~ismatrix(audio)
                error('o1:AudioPlayback:size', ['O1 ALSA Audio Playback: input is %s, FrameSize x Channels ' ...
                      'asks for %d x %d.'], mat2str(size(audio)), obj.FrameSize, obj.Channels);
            end
        end

        function setupImpl(obj, ~)
            if coder.target('Rtw')
                coder.cinclude('o1_alsa.h');
                h = int32(-1);
                h = coder.ceval('o1_alsa_open', [obj.Device char(0)], int32(0), int32(obj.SampleRate), ...
                                int32(obj.Channels), int32(obj.FrameSize));
                obj.Handle = h;
            end
        end

        function [status, underruns] = stepImpl(obj, audio)
            status = int32(0);
            underruns = int32(0);
            if coder.target('Rtw')
                status = coder.ceval('o1_alsa_write', obj.Handle, coder.rref(audio), coder.wref(underruns));
            end
        end

        function releaseImpl(obj)
            if coder.target('Rtw')
                coder.ceval('o1_alsa_close', obj.Handle);
            end
        end

        function n = getNumInputsImpl(~), n = 1; end
        function n = getNumOutputsImpl(~), n = 2; end
        function [s, u] = getOutputSizeImpl(~), s = [1 1]; u = [1 1]; end
        function [s, u] = getOutputDataTypeImpl(~), s = 'int32'; u = 'int32'; end
        function [s, u] = isOutputComplexImpl(~), s = false; u = false; end
        function [s, u] = isOutputFixedSizeImpl(~), s = true; u = true; end
        function name = getInputNamesImpl(~), name = 'audio'; end
        function [s, u] = getOutputNamesImpl(~), s = 'status'; u = 'underruns'; end

        function st = getSampleTimeImpl(obj)
            st = createSampleTime(obj, 'Type', 'Discrete', 'SampleTime', obj.FrameSize / obj.SampleRate);
        end

        function icon = getIconImpl(obj)
            icon = sprintf('O1 ALSA playback\n%s\n%d Hz, %d ch', obj.Device, obj.SampleRate, obj.Channels);
        end
    end

    methods (Static, Access = protected)
        function header = getHeaderImpl
            header = matlab.system.display.Header(mfilename('class'), 'Title', 'O1 ALSA Audio Playback', ...
                'Text', ['Plays int16 audio frames (FrameSize x Channels) on an ALSA device of the T3 Gemstone O1 ' ...
                         'without blocking. Sample time = FrameSize/SampleRate. Plays nothing in simulation on ' ...
                         'the computer.']);
        end

        function simMode = getSimulateUsingImpl, simMode = 'Interpreted execution'; end
        function flag = showSimulateUsingImpl, flag = false; end
    end

    methods (Static)
        function name = getDescriptiveName(~), name = 'O1 ALSA Audio Playback'; end
        function tf = isSupportedContext(~), tf = true; end

        function updateBuildInfo(buildInfo, context)
            o1.internal.addDriver(buildInfo, context, {'o1_alsa.c'}, {'asound'});
        end
    end
end
