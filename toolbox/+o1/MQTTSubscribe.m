classdef MQTTSubscribe < matlab.System & coder.ExternalDependency
    %o1.MQTTSubscribe  Receive MQTT messages on the T3 Gemstone O1, without blocking.
    %
    %   Subscribes to Topic, a topic filter: + stands for one level and # for all levels below, e.g. sensors/+/temp or
    %   commands/#. Each sample the block outputs the newest message that arrived on a matching topic as Length
    %   elements of DataType (the message's bytes, little endian, like o1.UDPReceive): a shorter message is followed
    %   by zeros, a longer one is cut. When none arrived, data and length hold their values (zeros at the start).
    %   Outputs:
    %     data    Length x 1 vector of DataType
    %     length  bytes in the newest message (int32); more than Length x element size when it was cut
    %     count   messages that arrived since the previous sample (int32); 0 = nothing new
    %     status  int32: 1 subscribed; 0 connecting or waiting for the broker's answer; -2 invalid or conflicting
    %             settings (reason in the program's log); -3 broker not reachable; -4 connection lost;
    %             -5 broker refused the connection; -6 broker refused the subscription. The driver retries -3, -4
    %             and -5 and subscribes again after each reconnect.
    %   A network thread in the driver receives the messages; the step only copies the newest one. Blocks with the
    %   same BrokerAddress, BrokerPort and ClientID share one connection. In simulation on the computer the block
    %   outputs zeros, count 0 and status 0.
    %
    %   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

    properties (Nontunable)
        %Topic Topic (wildcards + and # allowed)
        Topic = 'o1/data'
        %QoS Quality of service (0 or 1)
        QoS = 0
        %DataType Data type of the elements
        DataType = 'double'
        %Length Number of elements
        Length = 4
        %SampleTime Sample time (s)
        SampleTime = 0.01
        %BrokerAddress Broker host name or IP address
        BrokerAddress = '192.168.7.1'
        %BrokerPort Broker TCP port
        BrokerPort = 1883
        %ClientID Client ID (empty: o1 + board name + process ID)
        ClientID = ''
        %KeepAlive Keep-alive time (s; 0 = off)
        KeepAlive = 10
        %Username User name (empty: none)
        Username = ''
        %Password Password (plain text in the model and the generated code)
        Password = ''
    end

    properties (Constant, Hidden)
        DataTypeSet = matlab.system.StringSet({'double', 'single', 'int8', 'uint8', 'int16', 'uint16', 'int32', ...
                                               'uint32', 'boolean'})
    end

    properties (Access = private)
        Handle = int32(-1)
        Last
        LastLength = int32(0)
    end

    methods
        function obj = MQTTSubscribe(varargin)
            setProperties(obj, nargin, varargin{:});
        end

        function set.Topic(obj, v)
            obj.Topic = o1.internal.mqttCheck('filter', v);
        end

        function set.QoS(obj, v)
            if ~(isnumeric(v) && isscalar(v) && any(v == [0 1]))
                error('o1:mqtt:qos', 'QoS must be 0 or 1 (QoS 2 is not supported).');
            end
            obj.QoS = double(v);
        end

        function set.Length(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 1, '<=', 65536}, '', 'Length');
            obj.Length = double(v);
        end

        function set.SampleTime(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'positive', 'finite'}, '', 'SampleTime');
            obj.SampleTime = v;
        end

        function set.BrokerAddress(obj, v)
            obj.BrokerAddress = o1.internal.mqttCheck('address', v);
        end

        function set.BrokerPort(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 1, '<=', 65535}, '', 'BrokerPort');
            obj.BrokerPort = double(v);
        end

        function set.ClientID(obj, v)
            obj.ClientID = o1.internal.mqttCheck('clientid', v);
        end

        function set.KeepAlive(obj, v)
            validateattributes(v, {'numeric'}, {'scalar', 'integer', '>=', 0, '<=', 65535}, '', 'KeepAlive');
            obj.KeepAlive = double(v);
        end

        function set.Username(obj, v)
            obj.Username = o1.internal.mqttCheck('username', v);
        end

        function set.Password(obj, v)
            obj.Password = o1.internal.mqttCheck('password', v);
        end
    end

    methods (Access = protected)
        function validatePropertiesImpl(obj)
            if isempty(obj.Username) && ~isempty(obj.Password)
                error('o1:mqtt:password', 'A password needs a user name (MQTT 3.1.1, section 3.1.2.9).');
            end
            if obj.nBytes() > 65536
                error('o1:mqtt:length', 'Length x element size is %d bytes; at most 65536.', obj.nBytes());
            end
        end

        function setupImpl(obj)
            obj.Last = obj.zerosOfType();
            obj.LastLength = int32(0);
            if coder.target('Rtw')
                coder.cinclude('o1_mqtt.h');
                z = char([0 0]);   % two NULs: a 1-element array (empty setting) would be passed by value
                h = int32(-1);
                h = coder.ceval('o1_mqtt_subscriber_open', [obj.BrokerAddress z], int32(obj.BrokerPort), ...
                                [obj.ClientID z], int32(obj.KeepAlive), [obj.Username z], ...
                                [obj.Password z], [obj.Topic z], int32(obj.QoS), uint32(obj.nBytes()));
                obj.Handle = h;
            end
        end

        function [data, len, count, status] = stepImpl(obj)
            count = int32(0);
            status = int32(0);
            buf = obj.Last;
            len = obj.LastLength;
            if coder.target('Rtw')
                status = coder.ceval('o1_mqtt_receive', obj.Handle, coder.ref(buf), uint32(obj.nBytes()), ...
                                     coder.ref(len), coder.wref(count));
            end
            obj.Last = buf;
            obj.LastLength = len;
            data = buf;
        end

        function resetImpl(obj)
            obj.Last = obj.zerosOfType();
            obj.LastLength = int32(0);
        end

        function releaseImpl(obj)
            if coder.target('Rtw')
                coder.ceval('o1_mqtt_subscriber_close', obj.Handle);
            end
        end

        function n = getNumInputsImpl(~), n = 0; end
        function n = getNumOutputsImpl(~), n = 4; end
        function [a, b, c, d] = getOutputSizeImpl(obj), a = [obj.Length 1]; b = [1 1]; c = [1 1]; d = [1 1]; end
        function [a, b, c, d] = getOutputDataTypeImpl(obj), a = obj.DataType; b = 'int32'; c = 'int32'; d = 'int32'; end
        function [a, b, c, d] = isOutputComplexImpl(~), a = false; b = false; c = false; d = false; end
        function [a, b, c, d] = isOutputFixedSizeImpl(~), a = true; b = true; c = true; d = true; end
        function [a, b, c, d] = getOutputNamesImpl(~), a = 'data'; b = 'length'; c = 'count'; d = 'status'; end

        function st = getSampleTimeImpl(obj)
            st = createSampleTime(obj, 'Type', 'Discrete', 'SampleTime', obj.SampleTime);
        end

        function icon = getIconImpl(obj)
            icon = sprintf('O1 MQTT subscribe\n%s\n%d x %s', obj.Topic, obj.Length, obj.DataType);
        end
    end

    methods (Access = private)
        function n = nBytes(obj)
            if strcmp(obj.DataType, 'boolean')
                n = obj.Length;
            else
                n = obj.Length * o1.internal.byteSize(obj.DataType);
            end
        end

        function z = zerosOfType(obj)
            if strcmp(obj.DataType, 'boolean')
                z = false(obj.Length, 1);
            else
                z = zeros(obj.Length, 1, obj.DataType);
            end
        end
    end

    methods (Static, Access = protected)
        function header = getHeaderImpl
            header = matlab.system.display.Header(mfilename('class'), 'Title', 'O1 MQTT Subscribe', ...
                'Text', ['Outputs the newest MQTT message on a topic (wildcards + and # allowed) as Length x ' ...
                         'DataType (raw little-endian bytes, cut or zero-padded), its length in bytes, the number ' ...
                         'of messages since the previous sample and the connection status, without blocking. ' ...
                         'Outputs zeros in simulation on the computer.']);
        end

        function groups = getPropertyGroupsImpl
            groups = [matlab.system.display.Section('Title', 'Message', ...
                          'PropertyList', {'Topic', 'QoS', 'DataType', 'Length', 'SampleTime'}), ...
                      matlab.system.display.Section('Title', 'Broker', ...
                          'PropertyList', {'BrokerAddress', 'BrokerPort', 'ClientID', 'KeepAlive', 'Username', ...
                                           'Password'})];
        end

        function simMode = getSimulateUsingImpl, simMode = 'Interpreted execution'; end
        function flag = showSimulateUsingImpl, flag = false; end
    end

    methods (Static)
        function name = getDescriptiveName(~), name = 'O1 MQTT Subscribe'; end
        function tf = isSupportedContext(~), tf = true; end

        function updateBuildInfo(buildInfo, context)
            o1.internal.addDriver(buildInfo, context, {'o1_mqtt.c'});
        end
    end
end
