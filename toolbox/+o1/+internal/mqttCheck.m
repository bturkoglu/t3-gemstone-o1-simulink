function v = mqttCheck(kind, v)
%o1.internal.mqttCheck  Check a text setting of the MQTT blocks and return it as a character row vector.
%   kind: 'topic' (topic name of a message), 'filter' (topic filter of a subscription), 'address', 'clientid',
%   'username' or 'password'. The driver (toolbox/src/o1_mqtt.c) takes printable ASCII only (characters 32 to 126):
%   topics 1 to 1024 characters, the broker address 1 to 255 without spaces, the others 0 to 255. Wildcards follow
%   MQTT 3.1.1, section 4.7.1.
%   The checks run in MATLAB only: in code generation the values are already fixed.
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
if coder.target('MATLAB')
    v = check(kind, v);
end
end

function v = check(kind, v)
switch kind
    case {'topic', 'filter'}
        name = 'Topic';
    case 'address'
        name = 'BrokerAddress';
    case 'clientid'
        name = 'ClientID';
    otherwise
        name = [upper(kind(1)) kind(2:end)];   % Username, Password
end
if isstring(v) && isscalar(v)
    v = char(v);
end
if ~ischar(v) || (~isrow(v) && ~isempty(v))
    error('o1:mqtt:text', '%s must be a character vector or a string.', name);
end
v = reshape(v, 1, []);
if any(v < 32 | v > 126)
    error('o1:mqtt:text', '%s: use printable ASCII characters only (no tabs, line breaks or accents).', name);
end
switch kind
    case {'topic', 'filter'}
        if isempty(v) || numel(v) > 1024
            error('o1:mqtt:topic', '%s: 1 to 1024 characters.', name);
        end
        if strcmp(kind, 'topic') && any(v == '+' | v == '#')
            error('o1:mqtt:topic', ['Topic: a message is published on one topic, without the wildcards + and #. ' ...
                                    'Use them in the topic of MQTT Subscribe.']);
        end
        levels = strsplit(v, '/', 'CollapseDelimiters', false);
        for k = 1:numel(levels)
            level = levels{k};
            if (any(level == '#') && (~strcmp(level, '#') || k < numel(levels))) || ...
               (any(level == '+') && ~strcmp(level, '+'))
                error('o1:mqtt:filter', ['Topic "%s": + must fill a whole level and # must be the last level, ' ...
                                         'for example sensors/+/temperature or sensors/#.'], v);
            end
        end
    case 'address'
        if isempty(v) || numel(v) > 255 || any(v == ' ')
            error('o1:mqtt:address', ['BrokerAddress: the broker''s host name or IP address, 1 to 255 ' ...
                                      'characters without spaces.']);
        end
    otherwise
        if numel(v) > 255
            error('o1:mqtt:text', '%s: at most 255 characters.', name);
        end
end
end
