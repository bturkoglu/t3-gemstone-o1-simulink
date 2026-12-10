classdef TIDL < matlab.System & coder.ExternalDependency
    %o1.TIDL  Run a TIDL-compiled neural network on a C7x/MMA deep-learning accelerator of the T3 Gemstone O1.
    %
    %   Input: the network input, of type uint8, int8, uint16, int16 or single. With InputLayout 'H x W x C image'
    %   it is an image as MATLAB stores it (rows x columns x channels); the block reorders it to the N x C x H x W
    %   order TIDL expects (N = 1). With 'N x C x H x W (flat)' it is a vector already in that order (row-major) and
    %   InputShape gives the shape. Channel order (RGB/BGR), resizing and cropping are up to the model: do them
    %   before the block as the network was compiled for.
    %
    %   Outputs: the network output as a single-precision column vector of OutputSize elements, a status (0 = ran,
    %   negative = error, e.g. when the artifacts folder is wrong or the program is not root), and the time of the
    %   call in milliseconds (Arm wall clock, copies included).
    %
    %   The network must be compiled for the AM67A with TI's edgeai-tidl-tools of the board's SDK version and run
    %   completely on the accelerator: ArtifactsFolder (a path on the board) holds subgraph_0_tidl_net.bin and
    %   subgraph_0_tidl_io_1.bin. One input and one output tensor. The network version (first word of the net file)
    %   must be the one the board's C7x firmware expects: 0x20250429 on O1 image v2026.3, as in the board's own
    %   /opt/model_zoo; TI's public 11_00_xx packages carry newer versions and fail to load. TIDL needs root on the
    %   O1 (/dev/mem and the DMA heaps), so a model with this block restarts itself through passwordless sudo.
    %
    %   Choose SampleTime longer than the inference time (about 5 ms for RegNetX-200MF). In a model with a faster
    %   base rate, put the block in a slower rate and turn on multitasking
    %   (o1_prepare_model(mdl, struct('multitasking', true))), so the inference runs in its own thread.
    %   In simulation on the computer the block outputs zeros.
    %
    %   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

    properties (Nontunable)
        %ArtifactsFolder Compiled network folder on the board
        ArtifactsFolder = '/opt/model_zoo/ONR-CL-6360-regNetx-200mf/artifacts'
        %InputLayout Input layout
        InputLayout = 'H x W x C image'
        %InputShape Input shape [N C H W] (flat layout only)
        InputShape = [1 3 224 224]
        %OutputSize Number of output elements
        OutputSize = 1000
        %Core C7x core (0 = default, 1 or 2)
        Core = 0
        %SampleTime Sample time (s)
        SampleTime = 0.05
    end

    properties (Constant, Hidden)
        InputLayoutSet = matlab.system.StringSet({'H x W x C image', 'N x C x H x W (flat)'})
    end

    properties (Access = private)
        Handle = int32(-1)
    end

    methods
        function obj = TIDL(varargin)
            setProperties(obj, nargin, varargin{:});
        end

        function set.InputShape(obj, v)
            validateattributes(v, {'numeric'}, {'vector', 'numel', 4, 'integer', 'positive'}, '', 'InputShape');
            obj.InputShape = v;
        end

        function set.OutputSize(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', 'positive'}, '', 'OutputSize');
            obj.OutputSize = v;
        end

        function set.Core(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 0, '<=', 2}, '', 'Core');
            obj.Core = v;
        end

        function set.SampleTime(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'positive', 'finite'}, '', 'SampleTime');
            obj.SampleTime = v;
        end
    end

    methods (Access = protected)
        function flag = isInactivePropertyImpl(obj, prop)
            flag = strcmp(prop, 'InputShape') && strcmp(obj.InputLayout, 'H x W x C image');
        end

        function validateInputsImpl(obj, u)
            types = {'uint8', 'int8', 'uint16', 'int16', 'single'};
            if ~any(strcmp(class(u), types))
                error('o1:TIDL:type', 'O1 TIDL: input must be one of %s, not %s.', strjoin(types, ', '), class(u));
            end
            if strcmp(obj.InputLayout, 'H x W x C image')
                if ndims(u) > 3
                    error('o1:TIDL:shape', 'O1 TIDL: an image input has at most 3 dimensions (H x W x C).');
                end
            elseif numel(u) ~= prod(obj.InputShape)
                error('o1:TIDL:shape', 'O1 TIDL: input has %d elements, InputShape asks for %d.', numel(u), ...
                      prod(obj.InputShape));
            end
        end

        function setupImpl(obj, u)
            if coder.target('Rtw')
                coder.cinclude('o1_tidl.h');
                if strcmp(obj.InputLayout, 'H x W x C image')
                    shape = int32([1 size(u, 3) size(u, 1) size(u, 2)]);
                else
                    shape = int32(obj.InputShape);
                end
                h = int32(-1);
                h = coder.ceval('o1_tidl_open', [obj.ArtifactsFolder char(0)], o1.TIDL.typeCode(u), shape(1), ...
                                shape(2), shape(3), shape(4), int32(6), int32(obj.OutputSize), int32(obj.Core));
                obj.Handle = h;
            end
        end

        function [y, status, ms] = stepImpl(obj, u)
            y = zeros(obj.OutputSize, 1, 'single');
            status = int32(0);
            ms = 0;
            if coder.target('Rtw')
                if strcmp(obj.InputLayout, 'H x W x C image')
                    x = permute(u, [2 1 3]);   % column-major W x H x C has the memory order of row-major C x H x W
                else
                    x = u;
                end
                status = coder.ceval('o1_tidl_run', obj.Handle, coder.rref(x), coder.wref(y));
                ms = coder.ceval('o1_tidl_last_ms', obj.Handle);
            end
        end

        function releaseImpl(obj)
            if coder.target('Rtw')
                coder.ceval('o1_tidl_close', obj.Handle);
            end
        end

        function n = getNumInputsImpl(~)
            n = 1;
        end

        function n = getNumOutputsImpl(~)
            n = 3;
        end

        function [y, s, t] = getOutputSizeImpl(obj)
            y = [obj.OutputSize 1]; s = [1 1]; t = [1 1];
        end

        function [y, s, t] = getOutputDataTypeImpl(~)
            y = 'single'; s = 'int32'; t = 'double';
        end

        function [y, s, t] = isOutputComplexImpl(~)
            y = false; s = false; t = false;
        end

        function [y, s, t] = isOutputFixedSizeImpl(~)
            y = true; s = true; t = true;
        end

        function name = getInputNamesImpl(~)
            name = 'in';
        end

        function [y, s, t] = getOutputNamesImpl(~)
            y = 'out'; s = 'status'; t = 'ms';
        end

        function st = getSampleTimeImpl(obj)
            st = createSampleTime(obj, 'Type', 'Discrete', 'SampleTime', obj.SampleTime);
        end

        function icon = getIconImpl(~)
            icon = sprintf('O1 TIDL\nC7x/MMA');
        end
    end

    methods (Static, Access = protected)
        function header = getHeaderImpl
            header = matlab.system.display.Header(mfilename('class'), 'Title', 'O1 TIDL Inference', ...
                'Text', ['Runs a network compiled with TI edgeai-tidl-tools for the AM67A on the C7x/MMA of the T3 ' ...
                         'Gemstone O1. Outputs zeros in simulation on the computer.']);
        end

        function simMode = getSimulateUsingImpl
            simMode = 'Interpreted execution';
        end

        function flag = showSimulateUsingImpl
            flag = false;
        end
    end

    methods (Static)
        function name = getDescriptiveName(~)
            name = 'O1 TIDL Inference';
        end

        function tf = isSupportedContext(~)
            tf = true;
        end

        function updateBuildInfo(buildInfo, context)
            o1.internal.addDriver(buildInfo, context, {'o1_tidl.c'}, {'vx_tidl_rt'});
        end
    end

    methods (Static, Hidden)
        function t = typeCode(u)
            % element type numbers of TIDL-RT (o1_tidl.h)
            switch class(u)
                case 'uint8', t = int32(0);
                case 'int8', t = int32(1);
                case 'uint16', t = int32(2);
                case 'int16', t = int32(3);
                otherwise, t = int32(6);   % single
            end
        end
    end
end
