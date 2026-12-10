classdef IMU < matlab.System & coder.ExternalDependency
    %o1.IMU  ICM-20948 accelerometer, gyroscope and temperature of the T3 Gemstone O1 (SPI).
    %
    %   Outputs: acceleration [3x1] in m/s^2, angular rate [3x1] in rad/s (sensor axes), die temperature in degC
    %   and a status (0 = sample read, negative = error code, e.g. -19 when no ICM-20948 answers).
    %   On the board the block reads the sensor through src/o1_icm20948.c; in simulation on the computer it outputs
    %   zeros and status 0.
    %
    %   Output rate of the sensor: 1125/(1 + RateDivider) Hz while the low-pass filters are on; read the block at the
    %   same or a lower rate than that. Filter settings 0..7 select the on-chip low-pass filter (see the ICM-20948
    %   datasheet for the bandwidth of each); -1 bypasses it.
    %
    %   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

    properties (Nontunable)
        %Device SPI device
        Device = '/dev/spidev0.3'
        %SPIFrequency SPI clock (Hz, at most 7 MHz)
        SPIFrequency = 7e6
        %AccelRange Accelerometer range
        AccelRange = '16 g'
        %GyroRange Gyroscope range
        GyroRange = '2000 deg/s'
        %AccelFilter Accelerometer low-pass setting (0..7, -1 = off)
        AccelFilter = 0
        %GyroFilter Gyroscope low-pass setting (0..7, -1 = off)
        GyroFilter = 0
        %RateDivider Sample rate divider (0..255)
        RateDivider = 0
        %SampleTime Sample time (s)
        SampleTime = 0.001
    end

    properties (Constant, Hidden)
        AccelRangeSet = matlab.system.StringSet({'2 g', '4 g', '8 g', '16 g'})
        GyroRangeSet = matlab.system.StringSet({'250 deg/s', '500 deg/s', '1000 deg/s', '2000 deg/s'})
    end

    properties (Access = private)
        Handle = int32(-1)
    end

    methods
        function obj = IMU(varargin)
            setProperties(obj, nargin, varargin{:});
        end

        function set.SPIFrequency(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'positive', '<=', 7e6}, '', 'SPIFrequency');
            obj.SPIFrequency = v;
        end

        function set.AccelFilter(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', -1, '<=', 7}, '', 'AccelFilter');
            obj.AccelFilter = v;
        end

        function set.GyroFilter(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', -1, '<=', 7}, '', 'GyroFilter');
            obj.GyroFilter = v;
        end

        function set.RateDivider(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 0, '<=', 255}, '', 'RateDivider');
            obj.RateDivider = v;
        end

        function set.SampleTime(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'positive', 'finite'}, '', 'SampleTime');
            obj.SampleTime = v;
        end
    end

    methods (Access = protected)
        function setupImpl(obj)
            if coder.target('Rtw')
                coder.cinclude('o1_icm20948.h');
                afs = int32(find(strcmp(obj.AccelRange, {'2 g', '4 g', '8 g', '16 g'})) - 1);
                gfs = int32(find(strcmp(obj.GyroRange, {'250 deg/s', '500 deg/s', '1000 deg/s', '2000 deg/s'})) - 1);
                h = int32(-1);
                h = coder.ceval('o1_imu_open', [obj.Device char(0)], uint32(obj.SPIFrequency), afs, gfs, ...
                                int32(obj.AccelFilter), int32(obj.GyroFilter), int32(obj.RateDivider));
                obj.Handle = h;
            end
        end

        function [acc, gyro, temp, status] = stepImpl(obj)
            acc = zeros(3, 1);
            gyro = zeros(3, 1);
            temp = 0;
            status = int32(0);
            if coder.target('Rtw')
                status = coder.ceval('o1_imu_read', obj.Handle, coder.wref(acc), coder.wref(gyro), coder.wref(temp));
            end
        end

        function releaseImpl(obj)
            if coder.target('Rtw')
                coder.ceval('o1_imu_close', obj.Handle);
            end
        end

        function n = getNumInputsImpl(~)
            n = 0;
        end

        function n = getNumOutputsImpl(~)
            n = 4;
        end

        function [a, g, t, s] = getOutputSizeImpl(~)
            a = [3 1]; g = [3 1]; t = [1 1]; s = [1 1];
        end

        function [a, g, t, s] = getOutputDataTypeImpl(~)
            a = 'double'; g = 'double'; t = 'double'; s = 'int32';
        end

        function [a, g, t, s] = isOutputComplexImpl(~)
            a = false; g = false; t = false; s = false;
        end

        function [a, g, t, s] = isOutputFixedSizeImpl(~)
            a = true; g = true; t = true; s = true;
        end

        function [a, g, t, s] = getOutputNamesImpl(~)
            a = 'accel'; g = 'gyro'; t = 'temp'; s = 'status';
        end

        function st = getSampleTimeImpl(obj)
            st = createSampleTime(obj, 'Type', 'Discrete', 'SampleTime', obj.SampleTime);
        end

        function icon = getIconImpl(~)
            icon = sprintf('O1 IMU\nICM-20948');
        end
    end

    methods (Static, Access = protected)
        function header = getHeaderImpl
            header = matlab.system.display.Header(mfilename('class'), 'Title', 'O1 IMU (ICM-20948)', ...
                'Text', ['Accelerometer (m/s^2), gyroscope (rad/s) and die temperature (degC) of the T3 Gemstone ' ...
                         'O1, read over SPI on the board. Outputs zeros in simulation on the computer.']);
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
            name = 'O1 ICM-20948 IMU';
        end

        function tf = isSupportedContext(~)
            tf = true;
        end

        function updateBuildInfo(buildInfo, context)
            o1.internal.addDriver(buildInfo, context, {'o1_icm20948.c'});
        end
    end
end
