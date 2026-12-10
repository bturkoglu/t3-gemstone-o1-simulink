classdef I2CWrite < matlab.System & coder.ExternalDependency
    %o1.I2CWrite  Write data to an I2C device as controller, on a bus of the T3 Gemstone O1.
    %
    %   Each sample the block writes the input vector to the device at the 7-bit Address on /dev/i2c-<Bus>, in one
    %   message: the register address first when UseRegister is on (1 or 2 bytes, most significant byte first), then
    %   the elements of the input in ByteOrder. Input: a fixed-size numeric vector (its data type sets the element
    %   size; at most 1024 bytes). Output: status (0 = written; negative = error code, -6 or -121 when the device does
    %   not answer). Buses: 1 = I2C-MCU0 on the header, SDA GPIO2 (pin 3), SCL GPIO3 (pin 5); 2 and 3 = on-board devices (EEPROM, HDC2010).
    %   The SSH user must be in group i2c. In simulation on the computer the block does nothing and outputs status 0.
    %   Inherits its sample time.
    %
    %   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

    properties (Nontunable)
        %Bus I2C bus number (/dev/i2c-<Bus>)
        Bus = 1
        %Address 7-bit device address
        Address = 72
        %UseRegister Write a register address first
        UseRegister = true
        %Register Register address
        Register = 0
        %RegisterSize Register address size
        RegisterSize = '8 bit'
        %ByteOrder Byte order of the device
        ByteOrder = 'Little endian'
    end

    properties (Constant, Hidden)
        RegisterSizeSet = matlab.system.StringSet({'8 bit', '16 bit'})
        ByteOrderSet = matlab.system.StringSet({'Little endian', 'Big endian'})
    end

    properties (Access = private)
        Handle = int32(-1)
    end

    methods
        function obj = I2CWrite(varargin)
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
    end

    methods (Access = protected)
        function validatePropertiesImpl(obj)
            assert(~obj.UseRegister || strcmp(obj.RegisterSize, '16 bit') || obj.Register <= 255, ...
                   'o1:i2c:register', 'Register %d does not fit in 8 bits.', obj.Register);
        end

        function validateInputsImpl(~, u)
            validateattributes(u, {'numeric'}, {'real', 'vector'}, '', 'input');
            assert(numel(u) * o1.internal.byteSize(class(u)) <= 1024, 'o1:i2c:length', 'At most 1024 bytes per write.');
        end

        function flag = isInactivePropertyImpl(obj, prop)
            flag = ~obj.UseRegister && any(strcmp(prop, {'Register', 'RegisterSize'}));
        end

        function setupImpl(obj, ~)
            if coder.target('Rtw')
                coder.cinclude('o1_i2c.h');
                h = int32(-1);
                h = coder.ceval('o1_i2c_open', int32(obj.Bus));
                obj.Handle = h;
            end
        end

        function status = stepImpl(obj, u)
            status = int32(0);
            if coder.target('Rtw')
                nb = o1.internal.byteSize(class(u));
                status = coder.ceval('o1_i2c_write', obj.Handle, int32(obj.Address), int32(obj.Register), ...
                                     int32(obj.regBytes()), coder.rref(u), uint32(numel(u) * nb), uint32(nb), ...
                                     int32(strcmp(obj.ByteOrder, 'Big endian')));
            end
        end

        function releaseImpl(obj)
            if coder.target('Rtw')
                coder.ceval('o1_i2c_close', obj.Handle);
            end
        end

        function n = getNumInputsImpl(~), n = 1; end
        function n = getNumOutputsImpl(~), n = 1; end
        function s = getOutputSizeImpl(~), s = [1 1]; end
        function t = getOutputDataTypeImpl(~), t = 'int32'; end
        function c = isOutputComplexImpl(~), c = false; end
        function f = isOutputFixedSizeImpl(~), f = true; end
        function name = getInputNamesImpl(~), name = 'data'; end
        function name = getOutputNamesImpl(~), name = 'status'; end

        function icon = getIconImpl(obj)
            if obj.UseRegister
                reg = sprintf(', reg 0x%02X', obj.Register);
            else
                reg = '';
            end
            icon = sprintf('O1 I2C write\nbus %d, 0x%02X%s', obj.Bus, obj.Address, reg);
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
            header = matlab.system.display.Header(mfilename('class'), 'Title', 'O1 I2C Controller Write', ...
                'Text', ['Writes the input vector to an I2C device (7-bit address), optionally after a register ' ...
                         'address, in one message. Bus 1 is the header''s I2C-MCU0. No effect in simulation.']);
        end

        function simMode = getSimulateUsingImpl, simMode = 'Interpreted execution'; end
        function flag = showSimulateUsingImpl, flag = false; end
    end

    methods (Static)
        function name = getDescriptiveName(~), name = 'O1 I2C Controller Write'; end
        function tf = isSupportedContext(~), tf = true; end

        function updateBuildInfo(buildInfo, context)
            o1.internal.addDriver(buildInfo, context, {'o1_i2c.c'});
        end
    end
end
