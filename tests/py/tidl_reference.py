"""Reference outputs for the TIDL block tests, run ON the O1 as root (TIDL needs /dev/mem and the DMA heaps).

    sudo python3 tidl_reference.py MODEL_DIR ONNX_FILE IMAGE_DIR OUT_DIR [N]

For the first N images (sorted names): resize the shorter side to 256, center crop 224, BGR, uint8 NCHW (the
preprocessing in the model's param.yaml for /opt/model_zoo/ONR-CL-6360-regNetx-200mf). Writes in_K.u8, then runs
the same input through onnxruntime with TI's TIDL execution provider (the compiled artifacts) -> ep_K.f32, and with
the CPU provider on the ONNX file (float, not quantized) -> cpu_K.f32. Prints the top-1 class of both.
MIT license.
"""
import os
import sys
import time

import cv2
import numpy as np
import onnxruntime as rt


def prep(path):
    img = cv2.imread(path)  # BGR, which the model wants (reverse_channels: true on an RGB source)
    h, w = img.shape[:2]
    s = 256.0 / min(h, w)
    img = cv2.resize(img, (round(w * s), round(h * s)), interpolation=cv2.INTER_LINEAR)
    h, w = img.shape[:2]
    y0, x0 = (h - 224) // 2, (w - 224) // 2
    img = img[y0:y0 + 224, x0:x0 + 224]
    return np.ascontiguousarray(img.transpose(2, 0, 1)[None]).astype(np.uint8)


def main():
    model_dir, onnx_file, image_dir, out_dir = sys.argv[1:5]
    n = int(sys.argv[5]) if len(sys.argv) > 5 else 10
    os.makedirs(out_dir, exist_ok=True)
    onnx_path = os.path.join(model_dir, "model", onnx_file)
    ep = rt.InferenceSession(onnx_path, providers=["TIDLExecutionProvider", "CPUExecutionProvider"],
                             provider_options=[{"artifacts_folder": os.path.join(model_dir, "artifacts")}, {}],
                             sess_options=rt.SessionOptions())
    cpu = rt.InferenceSession(onnx_path, providers=["CPUExecutionProvider"])
    name = ep.get_inputs()[0].name
    images = sorted(f for f in os.listdir(image_dir) if f.lower().endswith((".jpg", ".png")))[:n]
    agree = 0
    for k, f in enumerate(images):
        x = prep(os.path.join(image_dir, f))
        x.tofile(os.path.join(out_dir, "in_%d.u8" % k))
        t = time.time()
        y_ep = ep.run(None, {name: x})[0].astype(np.float32).ravel()
        dt = time.time() - t
        y_cpu = cpu.run(None, {name: x})[0].astype(np.float32).ravel()
        y_ep.tofile(os.path.join(out_dir, "ep_%d.f32" % k))
        y_cpu.tofile(os.path.join(out_dir, "cpu_%d.f32" % k))
        a, b = int(np.argmax(y_ep)), int(np.argmax(y_cpu))
        agree += a == b
        print("%s: TIDL EP top-1 %d (%.1f ms), CPU float top-1 %d" % (f, a, dt * 1e3, b))
    print("images %d, TIDL EP and CPU agree on top-1 for %d" % (len(images), agree))


if __name__ == "__main__":
    main()
