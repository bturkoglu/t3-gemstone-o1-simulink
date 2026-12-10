function n = byteSize(cls)
%o1.internal.byteSize  Bytes per element of a MATLAB numeric or logical class (as stored in generated C code).
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
switch cls
    case {'double', 'int64', 'uint64'}
        n = 8;
    case {'single', 'int32', 'uint32'}
        n = 4;
    case {'int16', 'uint16'}
        n = 2;
    otherwise   % int8, uint8, logical (boolean_T is one byte)
        n = 1;
end
end
