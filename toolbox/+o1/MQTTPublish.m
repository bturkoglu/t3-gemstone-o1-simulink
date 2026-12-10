classdef MQTTPublish < matlab.System & coder.ExternalDependency
    %o1.MQTTPublish  Publish the input as one MQTT message per sample from the T3 Gemstone O1, without blocking.
    %
    %   The message is the bytes of the input as they are in memory: little endian, column by column, no header (the
    %   layout of o1.UDPSend); for text, feed uint8 character codes, e.g. uint8('on'). The step only copies the
    %   message into a queue. A network thread in the driver (MQTT 3.1.1 over TCP, no library needed) sends it to the
    %   broker, keeps the connection alive and reconnects after a loss. Blocks with the same BrokerAddress, BrokerPort
    %   and ClientID share one connection. Output status (int32):
    %      1  message queued for sending
    %      0  connecting: no answer from the broker yet
    %     -2  invalid or conflicting settings (reason in the program's log)
    %     -3  broker not reachable; retrying          -4  connection lost; reconnecting
    %     -5  broker refused the connection (user name, password or client ID); retrying
    %     -7  32 messages already wait (network too slow, or QoS 1 acknowledgements missing)
    %   Messages are sent only while connected; otherwise they are dropped and status says why. With QoS 1 the broker
    %   acknowledges each message; unacknowledged ones are sent again after a reconnect. In simulation on the computer
    %   the block does nothing and outputs status 0.
    %
    %   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

    properties (Nontunable)
        %Topic Topic
        Topic = 'o1/data'
        %QoS Quality of service (0 or 1)
        QoS = 0
        %Retain Broker keeps the last message for new subscribers
        Retain = false
        %SampleTime Sample time (s; -1 = inherited)
        SampleTime = -1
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

    properties (Access = private)
        Handle = int32(-1)
    end

    methods
        function obj = MQTTPublish(varargin)
            setProperties(obj, nargin, varargin{:});
        end

        function set.Topic(obj, v)
            obj.Topic = o1.internal.mqttCheck('topic', v);
        end

        function set.QoS(obj, v)
            if ~(isnumeric(v) && isscalar(v) && any(v == [0 1]))
                error('o1:mqtt:qos', 'QoS must be 0 or 1 (QoS 2 is not supported).');
            end
            obj.QoS = double(v);
        end

        function set.Retain(obj, v)
            validateattributes(v, {'logical', 'numeric'}, {'scalar', 'binary'}, '', 'Retain');
            obj.Retain = logical(v);
        end

        function set.SampleTime(obj, v)
            if ~(isnumeric(v) && isscalar(v) && (v == -1 || (v > 0 && isfinite(v))))
                error('o1:mqtt:sampletime', 'SampleTime must be -1 (inherited) or a positive number of seconds.');
            end
            obj.SampleTime = double(v);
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
        end

        function validateInputsImpl(~, u)
            types = {'double', 'single', 'int8', 'uint8', 'int16', 'uint16', 'int32', 'uint32', 'int64', ...
                     'uint64', 'logical'};
            if ~any(strcmp(class(u), types)) || ~isreal(u) || isempty(u)
                error('o1:mqtt:input', ['MQTT Publish: the input must be a real, non-empty array of double, ' ...
                                        'single, an integer type or boolean (it is %s).'], class(u));
            end
            n = numel(u) * o1.internal.byteSize(class(u));
            if n > 65536
                error('o1:mqtt:input', 'MQTT Publish: the message would have %d bytes; at most 65536.', n);
            end
        end

        function setupImpl(obj, u)
            if coder.target('Rtw')
                coder.cinclude('o1_mqtt.h');
                z = char([0 0]);   % two NULs: a 1-element array (empty setting) would be passed by value
                h = int32(-1);
                h = coder.ceval('o1_mqtt_publisher_open', [obj.BrokerAddress z], int32(obj.BrokerPort), ...
                                [obj.ClientID z], int32(obj.KeepAlive), [obj.Username z], ...
                                [obj.Password z], [obj.Topic z], int32(obj.QoS), int32(obj.Retain), ...
                                uint32(numel(u) * o1.internal.byteSize(class(u))));
                obj.Handle = h;
            end
        end

        function status = stepImpl(obj, u)
            status = int32(0);
            if coder.target('Rtw')
                status = coder.ceval('o1_mqtt_publish', obj.Handle, coder.rref(u), ...
                                     uint32(numel(u) * o1.internal.byteSize(class(u))));
            end
        end

        function releaseImpl(obj)
            if coder.target('Rtw')
                coder.ceval('o1_mqtt_publisher_close', obj.Handle);
            end
        end

        function n = getNumInputsImpl(~), n = 1; end
        function n = getNumOutputsImpl(~), n = 1; end
        function s = getOutputSizeImpl(~), s = [1 1]; end
        function t = getOutputDataTypeImpl(~), t = 'int32'; end
        function c = isOutputComplexImpl(~), c = false; end
        function f = isOutputFixedSizeImpl(~), f = true; end
        function name = getInputNamesImpl(~), name = 'message'; end
        function name = getOutputNamesImpl(~), name = 'status'; end

        function st = getSampleTimeImpl(obj)
            if obj.SampleTime == -1
                st = createSampleTime(obj, 'Type', 'Inherited');
            else
                st = createSampleTime(obj, 'Type', 'Discrete', 'SampleTime', obj.SampleTime);
            end
        end

        function icon = getIconImpl(obj)
            extra = '';
            if obj.Retain
                extra = ', retain';
            end
            icon = sprintf('O1 MQTT publish\n%s\nQoS %d%s', obj.Topic, obj.QoS, extra);
        end
    end

    methods (Static, Access = protected)
        function header = getHeaderImpl
            header = matlab.system.display.Header(mfilename('class'), 'Title', 'O1 MQTT Publish', ...
                'Text', ['Publishes the input (raw little-endian bytes) as one MQTT message per sample to a broker, ' ...
                         'without blocking. Status: 1 queued, 0 connecting, negative = not sent (see help). ' ...
                         'Does nothing in simulation on the computer.']);
        end

        function groups = getPropertyGroupsImpl
            groups = [matlab.system.display.Section('Title', 'Message', ...
                          'PropertyList', {'Topic', 'QoS', 'Retain', 'SampleTime'}), ...
                      matlab.system.display.Section('Title', 'Broker', ...
                          'PropertyList', {'BrokerAddress', 'BrokerPort', 'ClientID', 'KeepAlive', 'Username', ...
                                           'Password'})];
        end

        function simMode = getSimulateUsingImpl, simMode = 'Interpreted execution'; end
        function flag = showSimulateUsingImpl, flag = false; end
    end

    methods (Static)
        function name = getDescriptiveName(~), name = 'O1 MQTT Publish'; end
        function tf = isSupportedContext(~), tf = true; end

        function updateBuildInfo(buildInfo, context)
            o1.internal.addDriver(buildInfo, context, {'o1_mqtt.c'});
        end
    end
end
