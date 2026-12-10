classdef SPITransfer < matlab.System & coder.ExternalDependency
    %o1.SPITransfer  Full-duplex SPI transfer as controller on the T3 Gemstone O1 (Linux spidev).
    %
    %   Each sample the block sends the uint8 input vector and outputs the bytes received at the same time, in one
    %   transfer with chip select held throughout. With 16 or 32 bits per word the vector length must be a multiple
    %   of 2 or 4, and each word is stored in the vector in the board's little-endian byte order (the word itself
    %   goes out most significant bit first). Outputs:
    %     rx      received bytes, same size as the input; holds the last good value when a transfer fails
    %     status  0 = done; negative = error code
    %   Header pins (SPI-MCU0): MOSI GPIO10 (pin 19), MISO GPIO9 (pin 21), SCLK GPIO11 (pin 23); /dev/spidev0.0 =
    %   CS0 GPIO8 (pin 24), /dev/spidev0.2 = CS2 GPIO7 (pin 26). Blocks on the same device must use the same mode.
    %   In simulation on the computer the block outputs zeros and status 0. Inherits its sample time.
    %
    %   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

    properties (Nontunable)
        %Device SPI device
        Device = '/dev/spidev0.0'
        %Mode SPI mode (0..3)
        Mode = 0
        %Speed SPI clock (Hz)
        Speed = 1e6
        %BitsPerWord Bits per word
        BitsPerWord = 8
    end

    properties (Access = private)
        Handle = int32(-1)
        Last
    end

    methods
        function obj = SPITransfer(varargin)
            setProperties(obj, nargin, varargin{:});
        end

        function set.Mode(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 0, '<=', 3}, '', 'Mode');
            obj.Mode = v;
        end

        function set.Speed(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', 'positive', '<=', 50e6}, '', 'Speed');
            obj.Speed = v;
        end

        function set.BitsPerWord(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer'}, '', 'BitsPerWord');
            assert(any(v == [8 16 32]), 'o1:spi:bits', 'BitsPerWord must be 8, 16 or 32.');
            obj.BitsPerWord = v;
        end
    end

    methods (Access = protected)
        function validateInputsImpl(obj, u)
            validateattributes(u, {'uint8'}, {'vector'}, '', 'tx');
            assert(numel(u) <= 4096, 'o1:spi:length', 'At most 4096 bytes per transfer.');
            assert(mod(numel(u), obj.BitsPerWord / 8) == 0, 'o1:spi:length', ...
                   'With %d bits per word the input length must be a multiple of %d.', obj.BitsPerWord, ...
                   obj.BitsPerWord / 8);
        end

        function setupImpl(obj, u)
            obj.Last = zeros(size(u), 'uint8');
            if coder.target('Rtw')
                coder.cinclude('o1_spi.h');
                h = int32(-1);
                h = coder.ceval('o1_spi_open', [obj.Device char(0)], int32(obj.Mode), uint32(obj.Speed), ...
                                int32(obj.BitsPerWord));
                obj.Handle = h;
            end
        end

        function [rx, status] = stepImpl(obj, u)
            status = int32(0);
            buf = obj.Last;
            if coder.target('Rtw')
                status = coder.ceval('o1_spi_transfer', obj.Handle, coder.rref(u), coder.ref(buf), uint32(numel(u)));
            end
            obj.Last = buf;
            rx = buf;
        end

        function resetImpl(obj)
            obj.Last(:) = 0;
        end

        function releaseImpl(obj)
            if coder.target('Rtw')
                coder.ceval('o1_spi_close', obj.Handle);
            end
        end

        function n = getNumInputsImpl(~), n = 1; end
        function n = getNumOutputsImpl(~), n = 2; end
        function [a, b] = getOutputSizeImpl(obj), a = propagatedInputSize(obj, 1); b = [1 1]; end
        function [a, b] = getOutputDataTypeImpl(~), a = 'uint8'; b = 'int32'; end
        function [a, b] = isOutputComplexImpl(~), a = false; b = false; end
        function [a, b] = isOutputFixedSizeImpl(~), a = true; b = true; end
        function name = getInputNamesImpl(~), name = 'tx'; end
        function [a, b] = getOutputNamesImpl(~), a = 'rx'; b = 'status'; end

        function icon = getIconImpl(obj)
            icon = sprintf('O1 SPI transfer\n%s\nmode %d, %g MHz', obj.Device, obj.Mode, obj.Speed / 1e6);
        end
    end

    methods (Static, Access = protected)
        function header = getHeaderImpl
            header = matlab.system.display.Header(mfilename('class'), 'Title', 'O1 SPI Controller Transfer', ...
                'Text', ['Sends the uint8 input vector over SPI and outputs the bytes received at the same time ' ...
                         '(one transfer, chip select held). /dev/spidev0.0 and 0.2 are on the header. Outputs ' ...
                         'zeros in simulation.']);
        end

        function simMode = getSimulateUsingImpl, simMode = 'Interpreted execution'; end
        function flag = showSimulateUsingImpl, flag = false; end
    end

    methods (Static)
        function name = getDescriptiveName(~), name = 'O1 SPI Controller Transfer'; end
        function tf = isSupportedContext(~), tf = true; end

        function updateBuildInfo(buildInfo, context)
            o1.internal.addDriver(buildInfo, context, {'o1_spi.c'});
        end
    end
end
