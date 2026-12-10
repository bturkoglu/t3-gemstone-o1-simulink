classdef Barometer < matlab.System & coder.ExternalDependency
    %o1.Barometer  Pressure and temperature from the LPS22DF barometer of the T3 Gemstone O1 (SPI).
    %
    %   Outputs: pressure in Pa, temperature in degC, and a status: 0 = the sensor made a new sample since the last
    %   read, 1 = no new sample (the values repeat the last one), negative = error code (-19 when no LPS22DF
    %   answers). The sensor runs continuously at OutputDataRate and averages Averaging internal samples; higher
    %   averaging lowers the noise but limits the rate (512: at most 25 Hz, 128: 75 Hz, 64: 100 Hz). LowPass adds the
    %   sensor's pressure filter with bandwidth ODR/4 or ODR/9. At the start the block waits for the first sample (at
    %   most two sensor periods), so it never outputs the sensor's reset value. On the board the block reads the
    %   sensor through src/o1_lps22df.c; in simulation on the computer it outputs zeros and status 0.
    %
    %   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

    properties (Nontunable)
        %Device SPI device
        Device = '/dev/spidev0.1'
        %SPIFrequency SPI clock (Hz, at most 10 MHz)
        SPIFrequency = 7e6
        %OutputDataRate Sensor output data rate
        OutputDataRate = '50 Hz'
        %Averaging Samples averaged by the sensor
        Averaging = '16'
        %LowPass Pressure low-pass filter
        LowPass = 'off'
        %SampleTime Sample time (s)
        SampleTime = 0.02
    end

    properties (Constant, Hidden)
        OutputDataRateSet = matlab.system.StringSet({'1 Hz', '4 Hz', '10 Hz', '25 Hz', '50 Hz', '75 Hz', '100 Hz', ...
                                                     '200 Hz'})
        AveragingSet = matlab.system.StringSet({'4', '8', '16', '32', '64', '128', '512'})
        LowPassSet = matlab.system.StringSet({'off', 'ODR/4', 'ODR/9'})
    end

    properties (Access = private)
        Handle = int32(-1)
    end

    methods
        function obj = Barometer(varargin)
            setProperties(obj, nargin, varargin{:});
        end

        function set.SPIFrequency(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'positive', '<=', 10e6}, '', 'SPIFrequency');
            obj.SPIFrequency = v;
        end

        function set.SampleTime(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'positive', 'finite'}, '', 'SampleTime');
            obj.SampleTime = v;
        end
    end

    methods (Access = protected)
        function validatePropertiesImpl(obj)
            hz = str2double(strtok(obj.OutputDataRate));
            avg = str2double(obj.Averaging);
            limit = 200;
            if avg == 512
                limit = 25;
            elseif avg == 128
                limit = 75;
            elseif avg == 64
                limit = 100;
            end
            assert(hz <= limit, 'o1:baro:rate', ...
                   'With averaging %d the LPS22DF runs at most at %d Hz (datasheet DS13316, table 19).', avg, limit);
        end

        function setupImpl(obj)
            if coder.target('Rtw')
                coder.cinclude('o1_lps22df.h');
                odr = int32(find(strcmp(obj.OutputDataRate, ...
                                        {'1 Hz', '4 Hz', '10 Hz', '25 Hz', '50 Hz', '75 Hz', '100 Hz', '200 Hz'})));
                avg = int32(find(strcmp(obj.Averaging, {'4', '8', '16', '32', '64', '128', '512'})) - 1);
                if avg == 6
                    avg = int32(7);   % register code of 512 (6 is not used)
                end
                lp = int32(find(strcmp(obj.LowPass, {'off', 'ODR/4', 'ODR/9'})) - 1);
                h = int32(-1);
                h = coder.ceval('o1_lps22df_open', [obj.Device char(0)], uint32(obj.SPIFrequency), odr, avg, lp);
                obj.Handle = h;
            end
        end

        function [p, t, status] = stepImpl(obj)
            p = 0;
            t = 0;
            status = int32(0);
            if coder.target('Rtw')
                status = coder.ceval('o1_lps22df_read', obj.Handle, coder.wref(p), coder.wref(t));
            end
        end

        function releaseImpl(obj)
            if coder.target('Rtw')
                coder.ceval('o1_lps22df_close', obj.Handle);
            end
        end

        function n = getNumInputsImpl(~), n = 0; end
        function n = getNumOutputsImpl(~), n = 3; end
        function [a, b, c] = getOutputSizeImpl(~), a = [1 1]; b = [1 1]; c = [1 1]; end
        function [a, b, c] = getOutputDataTypeImpl(~), a = 'double'; b = 'double'; c = 'int32'; end
        function [a, b, c] = isOutputComplexImpl(~), a = false; b = false; c = false; end
        function [a, b, c] = isOutputFixedSizeImpl(~), a = true; b = true; c = true; end
        function [a, b, c] = getOutputNamesImpl(~), a = 'pressure'; b = 'temp'; c = 'status'; end

        function st = getSampleTimeImpl(obj)
            st = createSampleTime(obj, 'Type', 'Discrete', 'SampleTime', obj.SampleTime);
        end

        function icon = getIconImpl(obj)
            icon = sprintf('O1 barometer\nLPS22DF\n%s', obj.OutputDataRate);
        end
    end

    methods (Static, Access = protected)
        function header = getHeaderImpl
            header = matlab.system.display.Header(mfilename('class'), 'Title', 'O1 Barometer (LPS22DF)', ...
                'Text', ['Pressure (Pa) and temperature (degC) from the LPS22DF of the T3 Gemstone O1, read over ' ...
                         'SPI on the board; status 0 = new sample, 1 = no new sample. Outputs zeros in ' ...
                         'simulation on the computer.']);
        end

        function simMode = getSimulateUsingImpl, simMode = 'Interpreted execution'; end
        function flag = showSimulateUsingImpl, flag = false; end
    end

    methods (Static)
        function name = getDescriptiveName(~), name = 'O1 LPS22DF barometer'; end
        function tf = isSupportedContext(~), tf = true; end

        function updateBuildInfo(buildInfo, context)
            o1.internal.addDriver(buildInfo, context, {'o1_lps22df.c'});
        end
    end
end
