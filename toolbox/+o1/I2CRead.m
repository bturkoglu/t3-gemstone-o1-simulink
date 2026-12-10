classdef I2CRead < matlab.System & coder.ExternalDependency
    %o1.I2CRead  Read data from an I2C device as controller, on a bus of the T3 Gemstone O1.
    %
    %   Each sample the block reads Length elements of DataType from the device at the 7-bit Address on
    %   /dev/i2c-<Bus>. With UseRegister it first writes the register address (1 or 2 bytes, most significant byte
    %   first) and then reads with a repeated start, in one transfer. ByteOrder tells how the device sends elements
    %   wider than one byte. Outputs:
    %     data    Length x 1 vector of DataType; holds the last good value when a read fails (zeros at the start)
    %     status  0 = read; negative = error code (-6 or -121: no answer from the device, -13: no permission)
    %   Buses: 1 = I2C-MCU0 on the header, SDA GPIO2 (pin 3), SCL GPIO3 (pin 5); 2 and 3 = on-board devices (EEPROM, HDC2010). The SSH user
    %   must be in group i2c. In simulation on the computer the block outputs zeros and status 0.
    %
    %   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

    properties (Nontunable)
        %Bus I2C bus number (/dev/i2c-<Bus>)
        Bus = 1
        %Address 7-bit device address
        Address = 72
        %UseRegister Write a register address before reading
        UseRegister = true
        %Register Register address
        Register = 0
        %RegisterSize Register address size
        RegisterSize = '8 bit'
        %DataType Data type of the elements
        DataType = 'uint8'
        %Length Number of elements
        Length = 1
        %ByteOrder Byte order of the device
        ByteOrder = 'Little endian'
        %SampleTime Sample time (s)
        SampleTime = 0.01
    end

    properties (Constant, Hidden)
        RegisterSizeSet = matlab.system.StringSet({'8 bit', '16 bit'})
        DataTypeSet = matlab.system.StringSet({'uint8', 'int8', 'uint16', 'int16', 'uint32', 'int32', 'single', ...
                                               'double'})
        ByteOrderSet = matlab.system.StringSet({'Little endian', 'Big endian'})
    end

    properties (Access = private)
        Handle = int32(-1)
        Last
    end

    methods
        function obj = I2CRead(varargin)
            setProperties(obj, nargin, varargin{:});
        end

        function set.Bus(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 0, '<=', 255}, '', 'Bus');
            obj.Bus = v;
        end

        function set.Address(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 3, '<=', 119}, '', 'Address');
            obj.Address = double(v);
        end

        function set.Register(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 0, '<=', 65535}, '', 'Register');
            obj.Register = double(v);
        end

        function set.Length(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 1, '<=', 1024}, '', 'Length');
            obj.Length = v;
        end

        function set.SampleTime(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'positive', 'finite'}, '', 'SampleTime');
            obj.SampleTime = v;
        end
    end

    methods (Access = protected)
        function validatePropertiesImpl(obj)
            assert(obj.Length * o1.internal.byteSize(obj.DataType) <= 1024, 'o1:i2c:length', ...
                   'At most 1024 bytes per read.');
            assert(~obj.UseRegister || strcmp(obj.RegisterSize, '16 bit') || obj.Register <= 255, ...
                   'o1:i2c:register', 'Register %d does not fit in 8 bits.', obj.Register);
        end

        function flag = isInactivePropertyImpl(obj, prop)
            flag = ~obj.UseRegister && any(strcmp(prop, {'Register', 'RegisterSize'}));
        end

        function setupImpl(obj)
            obj.Last = zeros(obj.Length, 1, obj.DataType);
            if coder.target('Rtw')
                coder.cinclude('o1_i2c.h');
                h = int32(-1);
                h = coder.ceval('o1_i2c_open', int32(obj.Bus));
                obj.Handle = h;
            end
        end

        function [data, status] = stepImpl(obj)
            status = int32(0);
            buf = obj.Last;
            if coder.target('Rtw')
                nb = o1.internal.byteSize(obj.DataType);
                status = coder.ceval('o1_i2c_read', obj.Handle, int32(obj.Address), int32(obj.Register), ...
                                     int32(obj.regBytes()), coder.ref(buf), uint32(obj.Length * nb), uint32(nb), ...
                                     int32(strcmp(obj.ByteOrder, 'Big endian')));
            end
            obj.Last = buf;
            data = buf;
        end

        function resetImpl(obj)
            obj.Last = zeros(obj.Length, 1, obj.DataType);
        end

        function releaseImpl(obj)
            if coder.target('Rtw')
                coder.ceval('o1_i2c_close', obj.Handle);
            end
        end

        function n = getNumInputsImpl(~), n = 0; end
        function n = getNumOutputsImpl(~), n = 2; end
        function [a, b] = getOutputSizeImpl(obj), a = [obj.Length 1]; b = [1 1]; end
        function [a, b] = getOutputDataTypeImpl(obj), a = obj.DataType; b = 'int32'; end
        function [a, b] = isOutputComplexImpl(~), a = false; b = false; end
        function [a, b] = isOutputFixedSizeImpl(~), a = true; b = true; end
        function [a, b] = getOutputNamesImpl(~), a = 'data'; b = 'status'; end

        function st = getSampleTimeImpl(obj)
            st = createSampleTime(obj, 'Type', 'Discrete', 'SampleTime', obj.SampleTime);
        end

        function icon = getIconImpl(obj)
            if obj.UseRegister
                reg = sprintf(', reg 0x%02X', obj.Register);
            else
                reg = '';
            end
            icon = sprintf('O1 I2C read\nbus %d, 0x%02X%s\n%d x %s', obj.Bus, obj.Address, reg, obj.Length, ...
                           obj.DataType);
        end
    end

    methods (Access = private)
        function n = regBytes(obj)
            if ~obj.UseRegister
                n = 0;
            elseif strcmp(obj.RegisterSize, '16 bit')
                n = 2;
            else
                n = 1;
            end
        end
    end

    methods (Static, Access = protected)
        function header = getHeaderImpl
            header = matlab.system.display.Header(mfilename('class'), 'Title', 'O1 I2C Controller Read', ...
                'Text', ['Reads Length elements of DataType from an I2C device (7-bit address), optionally from a ' ...
                         'register (register address write, repeated start, read). Bus 1 is the header''s ' ...
                         'I2C-MCU0. Outputs zeros in simulation.']);
        end

        function simMode = getSimulateUsingImpl, simMode = 'Interpreted execution'; end
        function flag = showSimulateUsingImpl, flag = false; end
    end

    methods (Static)
        function name = getDescriptiveName(~), name = 'O1 I2C Controller Read'; end
        function tf = isSupportedContext(~), tf = true; end

        function updateBuildInfo(buildInfo, context)
            o1.internal.addDriver(buildInfo, context, {'o1_i2c.c'});
        end
    end
end
