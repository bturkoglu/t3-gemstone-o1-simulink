function stats = o1_video_viewer(port, opts)
%O1_VIDEO_VIEWER  Show the video stream of an O1 Video Stream Send block in a figure on this computer.
%   o1_video_viewer                     listen on UDP port 25300 until the figure is closed
%   o1_video_viewer(port)               another port (the block's RemotePort)
%   o1_video_viewer(port, Name, Value)  'Duration' seconds to run (default Inf), 'Visible' 'on' or 'off'
%   stats = o1_video_viewer(...)        Shown (frames shown), Frames (whole frames received), Lost (frame ids never
%                                       received whole), Late and Bad (datagrams dropped), LastId, LastImage,
%                                       Seconds, Fps (frames shown per second)
%   The figure title shows the frame id, the frames shown per second and the frames lost. Each pass reads the
%   datagrams that arrived and shows only the newest whole frame, so a slow computer drops frames, never queues
%   them. The board must send to this computer's address (the block's RemoteAddress) and the computer's firewall
%   must let the UDP port in. Needs only base MATLAB (udpport, imread).
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
arguments
    port (1, 1) double {mustBeInteger, mustBePositive, mustBeLessThanOrEqual(port, 65535)} = 25300
    opts.Duration (1, 1) double {mustBePositive} = Inf
    opts.Visible {mustBeMember(opts.Visible, {'on', 'off'})} = 'on'
end
dur = opts.Duration;

fig = figure('Name', sprintf('O1 video stream, UDP port %d: waiting', port), 'NumberTitle', 'off', ...
             'Visible', opts.Visible, 'Color', 'k', 'MenuBar', 'none', 'ToolBar', 'none');
closeFig = onCleanup(@() closeIfValid(fig));
ax = axes(fig, 'Position', [0 0 1 1]);
axis(ax, 'off');
rx = o1.internal.VideoReceiver(port);
im = [];
shown = 0;
last = [];
lastId = -1;
tick = tic;
tShown = 0;
nShown = 0;
t0 = tic;
while isvalid(fig) && toc(t0) < dur
    [img, frame] = receive(rx);
    if isempty(img)
        pause(0.005);                       % also lets the figure process a close
        continue
    end
    if isempty(im) || ~isequal(size(im.CData), size(img))
        im = image(ax, img);
        axis(ax, 'image', 'off');
        if ismatrix(img)
            colormap(ax, gray(256));
        end
    else
        im.CData = img;
    end
    shown = shown + 1;
    last = img;
    lastId = frame.Id;
    if toc(tick) >= 1
        fps = (shown - nShown) / (toc(t0) - tShown);
        fig.Name = sprintf('O1 video stream, UDP port %d: frame %d, %dx%d, %.1f frames/s, %d lost', port, ...
                           frame.Id, size(img, 2), size(img, 1), fps, rx.Lost);
        tick = tic;
        tShown = toc(t0);
        nShown = shown;
    end
    drawnow limitrate
end
secs = toc(t0);
stats = struct('Shown', shown, 'Frames', rx.Frames, 'Lost', rx.Lost, 'Late', rx.Late, 'Bad', rx.Bad, ...
               'LastId', lastId, 'LastImage', last, 'Seconds', secs, 'Fps', shown / secs);
end

function closeIfValid(fig)
if isvalid(fig)
    close(fig);
end
end
