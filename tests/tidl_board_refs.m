function [img, ep] = tidl_board_refs(ip, work, model_dir, count)
%TIDL_BOARD_REFS  Reference data for the TIDL board tests (helper, not a test).
%   On the board, as root, tests/py/tidl_reference.py prepares the first `count` images of /opt/edgeai-test-data
%   for the model in model_dir (uint8 1 x 3 x 224 x 224) and runs them through TI's own onnxruntime TIDL execution
%   provider. Returns the images as MATLAB H x W x C arrays and the provider outputs (1000 x count).
here = fileparts(mfilename('fullpath'));
n = o1_names();
ssh = sprintf('ssh -o BatchMode=yes -o ConnectTimeout=5 %s@%s', n.default_user, ip);
scp = @(from, to) system(sprintf('scp -q -o BatchMode=yes %s %s', from, to));
ref = '/tmp/o1_tidl_ref';
assert(scp(fullfile(here, 'py', 'tidl_reference.py'), sprintf('%s@%s:/tmp/o1_tidl_reference.py', n.default_user, ip)) == 0);
[rc, out] = system(sprintf(['%s "sudo -n python3 /tmp/o1_tidl_reference.py %s %s /opt/edgeai-test-data/images %s ' ...
                            '%d 2>&1 | grep -E ''top-1|agree''"'], ssh, model_dir, onnx_name(model_dir), ref, count));
fprintf('--- reference on the board ---\n%s', out);
assert(rc == 0 && contains(out, sprintf('agree on top-1 for %d', count)), 'reference run failed');
img = cell(1, count); ep = zeros(1000, count);
for k = 1:count
    for f = {sprintf('in_%d.u8', k - 1), sprintf('ep_%d.f32', k - 1)}
        assert(scp(sprintf('%s@%s:%s/%s', n.default_user, ip, ref, f{1}), fullfile(work, f{1})) == 0);
    end
    v = readall(fullfile(work, sprintf('in_%d.u8', k - 1)), 'uint8');   % 1 x 3 x 224 x 224, row-major
    img{k} = permute(reshape(v, [224 224 3]), [2 1 3]);                % -> MATLAB H x W x C
    ep(:, k) = double(readall(fullfile(work, sprintf('ep_%d.f32', k - 1)), 'single'));
end
end

function v = readall(file, type)
f = fopen(file); c = onCleanup(@() fclose(f));
v = fread(f, inf, ['*' type]);
end

function name = onnx_name(model_dir)
switch model_dir
    case '/opt/model_zoo/ONR-CL-6360-regNetx-200mf', name = 'regnetx-200mf.onnx';
    otherwise, error('add the ONNX file name of %s', model_dir);
end
end
