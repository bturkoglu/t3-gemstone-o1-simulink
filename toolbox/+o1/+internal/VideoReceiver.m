classdef VideoReceiver < handle
    %o1.internal.VideoReceiver  Computer side of the O1 video stream (o1.VideoStreamSend): receives its datagrams
    %on a UDP port, joins them into frames and decodes them. Used by o1.VideoStreamReceive and o1_video_viewer.
    %
    %   r = o1.internal.VideoReceiver(port)   listen on UDP port (udpport, base MATLAB)
    %   r = o1.internal.VideoReceiver([])     no socket: datagrams are given to push (tests)
    %   [img, frame] = receive(r)             newest whole frame that arrived since the last call, decoded (uint8
    %                                         H x W x 3 or H x W); [] when none
    %   frames = receiveAll(r)                every whole frame since the last call, oldest first, not decoded
    %   frame = push(r, bytes)                takes one datagram; returns the frame it completes, else []
    %   img = o1.internal.VideoReceiver.decode(frame)
    %   A frame is a struct with Id, Session, Format (0 raw gray, 1 raw RGB, 2 JPEG gray, 3 JPEG RGB), Width,
    %   Height and Data (payload bytes).
    %
    %   Frames only go forward: datagrams of a frame older than the newest whole one are dropped (Late), at most four
    %   frames are joined at the same time (the oldest is dropped when a fifth begins), and a new session number (the
    %   sender restarted) starts afresh. Counters: Frames (whole frames), Lost (frame ids skipped between whole
    %   frames), Late (datagrams of frames already passed), Bad (datagrams not of this protocol or not fitting their
    %   frame, frames that do not decode). One call reads at most
    %   MaxDatagrams datagrams, so its work is bounded; the rest stays for the next call.
    %
    %   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

    properties (SetAccess = private)
        Port = []           % udpport object, [] without socket
        Frames = 0
        Lost = 0
        Late = 0
        Bad = 0
        LastId = -1         % id of the newest whole frame, -1 before the first
        Session = NaN
    end

    properties
        MaxDatagrams = 20000
    end

    properties (Access = private)
        Pending = struct('Id', {}, 'Size', {}, 'Count', {}, 'Format', {}, 'Width', {}, 'Height', {}, ...
                         'Data', {}, 'Got', {}, 'NGot', {})
    end

    properties (Constant, Access = private)
        MaxPending = 4
        HeaderBytes = 32
    end

    methods
        function r = VideoReceiver(port)
            if nargin >= 1 && ~isempty(port)
                validateattributes(port, {'numeric'}, {'scalar', 'integer', '>=', 1, '<=', 65535}, '', 'port');
                r.Port = udpport('datagram', 'IPV4', 'LocalPort', double(port), 'Timeout', 1);
            end
        end

        function delete(r)
            r.Port = [];    % closes the socket
        end

        function [img, frame] = receive(r)
            img = [];
            frame = [];
            frames = receiveAll(r);
            if ~isempty(frames)
                try
                    img = o1.internal.VideoReceiver.decode(frames{end});
                    frame = frames{end};
                catch
                    r.Bad = r.Bad + 1;  % a JPEG the decoder refused
                end
            end
        end

        function frames = receiveAll(r)
            frames = {};
            if isempty(r.Port)
                return
            end
            n = min(r.Port.NumDatagramsAvailable, r.MaxDatagrams);
            if n == 0
                return
            end
            d = read(r.Port, n, 'uint8');
            for k = 1:numel(d)
                f = push(r, d(k).Data);
                if ~isempty(f)
                    frames{end + 1} = f; %#ok<AGROW>
                end
            end
        end

        function frame = push(r, bytes)
            frame = [];
            b = uint8(bytes(:));
            hb = r.HeaderBytes;
            if numel(b) < hb || ~isequal(b(1:4)', uint8('O1VS')) || b(5) ~= 1
                r.Bad = r.Bad + 1;
                return
            end
            hs = double(typecast(b(7:8), 'uint16'));
            fmt = double(b(6));
            session = double(typecast(b(9:12), 'uint32'));
            id = double(typecast(b(13:16), 'uint32'));
            total = double(typecast(b(17:20), 'uint32'));
            offset = double(typecast(b(21:24), 'uint32'));
            w = double(typecast(b(25:26), 'uint16'));
            h = double(typecast(b(27:28), 'uint16'));
            index = double(typecast(b(29:30), 'uint16'));
            count = double(typecast(b(31:32), 'uint16'));
            payload = b(hs + 1:end);
            if hs < hb || numel(b) < hs || fmt > 3 || w < 1 || h < 1 || count < 1 || index >= count || ...
                    offset + numel(payload) > total || (fmt <= 1 && total ~= w * h * (1 + 2 * fmt))
                r.Bad = r.Bad + 1;
                return
            end
            if session ~= r.Session
                r.Session = session;
                r.LastId = -1;
                r.Pending(:) = [];
            end
            if r.LastId >= 0 && ~o1.internal.VideoReceiver.isNewer(id, r.LastId)
                r.Late = r.Late + 1;
                return
            end
            k = find([r.Pending.Id] == id, 1);
            if isempty(k)
                if numel(r.Pending) == r.MaxPending
                    if r.LastId >= 0
                        ref = r.LastId;
                    else
                        ref = id - 2^30;
                    end
                    [a, oldest] = min(mod([r.Pending.Id] - ref, 2^32));
                    if mod(id - ref, 2^32) < a
                        r.Late = r.Late + 1;    % older than every frame being joined
                        return
                    end
                    r.Pending(oldest) = [];
                end
                k = numel(r.Pending) + 1;
                r.Pending(k) = struct('Id', id, 'Size', total, 'Count', count, 'Format', fmt, 'Width', w, ...
                                      'Height', h, 'Data', zeros(total, 1, 'uint8'), 'Got', false(count, 1), 'NGot', 0);
            end
            p = r.Pending(k);
            if p.Size ~= total || p.Count ~= count || p.Format ~= fmt || p.Width ~= w || p.Height ~= h
                r.Bad = r.Bad + 1;
                return
            end
            if p.Got(index + 1)
                return          % repeated datagram
            end
            p.Data(offset + 1:offset + numel(payload)) = payload;
            p.Got(index + 1) = true;
            p.NGot = p.NGot + 1;
            if p.NGot < p.Count
                r.Pending(k) = p;
                return
            end
            frame = struct('Id', id, 'Session', session, 'Format', fmt, 'Width', w, 'Height', h, 'Data', p.Data);
            if r.LastId >= 0
                r.Lost = r.Lost + mod(id - r.LastId, 2^32) - 1;
            end
            r.LastId = id;
            r.Frames = r.Frames + 1;
            older = arrayfun(@(q) ~o1.internal.VideoReceiver.isNewer(q.Id, id), r.Pending);
            r.Pending(older) = [];      % this frame and every older one
        end
    end

    methods (Static)
        function img = decode(frame)
            %DECODE  uint8 image of a frame: H x W x 3 (RGB) or H x W (gray).
            w = frame.Width;
            h = frame.Height;
            switch frame.Format
                case 0
                    img = reshape(frame.Data, w, h)';
                case 1
                    img = permute(reshape(frame.Data, 3, w, h), [3 2 1]);
                otherwise
                    f = [tempname '.jpg'];
                    fid = fopen(f, 'w');
                    fwrite(fid, frame.Data, 'uint8');
                    fclose(fid);
                    c = onCleanup(@() delete(f));
                    img = imread(f, 'jpg');
                    if frame.Format == 3 && ismatrix(img)
                        img = repmat(img, 1, 1, 3);
                    end
                    if size(img, 1) ~= h || size(img, 2) ~= w
                        error('o1:VideoReceiver:size', 'JPEG frame %d is %dx%d, its header says %dx%d.', ...
                              frame.Id, size(img, 2), size(img, 1), w, h);
                    end
            end
        end
    end

    methods (Static, Access = private)
        function tf = isNewer(a, b)
            % frame id a comes after b (32-bit ids that wrap)
            d = mod(a - b, 2^32);
            tf = d > 0 && d < 2^31;
        end
    end
end
