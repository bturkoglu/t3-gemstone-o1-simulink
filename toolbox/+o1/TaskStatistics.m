classdef TaskStatistics < matlab.System & coder.ExternalDependency
    %o1.TaskStatistics  Run-time statistics of a rate of the model, from the O1 main program, as signals.
    %
    %   Outputs (double), as of the start of the current step:
    %     steps        steps of the rate completed before this one
    %     overruns     overruns among them (base rate: a step that ended after the next one was due; slower rate of
    %                  a multitasking model: a release missed because the previous run was still busy)
    %     maxLate      largest start lateness so far (s), this step included. Base rate: wake-up time minus due
    %                  time; slower rate: start of its step minus the due time of the base step that released it
    %     stepTime     execution time of the last completed step (s)
    %     maxStepTime  largest execution time so far (s)
    %     load         share of wall time spent in the rate's step (0..1) over the last full LoadWindow (since the
    %                  start before the first window ends). For a single-tasking model the base step holds every
    %                  rate, so this is the load of the whole model on its core.
    %   These are the counters the main prints at exit (steps, overruns, max wake-up lateness, max step time), so a
    %   value read in the last step equals the printed one, except that the last step itself is not yet counted.
    %
    %   Rate: -1 = the rate the block runs in (set SampleTime to that rate), 0 = base rate, i = the i-th slower rate
    %   of a multitasking model (rates in increasing sample time). Works in board and host builds made with
    %   o1_prepare_model or o1_codegen; a program built with another main outputs -1 everywhere. In simulation on the computer the
    %   block outputs zeros.
    %
    %   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

    properties (Nontunable)
        %Rate Rate (-1 = this block's rate, 0 = base rate, i = slower rate i)
        Rate = -1
        %LoadWindow Load window (s)
        LoadWindow = 1
        %SampleTime Sample time (s)
        SampleTime = 0.001
    end

    properties (Access = private)
        Handle = int32(-1)
    end

    methods
        function obj = TaskStatistics(varargin)
            setProperties(obj, nargin, varargin{:});
        end

        function set.Rate(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', -1}, '', 'Rate');
            obj.Rate = v;
        end

        function set.LoadWindow(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'positive', 'finite'}, '', 'LoadWindow');
            obj.LoadWindow = v;
        end

        function set.SampleTime(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'positive', 'finite'}, '', 'SampleTime');
            obj.SampleTime = v;
        end
    end

    methods (Access = protected)
        function setupImpl(obj)
            if coder.target('Rtw')
                coder.cinclude('o1_taskstats.h');
                h = int32(-1);
                h = coder.ceval('o1_taskstats_open', int32(obj.Rate), double(obj.LoadWindow));
                obj.Handle = h;
            end
        end

        function [steps, overruns, maxLate, stepTime, maxStepTime, load] = stepImpl(obj)
            y = zeros(6, 1);
            if coder.target('Rtw')
                coder.ceval('o1_taskstats_read', obj.Handle, coder.wref(y));
            end
            steps = y(1);
            overruns = y(2);
            maxLate = y(3);
            stepTime = y(4);
            maxStepTime = y(5);
            load = y(6);
        end

        function releaseImpl(obj)
            if coder.target('Rtw')
                coder.ceval('o1_taskstats_close', obj.Handle);
            end
        end

        function n = getNumInputsImpl(~), n = 0; end
        function n = getNumOutputsImpl(~), n = 6; end

        function varargout = getOutputSizeImpl(~)
            varargout = repmat({[1 1]}, 1, 6);
        end

        function varargout = getOutputDataTypeImpl(~)
            varargout = repmat({'double'}, 1, 6);
        end

        function varargout = isOutputComplexImpl(~)
            varargout = repmat({false}, 1, 6);
        end

        function varargout = isOutputFixedSizeImpl(~)
            varargout = repmat({true}, 1, 6);
        end

        function varargout = getOutputNamesImpl(~)
            varargout = {'steps', 'overruns', 'maxLate', 'stepTime', 'maxStepTime', 'load'};
        end

        function st = getSampleTimeImpl(obj)
            st = createSampleTime(obj, 'Type', 'Discrete', 'SampleTime', obj.SampleTime);
        end

        function icon = getIconImpl(obj)
            if obj.Rate < 0
                r = 'own rate';
            elseif obj.Rate == 0
                r = 'base rate';
            else
                r = sprintf('rate %d', obj.Rate);
            end
            icon = sprintf('O1 task statistics\n%s', r);
        end
    end

    methods (Static, Access = protected)
        function header = getHeaderImpl
            header = matlab.system.display.Header(mfilename('class'), 'Title', 'O1 Task Statistics', ...
                'Text', ['Steps, overruns, start lateness, step time and load of a rate of the model, from the O1 ' ...
                         'real-time main program. Outputs zeros in simulation on the computer.']);
        end

        function simMode = getSimulateUsingImpl, simMode = 'Interpreted execution'; end
        function flag = showSimulateUsingImpl, flag = false; end
    end

    methods (Static)
        function name = getDescriptiveName(~), name = 'O1 Task Statistics'; end
        function tf = isSupportedContext(~), tf = true; end

        function updateBuildInfo(buildInfo, context)
            o1.internal.addDriver(buildInfo, context, {'o1_taskstats.c'});
        end
    end
end
