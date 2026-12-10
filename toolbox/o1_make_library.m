function o1_make_library()
%O1_MAKE_LIBRARY  (Re)build the block library o1lib.slx in this folder from the o1.* System objects.
%   The library is generated, so its contents always match the classes. slblocks.m puts it in the Library Browser.
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
here = fileparts(mfilename('fullpath'));
lib = 'o1lib';
file = fullfile(here, [lib '.slx']);
if bdIsLoaded(lib), close_system(lib, 0); end
if isfile(file), delete(file); end
new_system(lib, 'Library');
% the file metadata would otherwise carry the login name of whoever generated it
set_param(lib, 'Creator', 'the t3-gemstone-o1-simulink authors', 'ModifiedByFormat', 'the t3-gemstone-o1-simulink authors');
% Groups shown as titled areas: name, then rows of {block name, System object, keywords for Quick Insert}
groups = {
    'Sensors', {
        'IMU (ICM-20948)', 'o1.IMU', {'O1', 'IMU', 'ICM-20948', 'accelerometer', 'gyroscope'}
        'Barometer (LPS22DF)', 'o1.Barometer', {'O1', 'barometer', 'pressure', 'LPS22DF', 'altitude'}}
    'GPIO and PWM', {
        'Digital Output', 'o1.DigitalOutput', {'O1', 'GPIO', 'digital output'}
        'Digital Input', 'o1.DigitalInput', {'O1', 'GPIO', 'digital input'}
        'PWM', 'o1.PWM', {'O1', 'PWM', 'ESC', 'motor', 'servo'}}
    'Serial, I2C, SPI and CAN', {
        'Serial Read', 'o1.SerialRead', {'O1', 'serial', 'UART', 'read'}
        'Serial Write', 'o1.SerialWrite', {'O1', 'serial', 'UART', 'write'}
        'I2C Controller Read', 'o1.I2CRead', {'O1', 'I2C', 'read'}
        'I2C Controller Write', 'o1.I2CWrite', {'O1', 'I2C', 'write'}
        'SPI Controller Transfer', 'o1.SPITransfer', {'O1', 'SPI', 'transfer'}
        'CAN Transmit', 'o1.CANTransmit', {'O1', 'CAN', 'SocketCAN', 'transmit'}
        'CAN Receive', 'o1.CANReceive', {'O1', 'CAN', 'SocketCAN', 'receive'}}
    'Network', {
        'UDP Send', 'o1.UDPSend', {'O1', 'UDP', 'send', 'network'}
        'UDP Receive', 'o1.UDPReceive', {'O1', 'UDP', 'receive', 'network'}
        'MQTT Publish', 'o1.MQTTPublish', {'O1', 'MQTT', 'publish', 'network', 'IoT'}
        'MQTT Subscribe', 'o1.MQTTSubscribe', {'O1', 'MQTT', 'subscribe', 'network', 'IoT'}}
    'Audio and video', {
        'ALSA Audio Capture', 'o1.AudioCapture', {'O1', 'audio', 'ALSA', 'microphone', 'capture'}
        'ALSA Audio Playback', 'o1.AudioPlayback', {'O1', 'audio', 'ALSA', 'loudspeaker', 'playback'}
        'V4L2 Video Capture', 'o1.VideoCapture', {'O1', 'camera', 'video', 'V4L2', 'image'}
        'Video Display', 'o1.VideoDisplay', {'O1', 'video', 'display', 'HDMI', 'image'}
        'Video Stream Send', 'o1.VideoStreamSend', {'O1', 'video', 'stream', 'UDP', 'JPEG'}
        'Video Stream Receive (computer)', 'o1.VideoStreamReceive', {'O1', 'video', 'stream', 'receive', 'computer'}}
    'Deep learning accelerator', {
        'TIDL Inference', 'o1.TIDL', {'O1', 'TIDL', 'inference', 'neural network', 'C7x'}}
    'Diagnostics', {
        'Task Statistics', 'o1.TaskStatistics', {'O1', 'task', 'overrun', 'CPU load', 'execution time'}}};
W = 230; gapX = 60; perRow = 4; areaPad = 30; titleH = 40; rowGap = 60;
y = 20; n = 0;
for g = 1:size(groups, 1)
    rows = groups{g, 2};
    yBlocks = y + titleH; rowTop = yBlocks; rowH = 0; x = areaPad; col = 0;
    for k = 1:size(rows, 1)
        if col == perRow, rowTop = rowTop + rowH + rowGap; rowH = 0; x = areaPad; col = 0; end
        b = [lib '/' rows{k, 1}];
        add_block('simulink/User-Defined Functions/MATLAB System', b, 'System', rows{k, 2}, ...
                  'Position', [x rowTop x + W rowTop + 60]);
        ph = get_param(b, 'PortHandles');
        h = max([60, 26 * max(numel(ph.Inport), numel(ph.Outport)) + 10]);   % room for every port label
        set_param(b, 'Position', [x rowTop x + W rowTop + h], 'BlockKeywords', rows{k, 3});
        rowH = max(rowH, h); x = x + W + gapX; col = col + 1; n = n + 1;
    end
    bottom = rowTop + rowH + 35;
    add_block('built-in/Area', [lib '/' groups{g, 1}], 'FontSize', '14', 'FontWeight', 'bold', ...
              'Position', [areaPad - 15, y, areaPad - 15 + perRow * (W + gapX) - gapX + 30, bottom]);
    y = bottom + 30;
end
set_param(lib, 'EnableLBRepository', 'on');      % must be on when saving, or the Library Browser skips the library
save_system(lib, file);
close_system(lib);
fprintf('wrote %s (%d blocks)\n', file, n);
end
